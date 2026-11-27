import Foundation

/// 语音资源冷启动和已经出声后的回调丢失分别计时，用户暂停时冻结计时。
struct TTSSystemSpeechTiming {
    static let startupTimeout: TimeInterval = 30

    enum State: Equatable {
        case waiting, finished, startupTimedOut, playbackTimedOut
        case playing(TimeInterval)
    }

    private let playbackTimeout: TimeInterval
    private var lastSample: TimeInterval
    private var wasPaused = false
    private var hasStarted = false
    private var startupElapsed: TimeInterval = 0
    private var playbackElapsed: TimeInterval = 0

    init(estimatedDuration: TimeInterval, now: TimeInterval) {
        playbackTimeout = min(75, max(30, estimatedDuration * 2.2 + 8))
        lastSample = now
    }

    mutating func sample(now: TimeInterval, didStart: Bool, isSpeaking: Bool, isPaused: Bool) -> State {
        let elapsed = wasPaused || isPaused ? 0 : max(0, now - lastSample)
        lastSample = now
        wasPaused = isPaused
        guard !isPaused else { return .waiting }
        if isSpeaking {
            if hasStarted { playbackElapsed += elapsed }
            hasStarted = true
            return playbackElapsed >= playbackTimeout ? .playbackTimedOut : .playing(playbackElapsed)
        }
        if didStart || hasStarted { return .finished }
        startupElapsed += elapsed
        return startupElapsed >= Self.startupTimeout ? .startupTimedOut : .waiting
    }
}
