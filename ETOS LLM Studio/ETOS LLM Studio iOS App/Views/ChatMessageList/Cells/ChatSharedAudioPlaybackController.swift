import AVFoundation
import Foundation
import ETOSCore

@MainActor
final class ChatSharedAudioPlaybackController: NSObject, AVAudioPlayerDelegate {
    struct State {
        var playing = false
        var loading = false
        var elapsed: TimeInterval = 0
        var duration: TimeInterval = 0
        var fraction: Double { duration > 0 ? min(1, max(0, elapsed / duration)) : 0 }
    }

    private var listeners: [String: NSHashTable<ChatMediaAttachmentCell>] = [:]
    private var load: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var file: String?
    private var pendingFraction: Double = 0

    func attach(_ cell: ChatMediaAttachmentCell, fileName: String) {
        let cells = listeners[fileName] ?? NSHashTable<ChatMediaAttachmentCell>.weakObjects()
        cells.add(cell)
        listeners[fileName] = cells
        cell.updateAudio(fileName == file ? state : State())
        updateTicker()
    }

    func detach(_ cell: ChatMediaAttachmentCell, fileName: String) {
        listeners[fileName]?.remove(cell)
        if listeners[fileName]?.allObjects.isEmpty == true { listeners[fileName] = nil }
        updateTicker()
    }

    private var state: State {
        State(playing: player?.isPlaying == true, loading: load != nil,
              elapsed: player?.currentTime ?? 0, duration: player?.duration ?? 0)
    }

    private func publish() {
        guard let file else { return }
        let current = state
        for cell in listeners[file]?.allObjects ?? [] { cell.updateAudio(current) }
    }

    func toggle(_ fileName: String) {
        guard file == fileName else {
            start(fileName, fraction: 0)
            return
        }
        if let player {
            if player.isPlaying { player.pause() }
            else {
                if player.currentTime >= player.duration { player.currentTime = 0 }
                player.play()
            }
            publish()
            updateTicker()
        } else { stop() }
    }

    func seek(_ fileName: String, fraction: Double) {
        let position = min(1, max(0, fraction))
        guard file == fileName else {
            start(fileName, fraction: position)
            return
        }
        pendingFraction = position
        if let player {
            player.currentTime = position * player.duration
            publish()
        }
    }

    private func start(_ fileName: String, fraction: Double) {
        stop()
        file = fileName
        pendingFraction = fraction
        load = Task { @MainActor [weak self] in
            let data = await Task.detached(priority: .userInitiated) {
                Persistence.loadAudio(fileName: fileName)
            }.value
            guard !Task.isCancelled, let self, self.file == fileName else { return }
            self.load = nil
            do {
                guard let data else { throw CocoaError(.fileReadNoSuchFile) }
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default)
                try session.setActive(true)
                let player = try AVAudioPlayer(data: data)
                player.delegate = self
                player.currentTime = player.duration * self.pendingFraction
                guard player.play() else { throw CocoaError(.fileReadCorruptFile) }
                self.player = player
                self.publish()
                self.updateTicker()
            } catch {
                self.listeners[fileName]?.allObjects.first?.send(.audioFailed(fileName))
                self.stop()
            }
        }
        publish()
    }

    func stop() {
        load?.cancel()
        load = nil
        ticker?.cancel()
        ticker = nil
        player?.delegate = nil
        player?.stop()
        player = nil
        publish()
        file = nil
    }

    /// 离屏继续播放，但没有匹配的可见播放条时完全停止进度刷新。
    private func updateTicker() {
        ticker?.cancel()
        ticker = nil
        guard let file, player?.isPlaying == true, listeners[file]?.allObjects.isEmpty == false else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled, self?.player?.isPlaying == true {
                self?.publish()
                do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == identity else { return }
            self.stop()
        }
    }
}
