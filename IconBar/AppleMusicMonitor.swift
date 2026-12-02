import Foundation
import AppKit

// MARK: - Apple Music 正在播放

struct MusicTrackInfo: Equatable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
}

enum MusicPlayback: Equatable {
    case off
    case stopped
    case paused(track: MusicTrackInfo, position: TimeInterval)
    case playing(track: MusicTrackInfo, position: TimeInterval, sampledAt: Date)

    var track: MusicTrackInfo? {
        switch self {
        case .off, .stopped: return nil
        case .paused(let track, _), .playing(let track, _, _): return track
        }
    }

    var isPlaying: Bool {
        if case .playing = self { return true }
        return false
    }

    /// 根据上次采样外推当前播放进度，让歌词更跟拍。
    func estimatedPosition(at date: Date = Date()) -> TimeInterval {
        switch self {
        case .off, .stopped:
            return 0
        case .paused(_, let position):
            return position
        case .playing(let track, let position, let sampledAt):
            let value = position + date.timeIntervalSince(sampledAt)
            if track.duration > 0 {
                return min(max(0, value), track.duration)
            }
            return max(0, value)
        }
    }
}

final class AppleMusicMonitor {
    static let shared = AppleMusicMonitor()

    private var script: NSAppleScript?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var isRefreshing = false
    private var didPromptForAccess = false
    private var lastErrorMessage: String?

    private(set) var playback: MusicPlayback = .off
    private(set) var permissionDenied = false
    /// 给界面看的简短原因，比如权限或脚本失败。
    private(set) var statusHint: String?

    var onChange: ((MusicPlayback) -> Void)?

    /// 用明确的 playing/paused/stopped，避免系统把播放状态本地化后解析失败。
    private let source = """
tell application "Music"
  try
    set stateText to "stopped"
    if player state is playing then
      set stateText to "playing"
    else if player state is paused then
      set stateText to "paused"
    else
      return "stopped"
    end if
    set tr to current track
    set trackName to name of tr as string
    set trackArtist to ""
    try
      set trackArtist to artist of tr as string
    end try
    set trackAlbum to ""
    try
      set trackAlbum to album of tr as string
    end try
    set trackDuration to 0
    try
      set trackDuration to duration of tr
    end try
    set trackPosition to 0
    try
      set trackPosition to player position
    end try
    set trackId to ""
    try
      set trackId to persistent ID of tr as string
    end try
    if trackId is "" then
      try
        set trackId to database ID of tr as string
      end try
    end if
    if trackId is "" then
      set trackId to trackName & " | " & trackArtist & " | " & trackAlbum
    end if
    return trackId & linefeed & trackName & linefeed & trackArtist & linefeed & trackAlbum & linefeed & (trackDuration as string) & linefeed & (trackPosition as string) & linefeed & stateText
  on error errMsg number errNum
    return "error" & linefeed & (errNum as string) & linefeed & errMsg
  end try
end tell
"""

    private init() {
        script = NSAppleScript(source: source)
        var compileError: NSDictionary?
        _ = script?.compileAndReturnError(&compileError)
        if let compileError {
            NSLog("IconBar Music script compile error: %@", compileError)
        }
    }

    func start() {
        stop()
        let dnc = DistributedNotificationCenter.default()
        let names = ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo"]
        for name in names {
            let token = dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                self?.applyPlayerInfo(note.userInfo)
                self?.refresh()
            }
            observers.append(token)
        }

        requestAccessThenStartPolling()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for token in observers {
            DistributedNotificationCenter.default().removeObserver(token)
        }
        observers.removeAll()
    }

    /// 首次在主线程执行脚本，必要时短暂转为普通应用，方便弹出“控制音乐”授权框。
    private func requestAccessThenStartPolling() {
        let run: () -> Void = { [weak self] in
            self?.refresh()
            self?.startTimer()
        }
        if didPromptForAccess {
            run()
            return
        }
        didPromptForAccess = true
        let previous = NSApp.activationPolicy()
        if previous == .accessory {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if previous == .accessory {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return
        }
        guard !isRefreshing, let script else { return }
        isRefreshing = true
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        isRefreshing = false

        if let error {
            lastErrorMessage = (error[NSAppleScript.errorMessage] as? String)
            let code = Self.errorCode(error)
            NSLog("IconBar Music script error %@: %@", String(describing: code), lastErrorMessage ?? "")
            permissionDenied = Self.isPermissionError(code)
            if permissionDenied {
                statusHint = "点击以允许访问 Apple Music"
                publish(.off)
                return
            }
            // 脚本失败时先保留通知里拿到的曲目，避免界面完全空白
            if playback.track == nil {
                statusHint = "无法读取 Apple Music 播放状态"
                publish(.off)
            }
            return
        }

        let text = result.stringValue ?? ""
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if parts.first == "error" {
            let code = parts.count > 1 ? Int(parts[1].trimmingCharacters(in: .whitespaces)) : nil
            lastErrorMessage = parts.count > 2 ? parts[2] : text
            permissionDenied = Self.isPermissionError(code)
            statusHint = permissionDenied ? "点击以允许访问 Apple Music" : "无法读取 Apple Music 播放状态"
            if permissionDenied || playback.track == nil {
                publish(.off)
            }
            return
        }

        permissionDenied = false
        lastErrorMessage = nil
        let parsed = Self.parse(text)
        if parsed.track != nil || parsed == .stopped || parsed == .off {
            statusHint = nil
        }
        publish(parsed)
    }

    private func applyPlayerInfo(_ userInfo: [AnyHashable: Any]?) {
        guard let userInfo else { return }
        // 作为 AppleScript 失败时的后备，至少能拿到歌名去搜词
        if playback.track != nil { return }
        let title = (userInfo["Name"] as? String) ?? ""
        guard !title.isEmpty else { return }
        let artist = (userInfo["Artist"] as? String) ?? ""
        let album = (userInfo["Album"] as? String) ?? ""
        var duration: TimeInterval = 0
        if let total = userInfo["Total Time"] as? NSNumber {
            duration = total.doubleValue / 1000.0
        } else if let total = userInfo["Total Time"] as? Int {
            duration = TimeInterval(total) / 1000.0
        }
        let state = ((userInfo["Player State"] as? String) ?? "").lowercased()
        let track = MusicTrackInfo(
            id: "info:\(title)|\(artist)|\(album)",
            title: title,
            artist: artist,
            album: album,
            duration: duration
        )
        if state.contains("play") && !state.contains("pause") {
            publish(.playing(track: track, position: 0, sampledAt: Date()))
        } else if state.contains("pause") {
            publish(.paused(track: track, position: 0))
        }
    }

    private func publish(_ playback: MusicPlayback) {
        self.playback = playback
        onChange?(playback)
    }

    private static func errorCode(_ error: NSDictionary) -> Int? {
        if let number = error[NSAppleScript.errorNumber] as? NSNumber {
            return number.intValue
        }
        if let value = error[NSAppleScript.errorNumber] as? Int {
            return value
        }
        return nil
    }

    private static func isPermissionError(_ code: Int?) -> Bool {
        guard let code else { return false }
        // errAEEventNotPermitted / errAEEventWouldRequireUserConsent / errAEPrivilegeError
        return code == -1743 || code == -1744 || code == -10004
    }

    private static func parse(_ text: String) -> MusicPlayback {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "off" { return .off }
        if trimmed == "stopped" { return .stopped }
        if trimmed.hasPrefix("error") { return .off }
        let parts = trimmed.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 7 else { return .stopped }
        let duration = TimeInterval(parts[4].replacingOccurrences(of: ",", with: ".")) ?? 0
        let position = TimeInterval(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0
        let track = MusicTrackInfo(
            id: parts[0],
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            duration: duration
        )
        let state = parts[6].lowercased()
        if state.contains("play") && !state.contains("pause") {
            return .playing(track: track, position: position, sampledAt: Date())
        }
        if state.contains("pause") {
            return .paused(track: track, position: position)
        }
        return .stopped
    }
}
