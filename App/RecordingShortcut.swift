import AppIntents
import Foundation
import Observation

struct StartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "开始录音"
    static let description: IntentDescription? = IntentDescription("打开“早页”并开始录音。")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        RecordingRequests.shared.enqueue()
        return .result()
    }
}

@available(iOS, deprecated: 26.0, message: "Use supportedModes.")
extension StartRecordingIntent {
    static var openAppWhenRun: Bool { true }
}

struct DayPageShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: ["用\(.applicationName)开始录音", "在\(.applicationName)录音"],
            shortTitle: "开始录音",
            systemImageName: "mic.fill"
        )
    }
}

/// The active scene consumes the request once it can present the recorder.
@MainActor
@Observable
final class RecordingRequests {
    static let shared = RecordingRequests()
    private(set) var pending = false

    private let lifetime: Duration
    @ObservationIgnored private var deadline: ContinuousClock.Instant?
    @ObservationIgnored private var expiration: Task<Void, Never>?

    init(lifetime: Duration = .seconds(8)) {
        self.lifetime = lifetime
    }

    func enqueue() {
        let now = ContinuousClock.now
        if let deadline, now < deadline { return }
        expiration?.cancel()
        let end = now.advanced(by: lifetime)
        deadline = end
        pending = true
        expiration = Task { [weak self] in
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.discard()
        }
    }

    func consume() -> Bool {
        guard let deadline else { return false }
        defer { discard() }
        // After suspension the clock may have passed the deadline before the timer ran.
        return ContinuousClock.now < deadline
    }

    func discard() {
        expiration?.cancel()
        expiration = nil
        deadline = nil
        pending = false
    }
}
