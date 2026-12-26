#if targetEnvironment(simulator)
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import DayPage

/// Run the production SwiftUI hierarchy in the iOS test host. Only the microphone is replaced.
/// This is a presentation integration test, distinct from the tap-driven XCUITests.
@MainActor
final class NativeFlowTests: XCTestCase {
    func testWalkToPaper() async throws {
        let run = UUID().uuidString
        let root = URL.temporaryDirectory.appending(path: run, directoryHint: .isDirectory)
        let suite = "DayPage.NativeFlow.\(run)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let book = DayBook(store: PageStore(root: root), preferences: preferences, isolation: suite)
        await book.start()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try XCTUnwrap(scene.windows.first { $0.isKeyWindow } ?? scene.windows.first)
        let controller = window.rootViewController
        let appearance = window.overrideUserInterfaceStyle
        defer {
            window.rootViewController = controller
            window.overrideUserInterfaceStyle = appearance
        }
        var input: Recorder?
        let home = DayPageRoot(book: book, makeRecorder: { url in
            if let input { return input }
            let recorder = Recorder(device: WalkInput(url: url))
            input = recorder
            return recorder
        })
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(rootView: home)
        window.makeKeyAndVisible()

        func frame(_ name: String, settle: Int = 1150) async throws {
            try await Task.sleep(for: .milliseconds(settle))
            XCTAssertEqual(window.windowScene?.activationState, .foregroundActive)
            window.layoutIfNeeded()
            let rendered = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let data = try XCTUnwrap(rendered.pngData())
            XCTAssertGreaterThan(data.count, 8_000, "\(name) 的画面为空")
            let image = XCTAttachment(data: data, uniformTypeIdentifier: UTType.png.identifier)
            image.name = "\(name).png"
            image.lifetime = .keepAlways
            self.add(image)
            let stamp = ISO8601DateFormatter().string(from: .now)
            print("DAYPAGE \(stamp) \(name) \(Int(window.bounds.width))x\(Int(window.bounds.height))")
            let marker = URL.temporaryDirectory.appending(path: "DayPage.current-frame")
            try "\(run)\t\(stamp)\t\(name)\n".write(to: marker, atomically: true, encoding: .utf8)
            try await Task.sleep(for: .milliseconds(480))
        }

        try await frame("01-Today")
        await book.prepareRecording()
        try await frame("02-Recording", settle: 3800)
        let recorder = try XCTUnwrap(input)
        XCTAssertEqual(recorder.phase, .recording)
        XCTAssertGreaterThan(recorder.duration, 0)
        recorder.pause()
        try await frame("03-Paused")
        XCTAssertEqual(recorder.phase, .paused(""))
        recorder.resume()
        try await Task.sleep(for: .milliseconds(780))
        let duration = try XCTUnwrap(recorder.finish())
        await book.finishRecording(duration: duration)
        try await frame("04-Transcribing", settle: 720)
        await book.waitForProcessing()
        XCTAssertNil(book.message)
        XCTAssertEqual(book.panel, .editor)
        let proposed = try XCTUnwrap(book.proposal)
        XCTAssertEqual(proposed.plan.focus.count, 3)
        try await frame("05-Review")
        await book.accept(proposed.plan)
        XCTAssertEqual(book.current?.stage, .ready)
        try await frame("06-Checklist")
        book.toggle(try XCTUnwrap(proposed.plan.focus.first?.id))
        XCTAssertEqual(book.current?.plan.finishedCount, 1)
        await book.waitForChanges()
        try await frame("07-Checked")
        await book.showSource()
        try await frame("08-Source")
        book.panel = nil
        try await Task.sleep(for: .milliseconds(900))
        book.panel = .print
        try await frame("09-Print", settle: 1950)
        let pdf = try PrintDocument.pdf(for: XCTUnwrap(book.current))
        let file = XCTAttachment(data: pdf, uniformTypeIdentifier: UTType.pdf.identifier)
        file.name = "DayPage-A4.pdf"
        file.lifetime = .keepAlways
        add(file)
        book.panel = nil
        try await Task.sleep(for: .milliseconds(900))
        book.panel = .history
        try await frame("10-History")
        book.panel = nil
        try await Task.sleep(for: .milliseconds(900))
        book.panel = .settings
        try await frame("11-Settings")
        book.panel = nil
        try await Task.sleep(for: .milliseconds(900))
        window.overrideUserInterfaceStyle = .dark
        try await frame("12-Dark")
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(rootView: home.dynamicTypeSize(.accessibility2))
        try await frame("13-LargeText")
        XCTAssertNil(book.message)
    }
}
#endif
