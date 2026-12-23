import AVFoundation
import AppKit

/// Plays one audio file at a time, right from the file list.
@MainActor
final class AudioPlayer {
    static let shared = AudioPlayer()
    /// `changed` when something else plays, pauses or stops; `progressed` twice a second while the time goes on.
    static let changed = Notification.Name("AudioPlayerChanged")
    static let progressed = Notification.Name("AudioPlayerProgressed")

    private(set) var url: URL?
    private(set) var isPlaying = false
    let player = AVPlayer()
    private var ticks: Any?
    private var failure: NSKeyValueObservation?
    /// Where the sound was started.
    private weak var window: NSWindow?

    private init() {
        ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isPlaying == true { NotificationCenter.default.post(name: Self.progressed, object: nil) } }
        }
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func toggle(_ file: URL) {
        if file != url {
            let item = AVPlayerItem(url: file)
            failure = item.observe(\.status) { [weak self] item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor in if self?.url == file { NSSound.beep(); self?.stop() } }
            }
            player.replaceCurrentItem(with: item)
            url = file
            window = NSApp.keyWindow
            isPlaying = false
        }
        isPlaying.toggle()
        isPlaying ? player.play() : player.pause()
        announce()
    }

    func stop() {
        guard url != nil else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        failure = nil
        url = nil
        isPlaying = false
        announce()
    }

    /// Stops unless the sound belongs to another window.
    func stop(in place: NSWindow?) { if window == nil || window === place { stop() } }

    /// How much of the file has played, from 0 to 1.
    var progress: Double {
        guard let length = player.currentItem?.duration, length.isNumeric, length.seconds > 0 else { return 0 }
        return min(max(player.currentTime().seconds / length.seconds, 0), 1)
    }

    /// "Playing song.mp3, 0:12 of 3:40"
    var summary: String? {
        guard let url else { return nil }
        func clock(_ time: CMTime) -> String? {
            guard time.isNumeric else { return nil }
            let seconds = Int(time.seconds)
            return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
        }
        let length = (player.currentItem?.duration).flatMap(clock).map { " of " + $0 } ?? ""
        return "\(isPlaying ? "Playing" : "Paused") \(url.lastPathComponent), \(clock(player.currentTime()) ?? "0:00")" + length
    }

    private func announce() { NotificationCenter.default.post(name: Self.changed, object: nil) }
}
