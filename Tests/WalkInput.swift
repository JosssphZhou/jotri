import AVFAudio
import Foundation
@testable import DayPage

/// 宿主测试用固定样本模拟录音。不访问麦克风，提前点完成也会交付完整的 ShortWalk。
@MainActor
final class WalkInput: RecordingDevice {
    var onEvent: ((RecordingEvent) -> Void)?
    let hasRoom = true

    private let url: URL
    private var decoded: AVAudioPCMBuffer?
    private var started: ContinuousClock.Instant?
    private var accumulated: Duration = .zero
    private var duration: TimeInterval?

    init(url: URL) { self.url = url }

    var elapsed: TimeInterval {
        (accumulated + (started?.duration(to: .now) ?? .zero)) / .seconds(1)
    }

    func requestAccess() async -> Bool { true }

    func start() throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        guard let source = Bundle(for: WalkInput.self).url(forResource: "ShortWalk", withExtension: "m4a")
        else { throw CocoaError(.fileReadNoSuchFile) }

        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        guard format.sampleRate == 16_000, format.channelCount == 1,
              let count = AVAudioFrameCount(exactly: input.length), count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
        else { throw CocoaError(.fileReadCorruptFile) }

        try input.read(into: buffer)
        guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let output = try AVAudioFile(forWriting: url, settings: pcm.settings)
        try output.write(from: buffer)
        output.close()

        let recorded = try AVAudioFile(forReading: url)
        duration = Double(recorded.length) / recorded.fileFormat.sampleRate
        decoded = buffer
        started = .now
    }

    func pause() {
        guard let started else { return }
        accumulated += started.duration(to: .now)
        self.started = nil
    }

    func resume() throws {
        guard decoded != nil else { throw CocoaError(.fileReadNoSuchFile) }
        if started == nil { started = .now }
    }

    func level() -> Float? {
        guard started != nil, let decoded, let samples = decoded.floatChannelData?[0] else { return nil }
        // 每次取对应时刻的 65 毫秒音频计算均方根。长时间停留时循环回放。
        let first = Int(elapsed * decoded.format.sampleRate) % Int(decoded.frameLength)
        let frames = min(1_040, Int(decoded.frameLength) - first)
        let window = UnsafeBufferPointer(start: samples.advanced(by: first), count: frames)
        let power = window.reduce(Float.zero) { $0 + $1 * $1 } / Float(frames)
        let decibels = 10 * log10(max(power, 1e-12))
        return min(1, max(0, (decibels + 60) / 55))
    }

    func close() -> TimeInterval? {
        pause()
        decoded = nil
        return duration
    }
}
