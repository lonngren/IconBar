import AppKit
import SwiftUI
import CryptoKit
import ImageIO

// MARK: - 数据

enum ClipboardPayloadKind: String, Codable {
    case text
    case image
    case files
}

struct ClipboardHistoryItem: Identifiable, Equatable, Codable {
    let id: UUID
    let createdAt: Date
    let kind: ClipboardPayloadKind
    let contentHash: String
    var text: String?
    var imageFileName: String?
    var filePaths: [String]

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        kind: ClipboardPayloadKind,
        contentHash: String,
        text: String? = nil,
        imageFileName: String? = nil,
        filePaths: [String] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.kind = kind
        self.contentHash = contentHash
        self.text = text
        self.imageFileName = imageFileName
        self.filePaths = filePaths
    }

    var previewText: String {
        switch kind {
        case .text:
            let raw = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { return "文本" }
            let oneLine = raw.replacingOccurrences(of: "\n", with: " ")
            if oneLine.count > 160 {
                return String(oneLine.prefix(160))
            }
            return oneLine
        case .image:
            return "图片"
        case .files:
            if filePaths.isEmpty { return "文件" }
            let names = filePaths.map { URL(fileURLWithPath: $0).lastPathComponent }
            if names.count == 1 { return names[0] }
            return "\(names[0]) 等 \(names.count) 项"
        }
    }

    var symbolName: String {
        switch kind {
        case .text: return "doc.on.clipboard"
        case .image: return "photo"
        case .files: return filePaths.count > 1 ? "folder" : "doc"
        }
    }

    /// 文件条目，或整段文本就是本机已存在的文件路径。
    var isFileRecord: Bool {
        kind == .files || (kind == .text && !actionableFileURLs.isEmpty)
    }

    var actionableFileURLs: [URL] {
        let candidates: [String]
        if kind == .files {
            candidates = filePaths
        } else if kind == .text, let text = text, let parsed = Self.filePaths(fromText: text) {
            candidates = parsed
        } else {
            return []
        }
        var urls: [URL] = []
        var seen = Set<String>()
        for path in candidates {
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: url.path), !seen.contains(url.path) else { continue }
            seen.insert(url.path)
            urls.append(url)
        }
        return urls
    }

    /// 仅当整段文本（按行）都能解析为已存在的文件路径时返回，避免把普通句子里的路径误当成文件记录。
    static func filePaths(fromText text: String) -> [String]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        var paths: [String] = []
        for line in lines {
            guard let path = resolveExistingPath(line) else { return nil }
            paths.append(path)
        }
        return paths
    }

    private static func resolveExistingPath(_ raw: String) -> String? {
        var value = raw
        if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
            value = String(value.dropFirst().dropLast())
        }
        if let url = URL(string: value), url.isFileURL, FileManager.default.fileExists(atPath: url.path) {
            return url.path
        }
        guard value.hasPrefix("/") || value.hasPrefix("~") || value.hasPrefix("file:") else { return nil }
        let path: String
        if let url = URL(string: value), url.isFileURL {
            path = url.path
        } else {
            path = (value as NSString).expandingTildeInPath
        }
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }
}

// MARK: - 存储与监听

enum ClipboardHistoryRetention: Int, CaseIterable, Identifiable {
    case fifteenMinutes = 900
    case oneHour = 3600
    case sixHours = 21600
    case oneDay = 86400
    case twoDays = 172_800
    case threeDays = 259_200
    case sevenDays = 604_800

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .fifteenMinutes: return "15 分钟"
        case .oneHour: return "1 小时"
        case .sixHours: return "6 小时"
        case .oneDay: return "1 天"
        case .twoDays: return "2 天"
        case .threeDays: return "3 天"
        case .sevenDays: return "7 天"
        }
    }

    static var defaultCase: ClipboardHistoryRetention { .oneDay }

    /// 精确匹配现有选项；旧版「30 天」等已删除值会落到最接近的仍存在项（30 天会落到 7 天）。
    static func resolved(_ seconds: Int) -> ClipboardHistoryRetention {
        if let exact = allCases.first(where: { $0.rawValue == seconds }) {
            return exact
        }
        return allCases.min(by: { abs($0.rawValue - seconds) < abs($1.rawValue - seconds) }) ?? .defaultCase
    }
}

final class ClipboardHistoryStore: ObservableObject {

    static let shared = ClipboardHistoryStore()

    @Published private(set) var items: [ClipboardHistoryItem] = []
    @Published private(set) var isEnabled: Bool = SettingsModel.clipboardHistoryEnabled

    private var timer: Timer?
    private var lastChangeCount = -1
    private var ignoreUntilChangeCount: Int?
    private let maxTextLength = 200_000
    private let maxImageBytes = 25 * 1024 * 1024
    private let persistQueue = DispatchQueue(label: "com.iconbar.clipboard.persist", qos: .utility)
    private let thumbCache = NSCache<NSString, NSImage>()

    private init() {
        thumbCache.countLimit = 64
        thumbCache.totalCostLimit = 8 * 1024 * 1024
        let t0 = CFAbsoluteTimeGetCurrent()
        items = Self.loadIndex()
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        if elapsed > 0.02 {
            NSLog("IconBar: loaded %d clipboard items in %.0f ms", items.count, elapsed * 1000)
        }
    }

    func start() {
        guard timer == nil else { return }
        lastChangeCount = -1
        capturePasteboard(isInitial: true)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            self?.capturePasteboard(isInitial: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        startExpirationTimer()
        purgeExpired()
        applyLimit()
        prepareMissingThumbnails()
    }

    @objc private func appDidBecomeActive() {
        capturePasteboard(isInitial: false)
        purgeExpired()
    }

    func captureNow() {
        capturePasteboard(isInitial: false)
        purgeExpired()
    }

    private var expirationTimer: Timer?

    private func startExpirationTimer() {
        expirationTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.purgeExpired()
        }
        RunLoop.main.add(timer, forMode: .common)
        expirationTimer = timer
    }

    func applyAutoClearSettings() {
        purgeExpired()
    }

    /// 按设置的保留时间，删掉已经过期的记录。
    func purgeExpired() {
        guard SettingsModel.clipboardHistoryAutoClearEnabled else { return }
        let limit = TimeInterval(SettingsModel.clipboardHistoryRetentionSeconds)
        guard limit > 0 else { return }
        let cutoff = Date().addingTimeInterval(-limit)
        let expired = items.filter { $0.createdAt < cutoff }
        guard !expired.isEmpty else { return }
        for item in expired {
            deleteImageFile(item)
        }
        items.removeAll { $0.createdAt < cutoff }
        saveIndex()
    }

    private func capturePasteboard(isInitial: Bool) {
        let pb = NSPasteboard.general
        let count = pb.changeCount
        let enabled = SettingsModel.clipboardHistoryEnabled
        if isEnabled != enabled {
            isEnabled = enabled
        }
        if !isEnabled {
            lastChangeCount = count
            return
        }
        if !isInitial, count == lastChangeCount { return }
        lastChangeCount = count
        if let ignored = ignoreUntilChangeCount, count <= ignored { return }
        guard let item = readItem(from: pb) else { return }
        insert(item, isInitial: isInitial)
    }

    private func insert(_ item: ClipboardHistoryItem, isInitial: Bool) {
        if let idx = items.firstIndex(where: { $0.contentHash == item.contentHash }) {
            if let newName = item.imageFileName, newName != items[idx].imageFileName {
                try? FileManager.default.removeItem(at: Self.imagesDirectory().appendingPathComponent(newName))
            }
            if isInitial { return }
            let existing = items.remove(at: idx)
            items.insert(
                ClipboardHistoryItem(
                    id: existing.id,
                    createdAt: Date(),
                    kind: existing.kind,
                    contentHash: existing.contentHash,
                    text: existing.text,
                    imageFileName: existing.imageFileName,
                    filePaths: existing.filePaths
                ),
                at: 0
            )
        } else {
            items.insert(item, at: 0)
            trimToLimit()
        }
        saveIndex()
    }

    func applyLimit() {
        trimToLimit()
        saveIndex()
    }

    func applyEnabledChange() {
        isEnabled = SettingsModel.clipboardHistoryEnabled
    }

    private func trimToLimit() {
        trimImagesToLimit()
        let limit = max(1, SettingsModel.clipboardHistoryLimit)
        guard items.count > limit else { return }
        let removed = Array(items[limit...])
        items = Array(items.prefix(limit))
        for item in removed {
            deleteImageFile(item)
        }
    }

    /// 只淘汰超出上限的图片记录和磁盘文件，不动文本和文件记录。
    private func trimImagesToLimit() {
        let cap = max(1, SettingsModel.clipboardHistoryImageLimit)
        let images = items.filter { $0.kind == .image }
        guard images.count > cap else { return }
        // items 新的在前，筛出的 images 也是新的在前
        let stale = Array(images.dropFirst(cap))
        let staleIDs = Set(stale.map(\.id))
        for item in stale {
            deleteImageFile(item)
        }
        items.removeAll { staleIDs.contains($0.id) }
    }

    @discardableResult
    func copyItem(_ item: ClipboardHistoryItem) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()
        var ok = false
        switch item.kind {
        case .text:
            if let text = item.text {
                ok = pb.setString(text, forType: .string)
            }
        case .image:
            if let name = item.imageFileName {
                let url = Self.imagesDirectory().appendingPathComponent(name)
                if let image = NSImage(contentsOf: url) {
                    ok = pb.writeObjects([image])
                }
            }
        case .files:
            let urls = item.filePaths
                .map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty {
                ok = pb.writeObjects(urls.map { $0 as NSURL })
            }
        }
        ignoreUntilChangeCount = pb.changeCount
        lastChangeCount = pb.changeCount
        if ok, let idx = items.firstIndex(where: { $0.id == item.id }) {
            let existing = items.remove(at: idx)
            items.insert(
                ClipboardHistoryItem(
                    id: existing.id,
                    createdAt: Date(),
                    kind: existing.kind,
                    contentHash: existing.contentHash,
                    text: existing.text,
                    imageFileName: existing.imageFileName,
                    filePaths: existing.filePaths
                ),
                at: 0
            )
            saveIndex()
        }
        return ok
    }

    /// 拷贝「大爆炸」拆出的片段。只写剪贴板，不因此再记一条历史。
    @discardableResult
    func copyText(_ string: String) -> Bool {
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.setString(text, forType: .string)
        ignoreUntilChangeCount = pb.changeCount
        lastChangeCount = pb.changeCount
        return ok
    }

    func clearAll() {
        for item in items {
            deleteImageFile(item)
        }
        items = []
        saveIndex()
    }

    func remove(_ item: ClipboardHistoryItem) {
        items.removeAll { $0.id == item.id }
        deleteImageFile(item)
        saveIndex()
    }

    private func deleteImageFile(_ item: ClipboardHistoryItem) {
        guard let name = item.imageFileName else { return }
        try? FileManager.default.removeItem(at: Self.imagesDirectory().appendingPathComponent(name))
        try? FileManager.default.removeItem(at: Self.thumbnailURL(for: name))
        thumbCache.removeObject(forKey: name as NSString)
    }

    private func readItem(from pb: NSPasteboard) -> ClipboardHistoryItem? {
        let files = Self.fileURLs(from: pb)
        if !files.isEmpty {
            let paths = files.map(\.path)
            let hash = Self.hash(Data(paths.joined(separator: "\n").utf8))
            return ClipboardHistoryItem(kind: .files, contentHash: hash, filePaths: paths)
        }

        if let text = pb.string(forType: .string) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let clipped = text.count > maxTextLength ? String(text.prefix(maxTextLength)) : text
                let hash = Self.hash(Data(clipped.utf8))
                return ClipboardHistoryItem(kind: .text, contentHash: hash, text: clipped)
            }
        }

        let pngData = pb.data(forType: .png)
        let tiffData = pb.data(forType: .tiff)
        let data: Data?
        let fileExtension: String
        if let pngData, !pngData.isEmpty {
            data = pngData
            fileExtension = "png"
        } else if let tiffData, !tiffData.isEmpty {
            data = tiffData
            fileExtension = "tiff"
        } else if let image = NSImage(pasteboard: pb), let tiff = image.tiffRepresentation {
            data = tiff
            fileExtension = "tiff"
        } else {
            data = nil
            fileExtension = "tiff"
        }

        guard let imageData = data, !imageData.isEmpty, imageData.count <= maxImageBytes else {
            return nil
        }
        let hash = Self.hash(imageData)
        if items.contains(where: { $0.contentHash == hash }) {
            return ClipboardHistoryItem(kind: .image, contentHash: hash)
        }
        let name = "\(UUID().uuidString).\(fileExtension)"
        do {
            try Self.ensureDirectories()
            let imageURL = Self.imagesDirectory().appendingPathComponent(name)
            try imageData.write(to: imageURL, options: .atomic)
            _ = Self.writeThumbnail(from: imageURL, to: Self.thumbnailURL(for: name))
        } catch {
            return nil
        }
        return ClipboardHistoryItem(kind: .image, contentHash: hash, imageFileName: name)
    }

    private static func fileURLs(from pb: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        let urls = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        var seen = Set<String>()
        var unique: [URL] = []
        for url in urls {
            let path = url.path
            guard FileManager.default.fileExists(atPath: path), !seen.contains(path) else { continue }
            seen.insert(path)
            unique.append(url)
        }
        return unique
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 本地持久化（Application Support，不上云）

    private static func rootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("IconBar/ClipboardHistory", isDirectory: true)
    }

    private static func imagesDirectory() -> URL {
        rootDirectory().appendingPathComponent("images", isDirectory: true)
    }

    private static func thumbsDirectory() -> URL {
        rootDirectory().appendingPathComponent("thumbs", isDirectory: true)
    }

    private static func indexURL() -> URL {
        rootDirectory().appendingPathComponent("index.json")
    }

    private static func thumbnailURL(for imageFileName: String) -> URL {
        let stem = (imageFileName as NSString).deletingPathExtension
        return thumbsDirectory().appendingPathComponent("\(stem).jpg")
    }

    private static func ensureDirectories() throws {
        try FileManager.default.createDirectory(at: imagesDirectory(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thumbsDirectory(), withIntermediateDirectories: true)
    }

    private static func loadIndex() -> [ClipboardHistoryItem] {
        let url = indexURL()
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ClipboardHistoryItem].self, from: data)) ?? []
    }

    private func saveIndex() {
        let snapshot = items
        persistQueue.async {
            Self.writeIndex(snapshot)
        }
    }

    private static func writeIndex(_ items: [ClipboardHistoryItem]) {
        do {
            try ensureDirectories()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(items)
            try data.write(to: indexURL(), options: .atomic)
        } catch {
            NSLog("IconBar: failed to save clipboard history: \(error.localizedDescription)")
        }
    }

    func imageURL(for item: ClipboardHistoryItem) -> URL? {
        guard let name = item.imageFileName else { return nil }
        let url = Self.imagesDirectory().appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 列表用的 40pt 预览：读已生成的小图，不要把原图解码进内存。
    func thumbnailImage(for item: ClipboardHistoryItem) -> NSImage? {
        guard let name = item.imageFileName else { return nil }
        if let cached = thumbCache.object(forKey: name as NSString) {
            return cached
        }
        let thumbURL = Self.thumbnailURL(for: name)
        if let image = NSImage(contentsOf: thumbURL) {
            cacheThumbnail(image, name: name)
            return image
        }
        guard let imageURL = imageURL(for: item) else { return nil }
        guard Self.writeThumbnail(from: imageURL, to: thumbURL),
              let image = NSImage(contentsOf: thumbURL) else { return nil }
        cacheThumbnail(image, name: name)
        return image
    }

    private func cacheThumbnail(_ image: NSImage, name: String) {
        let cost = Int(max(1, image.size.width * image.size.height * 4))
        thumbCache.setObject(image, forKey: name as NSString, cost: cost)
    }

    private func prepareMissingThumbnails() {
        let snapshot = items.compactMap { item -> (String, URL)? in
            guard let name = item.imageFileName else { return nil }
            return (name, Self.imagesDirectory().appendingPathComponent(name))
        }
        persistQueue.async {
            do { try Self.ensureDirectories() } catch { return }
            for (name, imageURL) in snapshot {
                let thumbURL = Self.thumbnailURL(for: name)
                if FileManager.default.fileExists(atPath: thumbURL.path) { continue }
                guard FileManager.default.fileExists(atPath: imageURL.path) else { continue }
                _ = Self.writeThumbnail(from: imageURL, to: thumbURL)
            }
        }
    }

    @discardableResult
    private static func writeThumbnail(from imageURL: URL, to thumbURL: URL) -> Bool {
        let srcOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, srcOptions as CFDictionary) else {
            return false
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 160,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return false
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
            return false
        }
        do {
            try ensureDirectories()
            try data.write(to: thumbURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - 面板控制器

final class ClipboardHistoryController: NSObject, NSWindowDelegate {
    static let shared = ClipboardHistoryController()

    private var panel: HistoryPanel?
    private var host: NSHostingView<ClipboardHistoryPanelView>?
    private weak var anchorItem: NSStatusItem?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private let panelSize = NSSize(width: 360, height: 480)
    let chipSelection = ExplosionSelection()

    private override init() {
        super.init()
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle(anchorItem: NSStatusItem) {
        self.anchorItem = anchorItem
        if isVisible {
            hide()
        } else {
            show(anchorItem: anchorItem)
        }
    }

    func show(anchorItem: NSStatusItem) {
        self.anchorItem = anchorItem
        ClipboardHistoryStore.shared.captureNow()
        if panel == nil {
            panel = makePanel()
        }
        updateRoot()
        positionPanel()
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
        if let host {
            panel?.makeFirstResponder(host)
        }
        startClickMonitors()
    }

    func hide() {
        stopClickMonitors()
        chipSelection.clear()
        panel?.orderOut(nil)
    }

    func openFiles(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        for url in existing {
            NSWorkspace.shared.open(url)
        }
    }

    func convertFiles(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        ConvertPanelController.shared.present(urls: existing, nearby: panel) { outputs in
            guard !outputs.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
            let pb = NSPasteboard.general
            pb.clearContents()
            _ = pb.writeObjects(outputs.map { $0 as NSURL })
        }
    }

    private func makePanel() -> HistoryPanel {
        let panel = HistoryPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "剪贴板历史"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        let host = NSHostingView(rootView: ClipboardHistoryPanelView(
            store: ClipboardHistoryStore.shared,
            selection: chipSelection,
            onClose: { [weak self] in self?.hide() }
        ))
        host.frame = NSRect(origin: .zero, size: panelSize)
        host.wantsLayer = true
        host.layer?.cornerRadius = IBTheme.panelRadius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        panel.contentView = host
        panel.onPerformCopy = { [weak self] in
            self?.chipSelection.copyToPasteboard() ?? false
        }
        self.host = host
        return panel
    }

    private func updateRoot() {
        guard let panel else { return }
        let host = NSHostingView(rootView: ClipboardHistoryPanelView(
            store: ClipboardHistoryStore.shared,
            selection: chipSelection,
            onClose: { [weak self] in self?.hide() }
        ))
        host.frame = panel.contentView?.bounds ?? NSRect(origin: .zero, size: panelSize)
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.cornerRadius = IBTheme.panelRadius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        panel.contentView = host
        panel.onPerformCopy = { [weak self] in
            self?.chipSelection.copyToPasteboard() ?? false
        }
        self.host = host
    }

    /// 竖线画在分隔项右侧，收起时分隔项会变得很宽，面板应对准可见的那条线。
    private func anchorRect() -> NSRect? {
        guard let button = anchorItem?.button, let window = button.window else { return nil }
        var frame = window.frame
        let lineWidth: CGFloat = 12
        frame.origin.x = frame.maxX - lineWidth
        frame.size.width = lineWidth
        return frame
    }

    private func positionPanel() {
        guard let panel, let anchor = anchorRect() else {
            self.panel?.center()
            return
        }
        let screen = NSScreen.screens.first {
            NSMouseInRect(NSPoint(x: anchor.midX, y: anchor.midY), $0.frame, false)
        } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let size = panelSize
        let gap: CGFloat = 6
        var x = anchor.midX - size.width / 2
        var y = anchor.minY - gap - size.height
        let minX = visible.minX + 8
        let maxX = visible.maxX - size.width - 8
        if maxX >= minX {
            x = min(max(x, minX), maxX)
        }
        if y < visible.minY + 8 {
            y = min(visible.minY + 8, visible.maxY - size.height - 8)
        }
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    private func startClickMonitors() {
        stopClickMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.dismissIfOutside(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.hide()
                return nil
            }
            // 仅当历史面板是 key window 时接管 ⌘C，避免抢设置窗口文本框的复制
            if event.type == .keyDown, HistoryPanel.isCommandC(event), self.panel?.isKeyWindow == true {
                if self.chipSelection.copyToPasteboard() {
                    return nil
                }
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                self.dismissIfOutside(event)
            }
            return event
        }
    }

    private func stopClickMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func dismissIfOutside(_ event: NSEvent) {
        let location = NSEvent.mouseLocation
        if let frame = panel?.frame, frame.contains(location) { return }
        if let buttonWindow = anchorItem?.button?.window, buttonWindow.frame.contains(location) {
            // 点在竖线占位符上时，由按钮的 toggle 负责关面板，避免先关再被打开
            return
        }
        hide()
    }

    func windowWillClose(_ notification: Notification) {
        stopClickMonitors()
    }
}

private final class HistoryPanel: NSPanel {
    var onPerformCopy: (() -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.isCommandC(event), onPerformCopy?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if Self.isCommandC(event), onPerformCopy?() == true {
            return
        }
        super.keyDown(with: event)
    }

    static func isCommandC(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), !flags.contains(.option), !flags.contains(.control) else {
            return false
        }
        if event.charactersIgnoringModifiers?.lowercased() == "c" { return true }
        return event.keyCode == 8
    }
}

final class ExplosionSelection: ObservableObject {
    @Published var selectedIDs: Set<String> = []
    @Published var fragments: [ExplosionFragment] = []
    @Published var sourceText: String = ""
    @Published var justCopied = false

    func prepare(chips: [ExplosionFragment], source: String) {
        if sourceText != source || fragments.map(\.id) != chips.map(\.id) {
            selectedIDs = []
            justCopied = false
        }
        fragments = chips
        sourceText = source
    }

    func toggle(_ id: String) {
        justCopied = false
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    func selectRange(from startID: String, to endID: String) {
        justCopied = false
        guard let start = fragments.firstIndex(where: { $0.id == startID }),
              let end = fragments.firstIndex(where: { $0.id == endID }) else { return }
        let lower = min(start, end)
        let upper = max(start, end)
        selectedIDs = Set(fragments[lower...upper].map(\.id))
    }

    func clear() {
        selectedIDs = []
        justCopied = false
    }

    @discardableResult
    func copyToPasteboard() -> Bool {
        let items = fragments
            .filter { selectedIDs.contains($0.id) }
            .sorted { $0.sourceRange.location < $1.sourceRange.location }
        guard !items.isEmpty else { return false }
        let text = Self.join(items, source: sourceText)
        let ok = ClipboardHistoryStore.shared.copyText(text)
        if ok {
            justCopied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                if self?.justCopied == true {
                    self?.justCopied = false
                }
            }
        }
        return ok
    }

    private static func join(_ items: [ExplosionFragment], source: String) -> String {
        guard let first = items.first else { return "" }
        var result = first.value
        var previous = first
        let ns = source as NSString
        for item in items.dropFirst() {
            let gapStart = NSMaxRange(previous.sourceRange)
            let gapEnd = item.sourceRange.location
            var gap = ""
            if gapEnd > gapStart, gapStart >= 0, gapEnd <= ns.length {
                gap = ns.substring(with: NSRange(location: gapStart, length: gapEnd - gapStart))
            }
            if shouldJoinTight(previous.value, item.value, gap: gap) {
                result += item.value
            } else {
                result += " " + item.value
            }
            previous = item
        }
        return result
    }

    private static func shouldJoinTight(_ left: String, _ right: String, gap: String) -> Bool {
        if isPunctuationToken(right) { return true }
        if isCJKTokenEnd(left), isCJKTokenStart(right) { return true }
        if gap.isEmpty { return true }
        return false
    }

    private static func isPunctuationToken(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.unicodeScalars.allSatisfy {
            CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0)
        }
    }

    private static func isCJKTokenStart(_ value: String) -> Bool {
        value.first.map(isCJK(_:)) ?? false
    }

    private static func isCJKTokenEnd(_ value: String) -> Bool {
        value.last.map(isCJK(_:)) ?? false
    }

    private static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            let value = scalar.value
            return (0x4E00...0x9FFF).contains(value)
                || (0x3400...0x4DBF).contains(value)
                || (0x3040...0x30FF).contains(value)
                || (0xF900...0xFAFF).contains(value)
        }
    }
}

private struct ChipFramePreference: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

// MARK: - 界面（蒸馏浅色卡片）

struct ClipboardHistoryPanelView: View {
    @ObservedObject var store: ClipboardHistoryStore
    @ObservedObject var selection: ExplosionSelection
    var onClose: () -> Void

    @State private var copiedID: UUID?
    @State private var explodedID: UUID?
    @State private var explodedFragments: [ExplosionFragment] = []
    @State private var confirmClear = false
    @State private var pendingDeleteID: UUID?
    @State private var chipFrames: [String: CGRect] = [:]
    @State private var dragAnchorID: String?
    @State private var isChipDragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(IBTheme.hairline)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(IBTheme.page)
        .preferredColorScheme(.light)
        .focusable()
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("剪贴板历史")
                .font(IBTheme.cardTitle)
                .foregroundStyle(IBTheme.ink)
            Spacer()
            if confirmClear {
                SecondaryButton(title: "取消") {
                    confirmClear = false
                }
                Button {
                    store.clearAll()
                    confirmClear = false
                    pendingDeleteID = nil
                } label: {
                    Text("确认清空")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(red: 0.75, green: 0.22, blue: 0.18))
                        )
                }
                .buttonStyle(.plain)
                .help("将删除全部历史记录")
            } else if !store.items.isEmpty {
                SecondaryButton(title: "清空", systemImage: "trash") {
                    pendingDeleteID = nil
                    confirmClear = true
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var content: some View {
        if !store.isEnabled {
            emptyState(
                symbol: "pause.circle",
                title: "已关闭记录",
                subtitle: "可在设置的「状态栏」页重新打开。打开分隔线后，点击这条竖线就能回到这里。"
            )
        } else if store.items.isEmpty {
            emptyState(
                symbol: "clipboard",
                title: "还没有记录",
                subtitle: "复制文本、图片或文件后，会出现在这里。点一下即可重新拷贝。"
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(store.items) { item in
                        historyRow(item)
                    }
                }
                .padding(14)
            }
        }
    }

    private func emptyState(symbol: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 10) {
            Spacer(minLength: 24)
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(IBTheme.inkTertiary)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(IBTheme.ink)
            Text(subtitle)
                .font(IBTheme.caption)
                .foregroundStyle(IBTheme.inkSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 28)
            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var canExplodeItem: (ClipboardHistoryItem) -> Bool {
        { item in
            item.kind == .text && !(item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    private func historyRow(_ item: ClipboardHistoryItem) -> some View {
        let exploded = explodedID == item.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    if store.copyItem(item) {
                        copiedID = item.id
                                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            if copiedID == item.id { copiedID = nil }
                        }
                    }
                    confirmClear = false
                    pendingDeleteID = nil
                } label: {
                    HStack(alignment: .center, spacing: 12) {
                        preview(for: item)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.previewText)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(IBTheme.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(copiedID == item.id ? "已拷贝" : timeString(item.createdAt))
                                .font(.system(size: 11))
                                .foregroundStyle(copiedID == item.id ? IBTheme.ok : IBTheme.inkTertiary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if canExplodeItem(item) {
                    Button {
                        confirmClear = false
                        pendingDeleteID = nil
                        selection.clear()
                        if explodedID == item.id {
                            explodedID = nil
                            explodedFragments = []
                        } else {
                            explodedID = item.id
                            explodedFragments = Self.chips(from: item.text ?? "")
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles")
                            Text("大爆炸")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(exploded ? Color.white : IBTheme.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(exploded ? IBTheme.ink : IBTheme.sidebar)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(IBTheme.border, lineWidth: exploded ? 0 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("拆出电话、邮箱、网址和验证码")
                }

                if pendingDeleteID == item.id {
                    Button {
                        pendingDeleteID = nil
                    } label: {
                        Text("取消")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(IBTheme.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(IBTheme.sidebar)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(IBTheme.border, lineWidth: 1)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    Button {
                        store.remove(item)
                        pendingDeleteID = nil
                        if explodedID == item.id {
                            explodedID = nil
                            explodedFragments = []
                        }
                    } label: {
                        Text("确认删除")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(red: 0.75, green: 0.22, blue: 0.18))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("删除后无法恢复")
                } else {
                    Button {
                        confirmClear = false
                        pendingDeleteID = item.id
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(IBTheme.inkTertiary)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(IBTheme.sidebar))
                    }
                    .buttonStyle(.plain)
                    .help("删除这条")
                }
            }
            .padding(12)

            if item.isFileRecord {
                fileActions(for: item)
                    .padding(.horizontal, 12)
                    .padding(.bottom, exploded ? 8 : 12)
            }

            if exploded {
                explosionSection(for: item)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: IBTheme.innerRadius, style: .continuous)
                .fill(IBTheme.card)
                .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: IBTheme.innerRadius, style: .continuous)
                .stroke(
                    copiedID == item.id ? IBTheme.ok.opacity(0.35) : IBTheme.border,
                    lineWidth: 1
                )
        )
    }

    private func fileActions(for item: ClipboardHistoryItem) -> some View {
        let urls = item.actionableFileURLs
        return HStack(spacing: 8) {
            if urls.isEmpty {
                Text("文件已不在原位置，无法打开或转换。")
                    .font(IBTheme.caption)
                    .foregroundStyle(IBTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                fileActionButton(title: "打开", systemImage: "arrow.up.right.square") {
                    pendingDeleteID = nil
                    confirmClear = false
                    ClipboardHistoryController.shared.openFiles(urls)
                }
                fileActionButton(title: "格式转换", systemImage: "arrow.triangle.2.circlepath") {
                    pendingDeleteID = nil
                    confirmClear = false
                    ClipboardHistoryController.shared.convertFiles(urls)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func fileActionButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                Text(title)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(IBTheme.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(IBTheme.sidebar)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(IBTheme.border, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private static func chips(from text: String) -> [ExplosionFragment] {
        let fragments = ClipboardExplosion.explode(text)
        return fragments.filter { $0.kind != .word } + fragments.filter { $0.kind == .word }
    }

    private func explosionSection(for item: ClipboardHistoryItem) -> some View {
        let chips = explodedFragments
        return VStack(alignment: .leading, spacing: 8) {
            if chips.isEmpty {
                Text("没有识别出可拆的词语、电话、邮箱或网址。")
                    .font(IBTheme.caption)
                    .foregroundStyle(IBTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(selection.justCopied ? "已复制" : "按住滑动多选，⌘C 复制")
                    .font(.system(size: 11))
                    .foregroundStyle(selection.justCopied ? IBTheme.ok : IBTheme.inkTertiary)
                chipBoard(chips, source: item.text ?? "")
            }
        }
        .padding(.top, 2)
        .onAppear {
            selection.prepare(chips: chips, source: item.text ?? "")
        }
        .onChange(of: item.id) { _ in
            selection.prepare(chips: chips, source: item.text ?? "")
        }
    }

    private func chipBoard(_ chips: [ExplosionFragment], source: String) -> some View {
        ChipFlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(chips) { fragment in
                explosionChip(fragment)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: ChipFramePreference.self,
                                value: [fragment.id: geo.frame(in: .named("explosionChips"))]
                            )
                        }
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(name: "explosionChips")
        .onPreferenceChange(ChipFramePreference.self) { chipFrames = $0 }
        .contentShape(Rectangle())
        .gesture(chipDragGesture(chips: chips))
        .onAppear {
            selection.prepare(chips: chips, source: source)
        }
    }

    private func chipDragGesture(chips: [ExplosionFragment]) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("explosionChips"))
            .onChanged { value in
                pendingDeleteID = nil
                if dragAnchorID == nil {
                    dragAnchorID = chipID(at: value.startLocation)
                    isChipDragging = false
                }
                let distance = hypot(value.translation.width, value.translation.height)
                if distance > 4 {
                    isChipDragging = true
                }
                guard isChipDragging, let anchor = dragAnchorID else { return }
                if let current = chipID(at: value.location) {
                    selection.selectRange(from: anchor, to: current)
                }
            }
            .onEnded { value in
                let dragged = isChipDragging
                let anchor = dragAnchorID
                dragAnchorID = nil
                isChipDragging = false
                if dragged { return }
                if let id = chipID(at: value.startLocation) ?? anchor {
                    selection.toggle(id)
                } else {
                    selection.clear()
                }
            }
    }

    private func chipID(at point: CGPoint) -> String? {
        chipFrames.first(where: { $0.value.insetBy(dx: -3, dy: -3).contains(point) })?.key
    }

    private func explosionChip(_ fragment: ExplosionFragment) -> some View {
        let selected = selection.selectedIDs.contains(fragment.id)
        return Text(fragment.value)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(selected ? Color.white : IBTheme.ink)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? IBTheme.ink : IBTheme.sidebar)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        selected
                            ? Color.clear
                            : (fragment.kind == .word ? Color.clear : IBTheme.border.opacity(0.65)),
                        lineWidth: 1
                    )
            )
    }

    @ViewBuilder
    private func preview(for item: ClipboardHistoryItem) -> some View {
        let box = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Group {
            if item.kind == .image, let image = store.thumbnailImage(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: item.symbolName)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(IBTheme.inkSecondary)
            }
        }
        .frame(width: 40, height: 40)
        .background(IBTheme.sidebar)
        .clipShape(box)
        .overlay(box.stroke(IBTheme.border, lineWidth: 1))
    }

    private func timeString(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return HistoryTimeFormat.today.string(from: date)
        }
        if calendar.isDateInYesterday(date) {
            return HistoryTimeFormat.yesterday.string(from: date)
        }
        return HistoryTimeFormat.other.string(from: date)
    }
}

private enum HistoryTimeFormat {
    static let today: DateFormatter = make("今天 HH:mm")
    static let yesterday: DateFormatter = make("昨天 HH:mm")
    static let other: DateFormatter = make("M月d日 HH:mm")

    private static func make(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = format
        return formatter
    }
}
