import Combine
import MediaPlayer

/// Kulaklık ve kilit ekranı kontrolleri (Spotify, podcast uygulamaları
/// gibi): anlatım çalarken kilit ekranında ve Denetim Merkezi'nde ad,
/// süre ve düğmeler görünür; AirPods'u bir kez sıkınca duraklar ya da
/// devam eder, iki kez sıkınca sonraki bölüme, üç kez sıkınca önceki
/// bölüme geçer. Telefon cepte, ekran kilitliyken de anlatım sürer
/// (arka planda ses izni, project.yml).
@MainActor
final class NarrationRemote {
    static let shared = NarrationRemote()

    private var subscriptions: Set<AnyCancellable> = []
    private var activated = false

    func activate() {
        guard !activated else { return }
        activated = true
        let center = MPRemoteCommandCenter.shared()
        let narrator = Narrator.shared
        center.togglePlayPauseCommand.addTarget { _ in
            MainActor.assumeIsolated { Self.toggle(narrator) }
        }
        center.playCommand.addTarget { _ in
            MainActor.assumeIsolated {
                guard narrator.isActive else { return .noActionableNowPlayingItem }
                if narrator.isPaused { narrator.togglePause() }
                return .success
            }
        }
        center.pauseCommand.addTarget { _ in
            MainActor.assumeIsolated {
                guard narrator.isActive else { return .noActionableNowPlayingItem }
                if !narrator.isPaused { narrator.togglePause() }
                return .success
            }
        }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.addTarget { _ in
            MainActor.assumeIsolated { narrator.skip(by: 10); return .success }
        }
        center.skipBackwardCommand.addTarget { _ in
            MainActor.assumeIsolated { narrator.skip(by: -10); return .success }
        }
        center.nextTrackCommand.addTarget { _ in
            MainActor.assumeIsolated { Self.chapter(narrator, step: 1) }
        }
        center.previousTrackCommand.addTarget { _ in
            MainActor.assumeIsolated { Self.chapter(narrator, step: -1) }
        }
        center.changePlaybackPositionCommand.addTarget { event in
            MainActor.assumeIsolated {
                guard let event = event as? MPChangePlaybackPositionCommandEvent, narrator.duration > 0 else {
                    return .commandFailed
                }
                narrator.seek(to: event.positionTime / narrator.duration)
                return .success
            }
        }
        // Ad, süre ve geçen süre: çalma durumu değişince ve saniyede bir.
        narrator.objectWillChange
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { _ in
                Task { @MainActor in Self.updateNowPlaying(narrator) }
            }
            .store(in: &subscriptions)
    }

    private static func toggle(_ narrator: Narrator) -> MPRemoteCommandHandlerStatus {
        guard narrator.isActive else { return .noActionableNowPlayingItem }
        narrator.togglePause()
        return .success
    }

    private static func chapter(_ narrator: Narrator, step: Int) -> MPRemoteCommandHandlerStatus {
        guard narrator.isActive else { return .noActionableNowPlayingItem }
        if narrator.hasChapters {
            let target = narrator.chapterIndex + step
            if narrator.chapters.indices.contains(target) {
                narrator.play(chapter: target)
                return .success
            }
        }
        narrator.skip(by: step > 0 ? 30 : -30)
        return .success
    }

    private static func updateNowPlaying(_ narrator: Narrator) {
        let center = MPNowPlayingInfoCenter.default()
        guard let title = narrator.currentTitle else {
            center.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "TravelApp",
            MPMediaItemPropertyPlaybackDuration: narrator.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: narrator.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: narrator.isPaused ? 0.0 : narrator.rate,
        ]
        if narrator.chapters.indices.contains(narrator.chapterIndex) {
            let heading = narrator.chapters[narrator.chapterIndex].heading
            if !heading.isEmpty { info[MPMediaItemPropertyAlbumTitle] = heading }
        }
        center.nowPlayingInfo = info
    }
}
