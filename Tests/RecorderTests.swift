import XCTest
@testable import DayPage

@MainActor
final class RecorderTests: XCTestCase {
    private final class Device: RecordingDevice {
        var onEvent: ((RecordingEvent) -> Void)?
        var onPermissionRequest: (@MainActor () async -> Void)?
        var permissionRequests = 0
        var hasRoom = true
        var granted = true
        var canStart = true
        var power: Float? = 0.42
        var elapsed: TimeInterval = 0
        var closedDuration: TimeInterval?
        var canResume = true
        var actions: [String] = []

        func requestAccess() async -> Bool {
            permissionRequests += 1
            await onPermissionRequest?()
            return granted
        }

        func start() throws {
            actions.append("start")
            if !canStart { throw CocoaError(.fileWriteUnknown) }
        }
        func pause() { actions.append("pause") }
        func resume() throws {
            if !canResume { throw CocoaError(.fileWriteUnknown) }
            actions.append("resume")
        }

        func level() -> Float? { power }
        func close() -> TimeInterval? {
            actions.append("close")
            return closedDuration
        }
    }

    private func foregroundRecorder(_ device: Device) -> Recorder {
        let recorder = Recorder(device: device)
        recorder.isForeground = true
        return recorder
    }

    func testInactiveLaunchWaitsToRequestPermissionAndRecordingSurvivesLock() async {
        let device = Device()
        let recorder = Recorder(device: device)
        await recorder.begin()
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertEqual(device.permissionRequests, 0)
        XCTAssertTrue(device.actions.isEmpty)

        recorder.isForeground = true
        await recorder.begin()
        recorder.isForeground = false
        await recorder.begin()
        XCTAssertEqual(recorder.phase, .recording)
        XCTAssertEqual(device.actions, ["start"])
        recorder.isForeground = true
        await recorder.begin()
        XCTAssertEqual(device.permissionRequests, 1)
        recorder.close()
        XCTAssertEqual(device.actions, ["start", "close"])
    }

    func testPermissionReplyAfterBackgroundWaitsForNextActiveScene() async {
        let device = Device()
        let recorder = foregroundRecorder(device)
        device.onPermissionRequest = { [weak recorder] in recorder?.isForeground = false }
        await recorder.begin()
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertTrue(device.actions.isEmpty)
        await recorder.begin()
        XCTAssertEqual(device.permissionRequests, 1)

        device.onPermissionRequest = nil
        recorder.isForeground = true
        await recorder.begin()
        await recorder.begin()
        XCTAssertEqual(recorder.phase, .recording)
        recorder.close()
        XCTAssertEqual(device.actions, ["start", "close"])
    }

    func testForegroundBeforePermissionReplyDoesNotDuplicateRequestOrResume() async {
        let device = Device()
        let recorder = foregroundRecorder(device)
        device.onPermissionRequest = { [weak recorder] in
            recorder?.isForeground = false
            recorder?.isForeground = true
            await recorder?.begin()
        }
        await recorder.begin()
        XCTAssertEqual(recorder.phase, .recording)
        XCTAssertEqual(device.permissionRequests, 1)
        recorder.isForeground = false
        device.onEvent?(.interruption)
        recorder.resume()
        recorder.isForeground = true
        await recorder.begin()
        guard case .paused = recorder.phase else { return XCTFail("中断后应等待主动继续") }
        XCTAssertEqual(device.actions, ["start", "pause"])
        recorder.resume()
        recorder.close()
        XCTAssertEqual(device.actions, ["start", "pause", "resume", "close"])
    }

    func testNoRecordingBeforePermissionAndNoDuplicateStartAfterGrant() async {
        let device = Device()
        device.granted = false
        let recorder = foregroundRecorder(device)
        await recorder.begin()
        XCTAssertEqual(recorder.phase, .denied)
        XCTAssertEqual(device.actions, [])
        device.granted = true
        await recorder.begin()
        await recorder.begin()
        recorder.close()
        XCTAssertEqual(device.actions, ["start", "close"])
    }

    func testLatePermissionDoesNotReopenDismissedCapture() async {
        let device = Device()
        let recorder = foregroundRecorder(device)
        device.onPermissionRequest = { [weak recorder] in recorder?.close() }
        await recorder.begin()
        XCTAssertEqual(recorder.phase, .closed)
        XCTAssertTrue(device.actions.isEmpty)
    }

    func testFailedStartReleasesTheSessionExactlyOnce() async {
        let device = Device()
        device.canStart = false
        let recorder = foregroundRecorder(device)
        await recorder.begin()
        XCTAssertEqual(recorder.phase, .unavailable("麦克风暂时不可用。请检查麦克风连接后重试。"))
        recorder.close()
        XCTAssertEqual(device.actions, ["start", "close"])
    }

    func testMeterUsesDeviceSamplesAndPausesIfInputCeases() async throws {
        let device = Device()
        device.elapsed = 2.75
        device.power = 0.73
        let recorder = foregroundRecorder(device)
        defer { recorder.close() }
        await recorder.begin()
        let deadline = ContinuousClock.now + .seconds(3)
        while recorder.samples.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(recorder.samples.first, 0.73)
        XCTAssertEqual(recorder.duration, 2.75)
        let previous = recorder.samples
        device.power = nil
        while recorder.phase == .recording && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(recorder.phase, .paused("录音已中断。可继续录音，或轻点“完成”保存。"))
        XCTAssertEqual(recorder.samples, previous)
    }

    func testInterruptionAndInputLossWaitForExplicitResume() async {
        let device = Device()
        let recorder = foregroundRecorder(device)
        await recorder.begin()
        device.elapsed = 15
        device.onEvent?(.interruption)
        device.onEvent?(.interruption)
        XCTAssertEqual(recorder.duration, 15)
        XCTAssertEqual(recorder.phase, .paused("录音已中断。可继续录音，或轻点“完成”保存。"))
        device.canResume = false
        recorder.resume()
        XCTAssertEqual(recorder.phase, .paused("麦克风暂时不可用。请稍后重试，或轻点“完成”保存录音。"))
        device.canResume = true
        recorder.resume()
        device.elapsed = 18
        device.onEvent?(.inputLost)
        XCTAssertEqual(recorder.phase, .paused("音频设备已断开。请确认麦克风可用后继续录音。"))
        device.closedDuration = 18.25
        XCTAssertEqual(recorder.finish(), 18.25)
        device.onEvent?(.stopped)
        XCTAssertNil(recorder.finish())
        recorder.close()
        XCTAssertEqual(recorder.phase, .closed)
        XCTAssertEqual(device.actions, ["start", "pause", "resume", "pause", "close"])
    }

    func testSpaceExhaustionDoesNotRestartOverRecordedAudio() async {
        let device = Device()
        let recorder = foregroundRecorder(device)
        await recorder.begin()
        device.closedDuration = 54
        recorder.pause()
        device.hasRoom = false
        recorder.resume()
        XCTAssertEqual(recorder.phase, .retained("iPhone 储存空间不足。已保留录音。轻点“完成”开始转写。"))
        recorder.resume()
        XCTAssertEqual(recorder.finish(), 54)
        XCTAssertEqual(device.actions, ["start", "pause", "close"])
    }

    func testUnexpectedStopClosesOnceAndKeepsReadablePart() async {
        let device = Device()
        let recorder = foregroundRecorder(device)
        await recorder.begin()
        device.closedDuration = 91
        device.onEvent?(.stopped)
        device.onEvent?(.stopped)
        XCTAssertEqual(recorder.phase, .retained("录音意外停止。已保留录音。轻点“完成”开始转写。"))
        XCTAssertEqual(recorder.finish(), 91)
        XCTAssertEqual(device.actions, ["start", "close"])
    }

    func testLowSpaceBeforeStartAndEmptyRecordingProduceNoSuccess() async {
        let device = Device()
        device.hasRoom = false
        let noSpace = foregroundRecorder(device)
        await noSpace.begin()
        XCTAssertEqual(noSpace.phase, .unavailable("iPhone 储存空间不足。请释放空间后重新录音。"))
        XCTAssertNil(noSpace.finish())
        XCTAssertTrue(device.actions.isEmpty)

        device.hasRoom = true
        let empty = foregroundRecorder(device)
        await empty.begin()
        XCTAssertNil(empty.finish())
        XCTAssertEqual(empty.phase, .unavailable("未录到音频。请检查麦克风后重新录音。"))
    }

    func testReadingFailureAfterAudioRequiresExplicitDecision() async {
        let device = Device()
        let recorder = foregroundRecorder(device)
        await recorder.begin()
        device.elapsed = 41
        XCTAssertNil(recorder.finish())
        XCTAssertEqual(recorder.phase, .retained("暂时无法读取录音。轻点“完成”尝试转写。"))
        XCTAssertEqual(recorder.finish(), 41)
        XCTAssertEqual(device.actions, ["start", "close"])
    }
}
