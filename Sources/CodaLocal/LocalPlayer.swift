import SwiftUI
import AVFoundation
import Combine
import MediaPlayer

@MainActor
final class LocalPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = LocalPlayer()
    @Published private(set) var tracks: [LocalTrack] = []
    @Published private(set) var current: LocalTrack?
    @Published private(set) var playing = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var lyrics: [LocalLyric] = []
    @Published private(set) var artwork: Data?
    @Published private(set) var importing = false
    @Published var error: String?
    @Published var shuffled = false { didSet { rebuildQueue() } }
    @Published var repeatMode: RepeatMode = .all
    @Published var volume: Double = 1 { didSet { audio?.volume = Float(volume) } }

    enum RepeatMode: String, CaseIterable {
        case all = "列表循环", one = "单曲循环", off = "不循环"
        var icon: String { self == .one ? "repeat.1" : "repeat" }
    }

    let library: LocalLibrary
    private var audio: AVAudioPlayer?
    private var timer: AnyCancellable?
    private var queue: [UUID] = []
    private var sourceQueue: [UUID] = []
    private var available = true
    #if os(iOS)
    private var interruption: AnyCancellable?
    #endif

    init(library: LocalLibrary = LocalLibrary(root: LocalLibrary.defaultRoot())) {
        self.library = library
        super.init()
        do { tracks = try library.load() }
        catch { available = false; self.error = "无法读取本地曲库：\(error.localizedDescription)" }
        timer = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            self?.tick()
        }
        #if os(iOS)
        interruption = NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
                self?.pause()
            }
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }; return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }; return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }; return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }; return .success
        }
        commands.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }; return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = position.positionTime
            Task { @MainActor in self?.seek(time) }; return .success
        }
        #endif
    }

    func importFiles(_ urls: [URL]) {
        guard available, !importing else { return }
        importing = true
        let existing = Set(tracks.map(\.digest))
        let library = self.library
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> ([LocalTrack], [String]) in
                var hashes = existing
                var added: [LocalTrack] = []
                var failures: [String] = []
                for root in urls {
                    let scoped = root.startAccessingSecurityScopedResource()
                    defer { if scoped { root.stopAccessingSecurityScopedResource() } }
                    do {
                        let candidates = try LocalLibrary.candidates(root)
                        if candidates.isEmpty { failures.append(root.lastPathComponent + ": 没有支持的音频"); continue }
                        for file in candidates {
                            do {
                                if let track = try await library.importTrack(file, excluding: hashes) {
                                    hashes.insert(track.digest)
                                    added.append(track)
                                }
                            } catch { failures.append(file.lastPathComponent + ": " + error.localizedDescription) }
                        }
                    } catch { failures.append(root.lastPathComponent + ": " + error.localizedDescription) }
                }
                return (added, failures)
            }.value
            defer { importing = false }
            do {
                try library.save(tracks + result.0)
                tracks += result.0
            } catch {
                for track in result.0 { library.deleteFiles(track) }
                self.error = error.localizedDescription
                return
            }
            if !result.1.isEmpty { error = result.1.prefix(8).joined(separator: "\n") }
        }
    }

    /// Import a completed local file through the same decoder and deduplication path.
    /// Returns false for an identical file already in the library.
    func importCompletedFile(_ file: URL, attribution: LocalImportMetadata) async throws -> Bool {
        guard available, !importing else {
            throw NSError(domain: "Coda.LocalImport", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "曲库不可用或正在导入，请稍后重试。"])
        }
        importing = true
        defer { importing = false }
        let existing = Set(tracks.map(\.digest))
        let library = self.library
        let imported = try await Task.detached(priority: .userInitiated) {
            try await library.importTrack(file, excluding: existing, attribution: attribution)
        }.value
        guard let track = imported else { return false }
        do {
            try Task.checkCancellation()
            try library.save(tracks + [track])
            tracks.append(track)
            return true
        } catch {
            library.deleteFiles(track)
            throw error
        }
    }

    func matching(_ query: String, favorites: Bool) -> [LocalTrack] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return tracks.filter { track in
            (!favorites || track.favorite) && (query.isEmpty ||
                [track.title, track.artist, track.album, track.filename].contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    func toggleFavorite(_ track: LocalTrack) {
        guard available, let index = tracks.firstIndex(where: { $0.id == track.id }) else { return }
        var updated = tracks
        updated[index].favorite.toggle()
        do { try library.save(updated); tracks = updated; if current?.id == track.id { current = updated[index] } }
        catch { self.error = error.localizedDescription }
    }

    func remove(_ track: LocalTrack) {
        guard available, !importing else { return }
        let updated = tracks.filter { $0.id != track.id }
        do {
            try library.save(updated)
            if current?.id == track.id { stop() }
            tracks = updated
            queue.removeAll { $0 == track.id }
            sourceQueue.removeAll { $0 == track.id }
            library.deleteFiles(track)
        } catch { self.error = error.localizedDescription }
    }

    func play(_ track: LocalTrack, in list: [LocalTrack]? = nil) {
        if let list { sourceQueue = list.map(\.id); rebuildQueue(startingAt: track.id) }
        if !queue.contains(track.id) { sourceQueue = tracks.map(\.id); rebuildQueue(startingAt: track.id) }
        do {
            let url = library.audioURL(track)
            try LocalLibrary.requireLocal(url)
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let next = try AVAudioPlayer(contentsOf: url)
            next.volume = Float(volume)
            next.delegate = self
            guard next.prepareToPlay() else { throw LocalLibraryError.unsupported }
            audio?.stop()
            guard next.play() else { stop(); throw LocalLibraryError.unsupported }
            audio = next
            current = track
            elapsed = 0
            duration = next.duration
            playing = true
            artwork = try? Data(contentsOf: library.artworkURL(track))
            lyrics = (try? String(contentsOf: library.lyricsURL(track), encoding: .utf8)).map(LocalLyric.parse) ?? []
            publishNowPlaying()
        } catch { self.error = error.localizedDescription }
    }

    func toggle() { playing ? pause() : resume() }
    func resume() {
        if let audio {
            #if os(iOS)
            do { try AVAudioSession.sharedInstance().setActive(true) } catch { self.error = error.localizedDescription; return }
            #endif
            if audio.currentTime >= audio.duration || elapsed >= duration { audio.currentTime = 0; elapsed = 0 }
            playing = audio.play()
            if !playing { error = "无法继续播放。" }
            publishNowPlaying()
        } else if let first = tracks.first { play(first, in: tracks) }
    }
    func pause() { audio?.pause(); playing = false; publishNowPlaying() }
    func seek(_ time: TimeInterval) {
        guard let audio, time.isFinite else { return }
        audio.currentTime = min(max(0, time), audio.duration)
        elapsed = audio.currentTime
        publishNowPlaying()
    }

    func next() { advance(automatic: false) }
    func previous() {
        if elapsed > 3 { seek(0); return }
        guard let current, let i = queue.firstIndex(of: current.id), !queue.isEmpty else { return }
        let index = i > 0 ? i - 1 : (repeatMode == .all ? queue.count - 1 : 0)
        if let track = tracks.first(where: { $0.id == queue[index] }) { play(track) }
    }

    private func advance(automatic: Bool) {
        guard let current, let index = queue.firstIndex(of: current.id) else { return }
        if automatic && repeatMode == .one { play(current); return }
        let nextIndex = index + 1
        if nextIndex < queue.count || (repeatMode == .all && !queue.isEmpty) {
            let id = queue[nextIndex % queue.count]
            if let track = tracks.first(where: { $0.id == id }) { play(track); return }
        }
        pause()
        if automatic { seek(duration) }
    }

    private func rebuildQueue(startingAt id: UUID? = nil) {
        let selected = id ?? current?.id
        if shuffled {
            let remaining = sourceQueue.filter { $0 != selected }.shuffled()
            queue = selected.map { sourceQueue.contains($0) ? [$0] + remaining : remaining } ?? remaining
        } else {
            queue = sourceQueue
        }
    }

    private func tick() {
        guard let audio, playing else { return }
        elapsed = audio.currentTime
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let audio = self.audio, ObjectIdentifier(audio) == identity else { return }
            if flag { self.advance(automatic: true) }
            else { self.pause(); self.error = "本地音频播放中断。" }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let identity = ObjectIdentifier(player)
        let message = error?.localizedDescription ?? "无法解码本地音频。"
        Task { @MainActor [weak self] in
            guard let self, let audio = self.audio, ObjectIdentifier(audio) == identity else { return }
            self.pause()
            self.error = message
        }
    }

    private func stop() {
        audio?.stop(); audio = nil; current = nil
        elapsed = 0; duration = 0; playing = false; artwork = nil; lyrics = []
        publishNowPlaying()
    }

    func cycleRepeat() {
        let modes = RepeatMode.allCases
        repeatMode = modes[((modes.firstIndex(of: repeatMode) ?? 0) + 1) % modes.count]
    }

    private func publishNowPlaying() {
        #if os(iOS)
        guard let current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.artist,
            MPMediaItemPropertyAlbumTitle: current.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
        ]
        #endif
    }
}
