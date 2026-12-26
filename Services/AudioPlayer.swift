import Accelerate
import AVFoundation
import Combine
import Observation

struct AudioEnvelope: Sendable {
    let duration: TimeInterval
    let samples: [Float]

    @concurrent
    static func read(_ url: URL) async throws -> AudioEnvelope {
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let length = file.length
        guard length > 0, format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192),
              let channels = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }

        // Split the timeline into equal spans. The decode buffer stays small even for a long walk.
        let count = min(512, Int(length))
        let division = length.quotientAndRemainder(dividingBy: Int64(count))
        var peaks = [Float](repeating: 0, count: count)
        var cursor: AVAudioFramePosition = 0
        for index in peaks.indices {
            let span = Int64(index + 1)
            let end = division.quotient * span + division.remainder * span / Int64(count)
            while cursor < end {
                try Task.checkCancellation()
                let frames = AVAudioFrameCount(min(Int64(buffer.frameCapacity), end - cursor))
                try file.read(into: buffer, frameCount: frames)
                guard buffer.frameLength > 0 else { break }
                for channel in 0..<Int(format.channelCount) {
                    var peak: Float = 0
                    vDSP_maxmgv(channels[channel], 1, &peak, vDSP_Length(buffer.frameLength))
                    if peak.isFinite { peaks[index] = max(peaks[index], peak) }
                }
                cursor += Int64(buffer.frameLength)
            }
            if cursor < end { break }
        }
        guard cursor > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let scale = max(0.001, peaks.max() ?? 0)
        return AudioEnvelope(
            duration: Double(cursor) / format.sampleRate,
            samples: peaks.map { ($0 / scale).squareRoot() }
        )
    }
}

@MainActor
@Observable
final class SourceAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var duration: TimeInterval = 0
    private(set) var position: TimeInterval = 0
    private(set) var samples: [Float] = []
    private(set) var message: String?
    private(set) var url: URL?
    private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    var isPlaying: Bool { player != nil }

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification)
            .filter { @Sendable notification in
                (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            }
            .merge(with: center.publisher(for: AVAudioSession.routeChangeNotification).filter { @Sendable notification in
                (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            })
            .merge(with: center.publisher(for: AVAudioSession.mediaServicesWereResetNotification))
            .sink { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in self?.pause() }
            }
            .store(in: &subscriptions)
    }

    func load(_ source: URL?, duration estimate: TimeInterval) async {
        pause()
        url = nil
        position = 0
        duration = estimate.isFinite ? max(0, estimate) : 0
        samples = []
        message = nil
        guard let source, source.isFileURL, FileManager.default.isReadableFile(atPath: source.path) else {
            message = "找不到录音文件。"
            return
        }
        url = source
        do {
            let result = try await AudioEnvelope.read(source)
            guard !Task.isCancelled, url == source else { return }
            samples = result.samples
            if !isPlaying { duration = result.duration }
        } catch {
            guard !Task.isCancelled, url == source else { return }
            message = "无法显示录音波形。"
        }
    }

    func toggle() {
        if isPlaying {
            pause()
            return
        }
        guard let url else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            let audio = try AVAudioPlayer(contentsOf: url)
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            duration = audio.duration
            if position >= duration { position = 0 }
            audio.currentTime = position
            audio.delegate = self
            guard audio.play() else { throw CocoaError(.fileReadCorruptFile) }
            player = audio
            message = nil
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, let player = self?.player else { return }
                    self?.position = player.currentTime
                }
            }
        } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            message = "无法播放录音。请稍后重试。"
        }
    }

    func seek(to time: TimeInterval) {
        guard time.isFinite, duration > 0 else { return }
        let target = min(duration, max(0, time))
        if target == duration { pause() }
        position = target
        player?.currentTime = target
    }

    func pause() {
        guard let player else { return }
        ticker?.cancel()
        ticker = nil
        position = player.currentTime
        player.delegate = nil
        player.stop()
        self.player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finish(ObjectIdentifier(player), success: flag)
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        finish(ObjectIdentifier(player), success: false)
    }

    private nonisolated func finish(_ id: ObjectIdentifier, success: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let player, ObjectIdentifier(player) == id else { return }
            pause()
            if success {
                position = duration
            } else {
                message = "录音播放已中断。"
            }
        }
    }
}
