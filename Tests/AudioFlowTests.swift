import AVFAudio
import PDFKit
import XCTest
@testable import DayPage

@MainActor
final class AudioFlowTests: XCTestCase {
    func testWalkToChecklistPDFAndRestoredAudio() async throws {
        let space = try TestSpace()
        defer { space.clear() }
        let source = try XCTUnwrap(Bundle(for: AudioFlowTests.self).url(forResource: "ShortWalk", withExtension: "m4a"))
        let book = await space.open()
        book.importAudio(source)
        await book.waitForProcessing()

        XCTAssertNil(book.message)
        XCTAssertEqual(book.panel, .editor)
        let draft = try XCTUnwrap(book.proposal)
        XCTAssertEqual(draft.kind, .imported)
        XCTAssertEqual(draft.stage, .draft)
        XCTAssertEqual(draft.duration, 21.45, accuracy: 0.25)
        let transcript = draft.original.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false)
        let text = try XCTUnwrap(transcript)
        let opening = try XCTUnwrap(text.range(of: "今天最重要"))
        let middle = try XCTUnwrap(text.range(of: "设计稿"))
        let ending = try XCTUnwrap(text.range(of: "向日葵"))
        XCTAssertLessThan(opening.lowerBound, middle.lowerBound)
        XCTAssertLessThan(middle.lowerBound, ending.lowerBound)
        XCTAssertEqual(draft.plan.focus.count, 3)
        for (item, word) in zip(draft.plan.focus, ["报价", "场地", "设计稿"]) {
            XCTAssertTrue(item.title.contains(word), item.title)
        }
        XCTAssertTrue(draft.plan.later.contains { $0.title.contains("咖啡") })
        XCTAssertTrue(draft.plan.notes.contains { $0.contains("向日葵") })

        await book.accept(draft.plan)
        book.correct(draft.original + "（仅供校对）")
        book.toggle(try XCTUnwrap(draft.plan.focus.first).id)
        await book.waitForChanges()
        XCTAssertNil(book.message)
        let reopened = await space.open()
        let ready = try XCTUnwrap(reopened.current)
        XCTAssertEqual(ready.id, draft.id)
        XCTAssertEqual(ready.stage, .ready)
        XCTAssertEqual(ready.original, draft.original)
        XCTAssertEqual(ready.correction, draft.original + "（仅供校对）")
        XCTAssertEqual(ready.plan.finishedCount, 1)

        let output = space.root.appendingPathComponent("walk.pdf")
        try PrintDocument.pdf(for: ready).write(to: output, options: .atomic)
        let document = try XCTUnwrap(PDFDocument(url: output))
        XCTAssertEqual(document.pageCount, 1)
        let printed = try XCTUnwrap(document.string).filter { !$0.isWhitespace }
        for phrase in ["报价", "场地", "设计稿", "咖啡", "向日葵"] {
            XCTAssertTrue(printed.contains(phrase), phrase)
        }
        XCTAssertFalse(printed.contains("仅供校对"))

        await reopened.move(ready.id, toTrash: true)
        XCTAssertTrue(reopened.pages.isEmpty)
        let history = await space.open()
        XCTAssertEqual(history.deleted, [ready])
        await history.move(ready.id, toTrash: false)
        history.select(ready.id)
        XCTAssertEqual(history.current, ready)
        await history.showSource()
        guard case let .source(url)? = history.panel else { return XCTFail("未能打开原文") }
        let restored = try XCTUnwrap(url)
        XCTAssertNotEqual(restored, source)
        XCTAssertEqual(try Data(contentsOf: restored), try Data(contentsOf: source))
        let audio = try AVAudioPlayer(contentsOf: restored)
        XCTAssertEqual(audio.duration, ready.duration, accuracy: 0.25)
        let player = SourceAudioPlayer()
        await player.load(restored, duration: ready.duration)
        XCTAssertNil(player.message)
        XCTAssertTrue(player.samples.contains { $0 > 0 })
        XCTAssertFalse(player.isPlaying)
    }

    func testNamedRecordingAndManualChecklistSurviveLateTranscription() async throws {
        let space = try TestSpace()
        defer { space.clear() }
        let store = PageStore(root: space.root)
        let pending = try await store.createRecording()
        let input = WalkInput(url: pending.url)
        try input.start()
        var page = pending.page
        page.duration = try XCTUnwrap(input.close())
        try await store.save(page)

        let book = await space.open()
        book.select(page.id)
        book.rename(page.id, "出门前的安排")
        book.correct("今天必须预约体检。")
        book.process()
        await book.waitForProcessing()
        let manual = try XCTUnwrap(book.proposal?.plan)
        await book.accept(manual)
        book.correct(nil)
        await book.waitForChanges()
        let restored = await space.open()
        XCTAssertEqual(restored.current?.title, "出门前的安排")
        XCTAssertEqual(restored.current?.text, "")
        XCTAssertEqual(restored.current?.stage, .ready)

        await restored.showSource()
        guard case let .source(url)? = restored.panel else { return XCTFail("未能打开录音") }
        XCTAssertNotNil(url)
        restored.process()
        await restored.waitForProcessing()
        XCTAssertNil(restored.message)
        XCTAssertEqual(restored.proposal?.plan.focus.count, 3)
        restored.closePanel()
        let reopened = await space.open()
        XCTAssertEqual(reopened.current?.title, "出门前的安排")
        XCTAssertEqual(reopened.current?.plan, manual)
        XCTAssertEqual(reopened.current?.stage, .ready)
        XCTAssertTrue(reopened.current?.original.contains("向日葵") == true)
    }

    func testBrokenImportLeavesExistingChecklistIntact() async throws {
        let space = try TestSpace()
        defer { space.clear() }
        let book = await space.open()
        book.writing = "上午给小林发报价。"
        await book.submitText()
        await book.waitForProcessing()
        let plan = try XCTUnwrap(book.proposal?.plan)
        await book.accept(plan)
        let saved = try XCTUnwrap(book.current)
        XCTAssertEqual(saved.stage, .ready)

        let broken = space.root.appendingPathComponent("broken.m4a")
        try Data("invalid audio".utf8).write(to: broken)
        book.importAudio(broken)
        await book.waitForProcessing()
        XCTAssertTrue(book.message?.isEmpty == false)
        XCTAssertNil(book.panel)
        XCTAssertNil(book.proposal)
        XCTAssertEqual(book.current, saved)
        let reopened = await space.open()
        XCTAssertEqual(reopened.pages, [saved])
        XCTAssertEqual(reopened.current, saved)
        XCTAssertTrue(reopened.deleted.isEmpty)
    }

    @MainActor
    private struct TestSpace {
        let root: URL
        let preferences: UserDefaults

        init() throws {
            let name = "AudioFlow-" + UUID().uuidString
            root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
            preferences = try XCTUnwrap(UserDefaults(suiteName: name))
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        }

        func open() async -> DayBook {
            let book = DayBook(store: PageStore(root: root), preferences: preferences, isolation: root.lastPathComponent)
            book.language = .chinese
            book.mode = .rules
            await book.start()
            XCTAssertNil(book.message)
            return book
        }

        func clear() {
            preferences.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
    }
}
