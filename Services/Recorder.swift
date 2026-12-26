import AVFAudio
import Foundation
import Observation

enum RecordingEvent: Sendable, Equatable {
    case interruption, inputLost, stopped
}

@MainActor
protocol RecordingDevice: AnyObject {
    var onEvent: ((RecordingEvent) -> Void)? { get set }
    var hasRoom: Bool { get }
    var elapsed: TimeInterval { get }
    func requestAccess() async -> Bool
    func start() throws
    func pause()
    func resume() throws
    func level() -> Float?
    func close() -> TimeInterval?
}

@Observable @MainActor
final class Recorder {
    enum Phase: Equatable {
        case idle, requesting, denied, recording
        case paused(String)
        case retained(String)
        case unavailable(String)
        case closed
    }

    private(set) var phase = Phase.idle
    private(set) var duration: TimeInterval = 0
    private(set) var samples: [Float] = []
    @ObservationIgnored var isForeground = false
    private let device: any RecordingDevice
    @ObservationIgnored private var metering: Task<Void, Never>?

    convenience init(url: URL) {
        self.init(device: PhoneMicrophone(url: url))
    }

    init(device: any RecordingDevice) {
        self.device = device
        device.onEvent = { [weak self] in self?.handle($0) }
    }

    func begin() async {
        guard isForeground, !Task.isCancelled, phase == .idle || phase == .denied else { return }
        phase = .requesting
        let granted = await device.requestAccess()
        guard phase == .requesting else { return }
        // A permission sheet can temporarily deactivate the scene before the answer arrives.
        guard isForeground, !Task.isCancelled else {
            phase = .idle
            return
        }
        guard granted else {
            phase = .denied
            return
        }
        guard device.hasRoom else {
            phase = .unavailable("iPhone 储存空间不足。请释放空间后重新录音。")
            return
        }
        do {
            try device.start()
            monitor()
        } catch {
            retain("麦克风暂时不可用。", retry: "请检查麦克风连接后重试。")
        }
    }

    func pause(_ message: String = "") {
        guard phase == .recording else { return }
        stopMetering()
        device.pause()
        phase = .paused(message)
    }

    func resume() {
        guard isForeground, case .paused = phase else { return }
        guard device.hasRoom else {
            retain("iPhone 储存空间不足。", retry: "请释放空间后重新录音。")
            return
        }
        do {
            try device.resume()
            monitor()
        } catch {
            phase = .paused("麦克风暂时不可用。请稍后重试，或轻点“完成”保存录音。")
        }
    }

    func finish() -> TimeInterval? {
        switch phase {
        case .recording, .paused:
            stopMetering()
            guard let recorded = device.close() else {
                phase = duration > 0
                    ? .retained("暂时无法读取录音。轻点“完成”尝试转写。")
                    : .unavailable("未录到音频。请检查麦克风后重新录音。")
                return nil
            }
            duration = recorded
        case .retained:
            break
        default:
            return nil
        }
        phase = .closed
        return duration
    }

    func close() {
        guard phase != .closed else { return }
        stopMetering()
        switch phase {
        case .recording, .paused: _ = device.close()
        default: break
        }
        phase = .closed
    }

    private func monitor() {
        phase = .recording
        metering = Task { [weak self] in
            var nextSpaceCheck = ContinuousClock.now + .seconds(5)
            while !Task.isCancelled {
                let refresh: Duration = self?.isForeground == true ? .milliseconds(65) : .seconds(1)
                try? await Task.sleep(for: refresh)
                guard !Task.isCancelled, let self, phase == .recording else { return }
                if ContinuousClock.now >= nextSpaceCheck {
                    guard device.hasRoom else {
                        retain("iPhone 储存空间不足。", retry: "请释放空间后重新录音。")
                        return
                    }
                    nextSpaceCheck = .now + .seconds(5)
                }
                guard let level = device.level() else {
                    pause("录音已中断。可继续录音，或轻点“完成”保存。")
                    return
                }
                duration = max(duration, device.elapsed)
                if isForeground {
                    if samples.count == 96 { samples.removeFirst() }
                    samples.append(level)
                }
            }
        }
    }

    private func stopMetering() {
        metering?.cancel()
        metering = nil
        if phase == .recording { duration = max(duration, device.elapsed) }
    }

    private func handle(_ event: RecordingEvent) {
        switch event {
        case .inputLost:
            pause("音频设备已断开。请确认麦克风可用后继续录音。")
        case .interruption:
            pause("录音已中断。可继续录音，或轻点“完成”保存。")
        case .stopped:
            switch phase {
            case .recording, .paused: retain("录音意外停止。", retry: "请重新录音。")
            default: break
            }
        }
    }

    private func retain(_ reason: String, retry: String) {
        stopMetering()
        if let recorded = device.close() {
            duration = recorded
            phase = .retained(reason + "已保留录音。轻点“完成”开始转写。")
        } else if duration > 0 {
            phase = .retained("暂时无法读取录音。轻点“完成”尝试转写。")
        } else {
            phase = .unavailable(reason + retry)
        }
    }
}

@MainActor
private final class PhoneMicrophone: NSObject, RecordingDevice, AVAudioRecorderDelegate {
    private let url: URL
    private let session = AVAudioSession.sharedInstance()
    private var recorder: AVAudioRecorder?
    private var observers: [NSObjectProtocol] = []
    private var active = false
    var onEvent: ((RecordingEvent) -> Void)?

    init(url: URL) { self.url = url }

    var hasRoom: Bool {
        let folder = url.deletingLastPathComponent()
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return true }
        return free > 8 * 1024 * 1024
    }

    var elapsed: TimeInterval { recorder?.currentTime ?? 0 }

    func requestAccess() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start() throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        var options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { options.insert(.bluetoothHighQualityRecording) }
        #endif
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        try session.setActive(true)
        active = true
        let audio = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        recorder = audio
        audio.delegate = self
        audio.isMeteringEnabled = true
        observeSession()
        guard audio.record() else { throw CocoaError(.fileWriteUnknown) }
    }

    func pause() { recorder?.pause() }

    func resume() throws {
        try session.setActive(true)
        guard recorder?.record() == true else { throw CocoaError(.fileWriteUnknown) }
    }

    func level() -> Float? {
        guard let recorder, recorder.isRecording else { return nil }
        recorder.updateMeters()
        return min(1, max(0, (recorder.averagePower(forChannel: 0) + 60) / 55))
    }

    func close() -> TimeInterval? {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        if active {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              file.fileFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.fileFormat.sampleRate
    }

    private func observeSession() {
        if #available(iOS 27.0, *) {
            observe(AVAudioSession.didBecomeInactiveNotification) { _ in .interruption }
        } else {
            observe(AVAudioSession.interruptionNotification) { notice in
                let type = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                return type == AVAudioSession.InterruptionType.began.rawValue ? .interruption : nil
            }
        }
        observe(AVAudioSession.routeChangeNotification) { notice in
            let value = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard let value, let reason = AVAudioSession.RouteChangeReason(rawValue: value) else { return nil }
            return reason == .oldDeviceUnavailable || reason == .noSuitableRouteForCategory ? .inputLost : nil
        }
        observe(AVAudioSession.mediaServicesWereResetNotification) { _ in .stopped }
        observe(AVAudioSession.mediaServicesWereLostNotification) { _ in .stopped }
    }

    private func observe(_ name: Notification.Name, decode: @escaping @Sendable (Notification) -> RecordingEvent?) {
        let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] notice in
            guard let event = decode(notice) else { return }
            Task { @MainActor in self?.onEvent?(event) }
        }
        observers.append(token)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in self?.onEvent?(.stopped) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self] in self?.onEvent?(.stopped) }
    }
}
