import Foundation

/// 音声スレッドから、文字起こし・GPT-Live・入力レベル表示へ振り分ける。
final class AudioRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var _segments: LiveSegments?
    private var _live: (@Sendable ([Float]) -> Void)?
    private var _level: (@Sendable (Float) -> Void)?
    private var lastLevel = Date.distantPast

    var segments: LiveSegments? { get { read { _segments } } set { read { _segments = newValue } } }
    var live: (@Sendable ([Float]) -> Void)? { get { read { _live } } set { read { _live = newValue } } }
    var level: (@Sendable (Float) -> Void)? { get { read { _level } } set { read { _level = newValue } } }
    private func read<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    func push(_ samples: [Float]) {
        let (segments, live, level) = read { () -> (LiveSegments?, (@Sendable ([Float]) -> Void)?, (@Sendable (Float) -> Void)?) in
            let due = Date().timeIntervalSince(lastLevel) > 0.08
            if due { lastLevel = Date() }
            return (_segments, _live, due ? _level : nil)
        }
        segments?.push(samples)
        live?(samples)
        level?(AudioLevel.meter(AudioLevel.rms(samples)))
    }
}

/// 認識処理が追いつく分だけ映像を渡す。
final class FrameThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var last = Date.distantPast
    func take(interval: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !busy, Date().timeIntervalSince(last) >= interval else { return false }
        busy = true
        last = Date()
        return true
    }
    func done() { lock.lock(); busy = false; lock.unlock() }
}
