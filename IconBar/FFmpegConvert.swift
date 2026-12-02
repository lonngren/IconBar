import AppKit
import Foundation
import SwiftUI

// MARK: - FFmpeg 查找

enum FFmpegLocator {
    static let defaultsKey = "ffmpegPath"

    static var customPath: String? {
        get { UserDefaults.standard.string(forKey: defaultsKey) }
        set {
            if let newValue, !newValue.isEmpty {
                UserDefaults.standard.set(newValue, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
            NotificationCenter.default.post(name: .iconBarFFmpegPathDidChange, object: nil)
        }
    }

    static func resolved() -> String? {
        if let custom = customPath, isExecutable(custom) {
            return custom
        }
        for path in [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/opt/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ] where isExecutable(path) {
            return path
        }
        if let fromShell = shellWhich(), isExecutable(fromShell) {
            return fromShell
        }
        return nil
    }

    static func ffprobe(for ffmpeg: String) -> String? {
        let dir = (ffmpeg as NSString).deletingLastPathComponent
        let candidate = (dir as NSString).appendingPathComponent("ffprobe")
        return isExecutable(candidate) ? candidate : nil
    }

    static var statusText: String {
        if let path = resolved() {
            if customPath == path {
                return "已选择 \(path)"
            }
            return "已检测到 \(path)"
        }
        return "未找到 FFmpeg。可用 Homebrew 安装，或手动选择程序。"
    }

    static func isExecutable(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }

    private static func shellWhich() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lic", "command -v ffmpeg"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty == false) ? text : nil
    }
}

extension Notification.Name {
    static let iconBarFFmpegPathDidChange = Notification.Name("IconBarFFmpegPathDidChange")
}

// MARK: - 媒体与预设

enum MediaKind: String {
    case video, audio, image

    var title: String {
        switch self {
        case .video: return "视频"
        case .audio: return "音频"
        case .image: return "图片"
        }
    }
}

struct MediaFile: Identifiable {
    let id = UUID()
    let url: URL
    let kind: MediaKind
    var duration: Double = 0
    var width: Int = 0
    var height: Int = 0
    var hasAudio: Bool = false
    var byteCount: Int64 = 0

    var name: String { url.lastPathComponent }
}

enum ConvertQuality: String, CaseIterable, Identifiable {
    case high, medium, low
    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: return "更高"
        case .medium: return "标准"
        case .low: return "更小"
        }
    }
}

enum ConvertResolution: String, CaseIterable, Identifiable {
    case original, p1080, p720, p480
    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "保持原样"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .p480: return "480p"
        }
    }

    var maxHeight: Int? {
        switch self {
        case .original: return nil
        case .p1080: return 1080
        case .p720: return 720
        case .p480: return 480
        }
    }
}

enum OutputLocation: String, CaseIterable, Identifiable {
    case sameFolder, desktop, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sameFolder: return "原文件所在文件夹"
        case .desktop: return "桌面"
        case .custom: return "其他位置…"
        }
    }
}

enum ConvertPreset: String, CaseIterable, Identifiable {
    case videoMP4
    case videoHEVC
    case videoCompress
    case videoGIF
    case extractMP3
    case extractAAC
    case audioMP3
    case audioM4A
    case audioWAV
    case audioFLAC
    case imageJPG
    case imagePNG

    var id: String { rawValue }

    var title: String {
        switch self {
        case .videoMP4: return "转为 MP4"
        case .videoHEVC: return "转为 HEVC"
        case .videoCompress: return "压缩体积"
        case .videoGIF: return "转为 GIF"
        case .extractMP3: return "提取 MP3"
        case .extractAAC: return "提取 AAC"
        case .audioMP3: return "转为 MP3"
        case .audioM4A: return "转为 M4A"
        case .audioWAV: return "转为 WAV"
        case .audioFLAC: return "转为 FLAC"
        case .imageJPG: return "转为 JPG"
        case .imagePNG: return "转为 PNG"
        }
    }

    var detail: String {
        switch self {
        case .videoMP4: return "兼容性最好"
        case .videoHEVC: return "同样画质，体积更小"
        case .videoCompress: return "压成更小的 MP4"
        case .videoGIF: return "适合短片段和表情"
        case .extractMP3: return "只保留音轨"
        case .extractAAC: return "只保留音轨"
        case .audioMP3: return "通用音频格式"
        case .audioM4A: return "适合苹果设备"
        case .audioWAV: return "无损、文件较大"
        case .audioFLAC: return "无损压缩"
        case .imageJPG: return "通用照片格式"
        case .imagePNG: return "适合透明图"
        }
    }

    var accepted: Set<MediaKind> {
        switch self {
        case .videoMP4, .videoHEVC, .videoCompress, .videoGIF, .extractMP3, .extractAAC:
            return [.video]
        case .audioMP3, .audioM4A, .audioWAV, .audioFLAC:
            return [.audio, .video]
        case .imageJPG, .imagePNG:
            return [.image]
        }
    }

    var showsQuality: Bool { self != .audioWAV && self != .imagePNG }
    var showsResolution: Bool {
        switch self {
        case .videoMP4, .videoHEVC, .videoCompress, .videoGIF: return true
        default: return false
        }
    }

    var outputExtension: String {
        switch self {
        case .videoMP4, .videoHEVC, .videoCompress: return "mp4"
        case .videoGIF: return "gif"
        case .extractMP3, .audioMP3: return "mp3"
        case .extractAAC, .audioM4A: return "m4a"
        case .audioWAV: return "wav"
        case .audioFLAC: return "flac"
        case .imageJPG: return "jpg"
        case .imagePNG: return "png"
        }
    }

    var filenameSuffix: String {
        switch self {
        case .videoCompress: return "-压缩"
        case .extractMP3, .extractAAC: return "-音频"
        default: return "-转换"
        }
    }

    static func available(for files: [MediaFile]) -> [ConvertPreset] {
        let kinds = Set(files.map(\.kind))
        return allCases.filter { !$0.accepted.isDisjoint(with: kinds) }
    }
}

// MARK: - 会话

final class ConvertSession: ObservableObject {
    enum Phase {
        case probing
        case missingFFmpeg
        case ready
        case running
        case finished
    }

    @Published var phase: Phase = .probing
    @Published var files: [MediaFile] = []
    @Published var skipped: Int = 0
    @Published var preset: ConvertPreset = .videoMP4
    @Published var quality: ConvertQuality = .medium
    @Published var resolution: ConvertResolution = .original
    @Published var outputLocation: OutputLocation = .sameFolder
    @Published var customFolder: URL?
    @Published var ffmpegPath: String?
    @Published var currentIndex: Int = 0
    @Published var currentName: String = ""
    @Published var fraction: Double = 0
    @Published var statusText: String = "正在识别文件…"
    @Published var outputs: [URL] = []
    @Published var failures: [(name: String, message: String)] = []
    @Published var elapsed: TimeInterval = 0

    private var sourceURLs: [URL]
    private var process: Process?
    private var cancelled = false
    private var timer: Timer?
    private var startedAt: Date?

    init(urls: [URL]) {
        sourceURLs = urls
    }

    var applicableFiles: [MediaFile] {
        files.filter { preset.accepted.contains($0.kind) }
    }

    var summary: String {
        let groups = Dictionary(grouping: files, by: \.kind)
        let parts = [MediaKind.video, .audio, .image].compactMap { kind -> String? in
            guard let count = groups[kind]?.count, count > 0 else { return nil }
            return "\(count) 个\(kind.title)"
        }
        let size = ByteCountFormatter.string(fromByteCount: files.reduce(0) { $0 + $1.byteCount }, countStyle: .file)
        var text = parts.isEmpty ? "没有可转换的文件" : parts.joined(separator: " · ")
        if !files.isEmpty { text += " · \(size)" }
        if skipped > 0 { text += " · 跳过 \(skipped) 项" }
        return text
    }

    func prepare() {
        phase = .probing
        statusText = "正在识别文件…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let ffmpeg = FFmpegLocator.resolved()
            let collected = MediaScanner.collect(from: self.sourceURLs)
            let probed = MediaScanner.probe(collected, ffmpeg: ffmpeg)
            DispatchQueue.main.async {
                self.ffmpegPath = ffmpeg
                self.files = probed.files
                self.skipped = probed.skipped
                if ffmpeg == nil {
                    self.phase = .missingFFmpeg
                    self.statusText = FFmpegLocator.statusText
                    return
                }
                let available = ConvertPreset.available(for: probed.files)
                if let first = available.first {
                    self.preset = first
                }
                self.phase = .ready
                self.statusText = self.summary
            }
        }
    }

    func refreshFFmpeg() {
        let path = FFmpegLocator.resolved()
        ffmpegPath = path
        if path == nil {
            if phase != .running { phase = .missingFFmpeg }
        } else if phase == .missingFFmpeg {
            phase = files.isEmpty ? .probing : .ready
            if files.isEmpty { prepare() }
        }
    }

    func start() {
        guard phase == .ready || phase == .finished else { return }
        let targets = applicableFiles
        guard !targets.isEmpty else { return }
        cancelled = false
        outputs = []
        failures = []
        currentIndex = 0
        fraction = 0
        elapsed = 0
        phase = .running
        startedAt = Date()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let started = self.startedAt else { return }
            self.elapsed = Date().timeIntervalSince(started)
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        runNext(targets)
    }

    func cancel() {
        cancelled = true
        process?.terminate()
        process = nil
        timer?.invalidate()
        timer = nil
        if phase == .running {
            phase = outputs.isEmpty && failures.isEmpty ? .ready : .finished
            statusText = outputs.isEmpty ? "已取消" : "已取消，完成 \(outputs.count) 个"
        }
    }

    func revealOutputs() {
        let urls = outputs
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func runNext(_ targets: [MediaFile]) {
        if cancelled {
            finishIfNeeded()
            return
        }
        guard currentIndex < targets.count else {
            finishIfNeeded()
            return
        }
        let file = targets[currentIndex]
        guard let ffmpeg = FFmpegLocator.resolved() else {
            phase = .missingFFmpeg
            return
        }
        guard let output = outputURL(for: file) else {
            failures.append((file.name, "无法确定保存位置"))
            currentIndex += 1
            runNext(targets)
            return
        }

        currentName = file.name
        fraction = 0
        statusText = "正在转换 \(currentIndex + 1)/\(targets.count)"

        let args = commandArguments(for: file, output: output)
        FFmpegRunner.run(
            ffmpeg: ffmpeg,
            arguments: args,
            duration: file.duration,
            bind: { [weak self] process in self?.process = process },
            progress: { [weak self] value in
                DispatchQueue.main.async { self?.fraction = value }
            },
            completion: { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.process = nil
                    switch result {
                    case .success:
                        if FileManager.default.fileExists(atPath: output.path) {
                            self.outputs.append(output)
                        } else {
                            self.failures.append((file.name, "没有生成输出文件"))
                        }
                    case .failure(let error):
                        try? FileManager.default.removeItem(at: output)
                        if !self.cancelled {
                            self.failures.append((file.name, error.localizedDescription))
                        }
                    }
                    self.currentIndex += 1
                    self.runNext(targets)
                }
            }
        )
    }

    private func finishIfNeeded() {
        timer?.invalidate()
        timer = nil
        process = nil
        phase = .finished
        if cancelled && outputs.isEmpty && failures.isEmpty {
            statusText = "已取消"
        } else if failures.isEmpty {
            statusText = "已完成 \(outputs.count) 个文件"
            fraction = 1
        } else {
            statusText = "完成 \(outputs.count) 个，失败 \(failures.count) 个"
        }
    }

    private func outputDirectory(for file: MediaFile) -> URL? {
        switch outputLocation {
        case .sameFolder:
            return file.url.deletingLastPathComponent()
        case .desktop:
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        case .custom:
            return customFolder
        }
    }

    private func outputURL(for file: MediaFile) -> URL? {
        guard let directory = outputDirectory(for: file) else { return nil }
        let ext = preset.outputExtension
        let stem = file.url.deletingPathExtension().lastPathComponent
        let sameExt = file.url.pathExtension.lowercased() == ext
        let base = sameExt ? stem + preset.filenameSuffix : stem
        return uniqueURL(in: directory, base: base, ext: ext)
    }

    private func uniqueURL(in directory: URL, base: String, ext: String) -> URL {
        var url = directory.appendingPathComponent("\(base).\(ext)")
        var index = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base)-\(index).\(ext)")
            index += 1
        }
        return url
    }

    private func commandArguments(for file: MediaFile, output: URL) -> [String] {
        var args = ["-hide_banner", "-nostdin", "-y", "-i", file.url.path, "-progress", "pipe:1", "-nostats"]
        switch preset {
        case .videoMP4:
            args += ["-map", "0:v:0", "-map", "0:a?", "-c:v", "libx264", "-crf", crf(forHEVC: false), "-preset", "medium", "-pix_fmt", "yuv420p"]
            args += scaleFilter.map { ["-vf", $0] } ?? []
            args += ["-c:a", "aac", "-b:a", aacBitrate, "-movflags", "+faststart"]
        case .videoHEVC:
            args += ["-map", "0:v:0", "-map", "0:a?", "-c:v", "libx265", "-crf", crf(forHEVC: true), "-preset", "medium", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"]
            args += scaleFilter.map { ["-vf", $0] } ?? []
            args += ["-c:a", "aac", "-b:a", aacBitrate, "-movflags", "+faststart"]
        case .videoCompress:
            args += ["-map", "0:v:0", "-map", "0:a?", "-c:v", "libx264", "-crf", crf(forHEVC: false, tighter: true), "-preset", "medium", "-pix_fmt", "yuv420p"]
            args += scaleFilter.map { ["-vf", $0] } ?? []
            args += ["-c:a", "aac", "-b:a", aacBitrate, "-movflags", "+faststart"]
        case .videoGIF:
            args += ["-filter_complex", gifFilter, "-an"]
        case .extractMP3, .audioMP3:
            args += ["-vn", "-c:a", "libmp3lame", "-q:a", mp3Quality]
        case .extractAAC, .audioM4A:
            args += ["-vn", "-c:a", "aac", "-b:a", aacBitrate]
        case .audioWAV:
            args += ["-vn", "-c:a", "pcm_s16le"]
        case .audioFLAC:
            args += ["-vn", "-c:a", "flac", "-compression_level", flacLevel]
        case .imageJPG:
            args += ["-frames:v", "1", "-q:v", jpgQuality]
        case .imagePNG:
            args += ["-frames:v", "1"]
        }
        args.append(output.path)
        return args
    }

    private func crf(forHEVC: Bool, tighter: Bool = false) -> String {
        let high = forHEVC ? 20 : 18
        let mid = forHEVC ? 26 : 23
        let low = forHEVC ? 32 : 28
        let bump = tighter ? 2 : 0
        switch quality {
        case .high: return String(high + bump)
        case .medium: return String(mid + bump)
        case .low: return String(low + bump)
        }
    }

    private var mp3Quality: String {
        switch quality {
        case .high: return "0"
        case .medium: return "2"
        case .low: return "4"
        }
    }

    private var aacBitrate: String {
        switch quality {
        case .high: return "256k"
        case .medium: return "192k"
        case .low: return "128k"
        }
    }

    private var flacLevel: String {
        switch quality {
        case .high: return "8"
        case .medium: return "5"
        case .low: return "2"
        }
    }

    private var jpgQuality: String {
        switch quality {
        case .high: return "2"
        case .medium: return "5"
        case .low: return "8"
        }
    }

    private var scaleFilter: String? {
        guard let height = resolution.maxHeight else { return nil }
        return "scale=-2:'min(\(height),ih)'"
    }

    private var gifFilter: String {
        let (fps, width): (Int, Int)
        switch quality {
        case .high: fps = 15; width = 720
        case .medium: fps = 12; width = 540
        case .low: fps = 8; width = 360
        }
        if let height = resolution.maxHeight {
            let cap = min(width, Int(Double(height) * 16.0 / 9.0))
            return "fps=\(fps),scale='min(\(cap),iw)':-2:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse"
        }
        return "fps=\(fps),scale='min(\(width),iw)':-2:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse"
    }
}

// MARK: - 扫描与探测

enum MediaScanner {
    static let videoExts: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "wmv", "flv", "webm", "ts", "m2ts", "mts",
        "mpg", "mpeg", "3gp", "3g2", "ogv", "vob", "rmvb", "asf", "gif"
    ]
    static let audioExts: Set<String> = [
        "mp3", "aac", "m4a", "wav", "flac", "aiff", "aif", "ogg", "opus", "wma", "caf", "ape"
    ]
    static let imageExts: Set<String> = [
        "jpg", "jpeg", "png", "bmp", "tif", "tiff", "webp", "heic", "heif"
    ]

    static func kind(for url: URL) -> MediaKind? {
        let ext = url.pathExtension.lowercased()
        if videoExts.contains(ext) { return .video }
        if audioExts.contains(ext) { return .audio }
        if imageExts.contains(ext) { return .image }
        return nil
    }

    static func collect(from urls: [URL], limit: Int = 100) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        for url in urls {
            if result.count >= limit { break }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                guard let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) else { continue }
                for case let file as URL in enumerator {
                    if result.count >= limit { break }
                    if kind(for: file) != nil {
                        result.append(file)
                    }
                }
            } else if kind(for: url) != nil {
                result.append(url)
            }
        }
        return result
    }

    static func probe(_ urls: [URL], ffmpeg: String?) -> (files: [MediaFile], skipped: Int) {
        var files: [MediaFile] = []
        var skipped = 0
        let ffprobe = ffmpeg.flatMap { FFmpegLocator.ffprobe(for: $0) }
        for url in urls {
            guard var file = makeFile(url) else {
                skipped += 1
                continue
            }
            if let ffprobe {
                applyProbe(ffprobe, to: &file)
            }
            files.append(file)
        }
        return (files, skipped)
    }

    private static func makeFile(_ url: URL) -> MediaFile? {
        guard let kind = kind(for: url) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? Int64) ?? 0
        return MediaFile(url: url, kind: kind, byteCount: size)
    }

    private static func applyProbe(_ ffprobe: String, to file: inout MediaFile) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = [
            "-v", "error",
            "-print_format", "json",
            "-show_format",
            "-show_streams",
            file.url.path
        ]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return
        }
        guard process.terminationStatus == 0 else { return }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let format = json["format"] as? [String: Any],
           let text = format["duration"] as? String,
           let duration = Double(text) {
            file.duration = duration
        }
        let streams = json["streams"] as? [[String: Any]] ?? []
        for stream in streams {
            let type = stream["codec_type"] as? String
            if type == "audio" {
                file.hasAudio = true
            }
            if type == "video", (stream["disposition"] as? [String: Any])?["attached_pic"] as? Int != 1 {
                file.width = stream["width"] as? Int ?? file.width
                file.height = stream["height"] as? Int ?? file.height
                if file.duration == 0, let text = stream["duration"] as? String, let duration = Double(text) {
                    file.duration = duration
                }
            }
        }
    }
}

// MARK: - 运行 FFmpeg

enum FFmpegRunner {
    struct ConvertError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func run(
        ffmpeg: String,
        arguments: [String],
        duration: Double,
        bind: @escaping (Process) -> Void,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = arguments
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            var errData = Data()
            stderr.fileHandleForReading.readabilityHandler = { handle in
                errData.append(handle.availableData)
            }
            var leftover = Data()
            stdout.fileHandleForReading.readabilityHandler = { handle in
                leftover.append(handle.availableData)
                while let range = leftover.range(of: Data("\n".utf8)) {
                    let lineData = leftover.subdata(in: leftover.startIndex..<range.lowerBound)
                    leftover.removeSubrange(leftover.startIndex..<range.upperBound)
                    if let line = String(data: lineData, encoding: .utf8),
                       let value = parseProgress(line, duration: duration) {
                        progress(value)
                    }
                }
            }

            do {
                try process.run()
                DispatchQueue.main.async { bind(process) }
                process.waitUntilExit()
            } catch {
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                completion(.failure(error))
                return
            }

            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            errData.append(stderr.fileHandleForReading.readDataToEndOfFile())

            if process.terminationStatus == 0 {
                completion(.success(()))
            } else if process.terminationReason == .uncaughtSignal {
                completion(.failure(ConvertError(message: "已取消")))
            } else {
                let text = String(data: errData, encoding: .utf8) ?? ""
                completion(.failure(ConvertError(message: summarize(stderr: text))))
            }
        }
    }

    private static func parseProgress(_ line: String, duration: Double) -> Double? {
        if line.hasPrefix("progress=end") { return 1 }
        guard duration > 0 else { return nil }
        if line.hasPrefix("out_time_us="), let us = Double(line.dropFirst("out_time_us=".count)) {
            return min(1, max(0, us / (duration * 1_000_000)))
        }
        if line.hasPrefix("out_time_ms="), let ms = Double(line.dropFirst("out_time_ms=".count)) {
            return min(1, max(0, ms / (duration * 1_000)))
        }
        return nil
    }

    private static func summarize(stderr: String) -> String {
        let lines = stderr.split(separator: "\n").map(String.init)
        let useful = lines.reversed().first { line in
            let lower = line.lowercased()
            return !line.isEmpty
                && !lower.contains("frame=")
                && !lower.contains("size=")
                && !line.hasPrefix("[")
        }
        let text = useful ?? lines.suffix(3).joined(separator: " ")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "转换失败" : String(trimmed.prefix(180))
    }
}

// MARK: - 转换窗口

final class ConvertPanelController: NSObject, NSWindowDelegate {
    static let shared = ConvertPanelController()

    private var panel: NSPanel?
    private var session: ConvertSession?
    private var onReuse: (([URL]) -> Void)?
    private var observer: NSObjectProtocol?

    func present(urls: [URL], nearby: NSWindow?, onReuse: @escaping ([URL]) -> Void) {
        self.onReuse = onReuse
        session?.cancel()
        let session = ConvertSession(urls: urls)
        self.session = session

        if panel == nil {
            panel = makePanel()
        }
        updateRoot()
        position(nearby: nearby)
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
        session.prepare()

        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: .iconBarFFmpegPathDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.session?.refreshFFmpeg()
            }
        }
    }

    private func makePanel() -> NSPanel {
        let size = NSSize(width: 420, height: 640)
        let panel = TransferPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "格式转换"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        return panel
    }

    private func updateRoot() {
        guard let panel, let session else { return }
        let host = TransferHostingView(rootView: ConvertPanelView(
            session: session,
            onClose: { [weak self] in self?.panel?.close() },
            onReuse: { [weak self] urls in
                self?.panel?.close()
                self?.onReuse?(urls)
            },
            onPickFFmpeg: { [weak self] in self?.pickFFmpeg() },
            onPickFolder: { [weak self] in self?.pickFolder() }
        ))
        host.frame = NSRect(origin: .zero, size: NSSize(width: 420, height: 640))
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        host.wantsLayer = true
        host.layer?.cornerRadius = 20
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
    }

    private func position(nearby: NSWindow?) {
        guard let panel else { return }
        let size = panel.frame.size
        if let nearby, nearby.isVisible, let screen = nearby.screen ?? NSScreen.main {
            var x = nearby.frame.maxX + 12
            var y = nearby.frame.maxY - size.height
            let visible = screen.visibleFrame
            if x + size.width > visible.maxX - 16 {
                x = nearby.frame.minX - 12 - size.width
            }
            if x < visible.minX + 16 {
                x = min(max(nearby.frame.midX - size.width / 2, visible.minX + 16), visible.maxX - size.width - 16)
            }
            y = min(max(y, visible.minY + 16), visible.maxY - size.height)
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            panel.center()
        }
    }

    private func pickFFmpeg() {
        let open = NSOpenPanel()
        open.canChooseFiles = true
        open.canChooseDirectories = false
        open.allowsMultipleSelection = false
        open.message = "选择 ffmpeg 可执行文件"
        open.prompt = "选择"
        open.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        open.begin { result in
            guard result == .OK, let url = open.url else { return }
            FFmpegLocator.customPath = url.path
            self.session?.refreshFFmpeg()
        }
    }

    private func pickFolder() {
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = false
        open.prompt = "选择"
        open.message = "选择转换结果的保存位置"
        open.begin { [weak self] result in
            guard result == .OK, let url = open.url else { return }
            self?.session?.customFolder = url
            self?.session?.outputLocation = .custom
        }
    }

    func windowWillClose(_ notification: Notification) {
        session?.cancel()
    }
}

// MARK: - 转换界面

struct ConvertPanelView: View {
    @ObservedObject var session: ConvertSession
    var onClose: () -> Void
    var onReuse: ([URL]) -> Void
    var onPickFFmpeg: () -> Void
    var onPickFolder: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch session.phase {
                    case .probing:
                        probingView
                    case .missingFFmpeg:
                        missingView
                    case .ready, .running, .finished:
                        readyView
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .frame(width: 420, height: 640)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: IBTheme.panelRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IBTheme.panelRadius, style: .continuous)
                .stroke(IBTheme.border, lineWidth: 1)
        )
        .preferredColorScheme(.light)
        .onExitCommand(perform: onClose)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(IBTheme.ink)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(IBTheme.navSelected)
                )
            VStack(alignment: .leading, spacing: 1) {
                Text("格式转换")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(IBTheme.ink)
                if !session.applicableFiles.isEmpty {
                    Text("\(session.applicableFiles.count) 个文件可转换")
                        .font(.system(size: 11))
                        .foregroundStyle(IBTheme.inkSecondary)
                }
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(IBTheme.inkTertiary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(IBTheme.navSelected))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var probingView: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(session.statusText)
                .font(IBTheme.body)
                .foregroundStyle(IBTheme.inkSecondary)
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var missingView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                StatusDot(color: IBTheme.warning)
                Text("没有找到 FFmpeg")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(IBTheme.ink)
            }
            Text("转换需要本机的 FFmpeg。如果你用 Homebrew 装过，一般在 /opt/homebrew/bin/ffmpeg。也可以手动选这个程序。")
                .font(IBTheme.caption)
                .foregroundStyle(IBTheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(4)
            HStack(spacing: 10) {
                SecondaryButton(title: "选择程序…", systemImage: "gearshape", action: onPickFFmpeg)
                SecondaryButton(title: "复制安装命令") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("brew install ffmpeg", forType: .string)
                }
            }
        }
        .softCard()
    }

    private var readyView: some View {
        VStack(alignment: .leading, spacing: 16) {
            fileSummary
            if !presets.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel(text: "转换成")
                    presetGrid
                }
                .softCard()
            }
            if session.preset.showsQuality {
                optionRow(title: "画质", items: ConvertQuality.allCases, selection: $session.quality, titleOf: { $0.title })
            }
            if session.preset.showsResolution {
                optionRow(title: "分辨率", items: ConvertResolution.allCases, selection: $session.resolution, titleOf: { $0.title })
            }
            outputPicker
            actionArea
            if !session.failures.isEmpty && session.phase == .finished {
                failureList
            }
        }
    }

    private var fileSummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.files.isEmpty ? "没有可转换的视频、音频或图片" : session.summary)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(IBTheme.ink)
            if session.applicableFiles.count != session.files.count, !session.files.isEmpty {
                Text("当前格式适用于 \(session.applicableFiles.count) 个文件")
                    .font(IBTheme.caption)
                    .foregroundStyle(IBTheme.inkSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .softCard(padding: 14)
    }

    private var presets: [ConvertPreset] {
        ConvertPreset.available(for: session.files)
    }

    private var presetGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 2)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(presets) { item in
                let selected = session.preset == item
                Button {
                    session.preset = item
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(IBTheme.ink)
                        Text(item.detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(IBTheme.inkSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? IBTheme.navSelected : IBTheme.page)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? IBTheme.ink.opacity(0.22) : IBTheme.border, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(session.phase == .running)
            }
        }
    }

    private func optionRow<T: Hashable>(title: String, items: [T], selection: Binding<T>, titleOf: @escaping (T) -> String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: title)
            HStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    let selected = selection.wrappedValue == item
                    Button {
                        selection.wrappedValue = item
                    } label: {
                        Text(titleOf(item))
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(IBTheme.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? IBTheme.navSelected : IBTheme.page)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(selected ? IBTheme.ink.opacity(0.22) : IBTheme.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(session.phase == .running)
                }
            }
        }
        .softCard(padding: 14)
    }

    private var outputPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "保存到")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(OutputLocation.allCases) { location in
                    Button {
                        if location == .custom {
                            onPickFolder()
                        } else {
                            session.outputLocation = location
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: session.outputLocation == location ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 13))
                                .foregroundStyle(session.outputLocation == location ? IBTheme.ink : IBTheme.inkTertiary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(location.title)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(IBTheme.ink)
                                if location == .custom, let folder = session.customFolder {
                                    Text(folder.path)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(IBTheme.inkSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(session.phase == .running)
                }
            }
        }
        .softCard(padding: 14)
    }

    private var actionArea: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.phase == .running {
                progressBlock
                SecondaryButton(title: "停止转换") { session.cancel() }
            } else if session.phase == .finished {
                HStack(spacing: 8) {
                    StatusDot(color: session.failures.isEmpty ? IBTheme.ok : IBTheme.warning)
                    Text(session.statusText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(IBTheme.ink)
                }
                HStack(spacing: 10) {
                    PrimaryButton(
                        title: "用结果继续闪传",
                        enabled: !session.outputs.isEmpty
                    ) {
                        onReuse(session.outputs)
                    }
                    SecondaryButton(title: "在访达中显示") {
                        session.revealOutputs()
                    }
                }
                Button("再转一次") { session.phase = .ready }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IBTheme.inkSecondary)
            } else {
                PrimaryButton(
                    title: startTitle,
                    enabled: !session.applicableFiles.isEmpty && !(session.outputLocation == .custom && session.customFolder == nil)
                ) {
                    session.start()
                }
            }
        }
        .padding(.top, 4)
    }

    private var startTitle: String {
        let count = session.applicableFiles.count
        if count == 0 { return "没有可转换的文件" }
        return "开始转换 \(count) 个文件"
    }

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(session.statusText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(IBTheme.ink)
                Spacer()
                Text(timeText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(IBTheme.inkSecondary)
            }
            MonoProgressBar(value: session.fraction)
            Text(session.currentName)
                .font(.system(size: 11))
                .foregroundStyle(IBTheme.inkSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var timeText: String {
        let seconds = Int(session.elapsed)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private var failureList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                StatusDot(color: IBTheme.warning)
                Text("失败的文件")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IBTheme.ink)
            }
            ForEach(Array(session.failures.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(IBTheme.ink)
                    Text(item.message)
                        .font(.system(size: 11))
                        .foregroundStyle(IBTheme.inkSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .softCard(padding: 14)
    }

    private var panelBackground: some View {
        ZStack {
            IBTheme.page
            IBTheme.pageMint.opacity(0.45)
        }
    }
}
