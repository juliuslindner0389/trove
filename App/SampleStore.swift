import AVFoundation
import FileCore

/// Where Splice keeps its samples.
enum SampleStore {
    static var packs: URL { Plugins.folder("splice") }
    static let accounts = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/com.splice.Splice/users", isDirectory: true)

    /// The loudness along a file, from 0 to 1, for drawing its waveform.
    static func waveform(of url: URL, bars: Int) async -> [Float] {
        await Task.detached {
            guard let file = try? AVAudioFile(forReading: url), file.length > 0, file.length < 48_000 * 120,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                  (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData?[0] else { return [] }
            let count = Int(buffer.frameLength)
            let peaks = (0..<bars).map { bar -> Float in
                let from = bar * count / bars, to = max(from + 1, (bar + 1) * count / bars)
                return stride(from: from, to: min(to, count), by: 4).reduce(0) { max($0, abs(data[$1])) }
            }
            let loudest = max(peaks.max() ?? 0, 0.001)
            return peaks.map { $0 / loudest }
        }.value
    }
}
