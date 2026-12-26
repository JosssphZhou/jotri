import XCTest
@testable import DayPage

@MainActor
final class DayBookTests: XCTestCase {
    private struct Sandbox: Sendable {
        let name = "DayBookTests-\(UUID().uuidString)"
        var root: URL { URL.temporaryDirectory.appendingPathComponent(name, isDirectory: true) }

        @MainActor
        func open() async throws -> DayBook {
            let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
            let book = DayBook(store: PageStore(root: root), preferences: preferences, isolation: name)
            await book.start()
            XCTAssertTrue(book.loaded)
            XCTAssertNil(book.message)
            return book
        }
    }

    private func sandbox() throws -> Sandbox {
        let box = Sandbox()
        try FileManager.default.createDirectory(at: box.root, withIntermediateDirectories: false)
        addTeardownBlock {
            UserDefaults(suiteName: box.name)?.removePersistentDomain(forName: box.name)
            try FileManager.default.removeItem(at: box.root)
        }
        return box
    }

    private let entry = "今天必须确认合同。今天必须提交设计稿。今天必须核对报价。顺路买咖啡豆。"

    private func acceptedPage(in book: DayBook, text: String? = nil) async throws -> JournalPage {
        book.writing = text ?? entry
        await book.submitText()
        await book.waitForProcessing()
        let proposal = try XCTUnwrap(book.proposal)
        await book.accept(proposal.plan)
        let page = try XCTUnwrap(book.current)
        XCTAssertEqual(page.stage, .ready)
        XCTAssertNil(book.message)
        return page
    }

    func testErrorMessagesDescribeNextStepWithoutExposingPrivatePaths() async throws {
        let book = try await sandbox().open()
        let cases: [(CocoaError.Code, String)] = [
            (.fileReadNoPermission, "无权访问此文件。请检查文件权限后重试。"),
            (.fileWriteNoPermission, "无权访问此文件。请检查文件权限后重试。"),
            (.fileWriteOutOfSpace, "iPhone 储存空间不足。请释放空间后重试。"),
            (.fileReadNoSuchFile, "找不到文件。请确认文件位置后重试。"),
            (.fileReadUnknown, "请稍后重试。")
        ]
        for (code, expected) in cases {
            let error = NSError(domain: NSCocoaErrorDomain, code: code.rawValue,
                                userInfo: [NSLocalizedDescriptionKey: "Internal: /private/record.caf"])
            book.report(error, title: "无法导入音频")
            XCTAssertEqual(book.errorTitle, "无法导入音频")
            XCTAssertEqual(book.message, expected)
        }
    }

    func testUnsubmittedTextRestoresSeparatelyFromHistoryAndClearsAfterSave() async throws {
        let box = try sandbox()
        let book = try await box.open()
        book.writing = "第一句"
        book.writing = entry
        await book.flushDraft()
        let restored = try await box.open()
        XCTAssertEqual(restored.writing, entry)
        XCTAssertTrue(restored.pages.isEmpty)
        await restored.submitText()
        await restored.waitForProcessing()
        let afterSubmit = try await box.open()
        XCTAssertTrue(afterSubmit.writing.isEmpty)
        XCTAssertEqual(afterSubmit.pages.first?.original, entry)
        afterSubmit.writing = "这一段将放弃。"
        await afterSubmit.flushDraft()
        afterSubmit.writing = ""
        await afterSubmit.flushDraft()
        let discarded = try await box.open()
        XCTAssertTrue(discarded.writing.isEmpty)
        XCTAssertEqual(discarded.pages.count, 1)
    }

    func testTypedDraftSurvivesRestartAndOnlyAcceptsNonemptyEdits() async throws {
        let box = try sandbox()
        let book = try await box.open()
        book.panel = .entry
        book.writing = "  \n "
        XCTAssertFalse(book.canSaveEntry)
        await book.submitText()
        XCTAssertTrue(book.pages.isEmpty)
        XCTAssertEqual(book.panel, .entry)

        book.writing = entry
        await book.submitText()
        await book.waitForProcessing()
        let draft = try XCTUnwrap(book.current)
        XCTAssertEqual(book.panel, .editor)
        XCTAssertEqual(book.proposal, draft)
        XCTAssertEqual(draft.kind, .typed)
        XCTAssertEqual(draft.original, entry)
        XCTAssertEqual(draft.stage, .draft)
        XCTAssertTrue(book.writing.isEmpty)

        let reopened = try await box.open()
        XCTAssertEqual(reopened.current, draft)
        reopened.edit()
        XCTAssertEqual(reopened.proposal, draft)
        await reopened.accept(DayPlan())
        XCTAssertEqual(reopened.panel, .editor)
        XCTAssertEqual(reopened.current?.stage, .draft)
        let edited = DayPlan(summary: "先给客户回信", focus: [PlanItem(title: "给客户回信")])
        await reopened.accept(edited)
        XCTAssertNil(reopened.panel)
        XCTAssertNil(reopened.proposal)
        let saved = try await box.open()
        XCTAssertEqual(saved.pages.map(\.id), [draft.id])
        XCTAssertEqual(saved.current?.stage, .ready)
        XCTAssertEqual(saved.current?.plan, edited)
        XCTAssertEqual(saved.current?.original, entry)
    }

    func testFailedOrganizationAndCancellationPreserveTextForRetry() async throws {
        let box = try sandbox()
        let book = try await box.open()
        let filler = "嗯，呃，哦。"
        book.writing = filler
        await book.submitText()
        await book.waitForProcessing()
        let id = try XCTUnwrap(book.current?.id)
        XCTAssertNotNil(book.message)
        XCTAssertNil(book.panel)
        XCTAssertEqual(book.current?.stage, .transcribed)

        book.message = nil
        book.correct(entry)
        book.process()
        XCTAssertEqual(book.panel, .processing)
        book.cancelProcessing()
        await book.waitForChanges()
        XCTAssertNil(book.panel)
        XCTAssertNil(book.message)
        XCTAssertNil(book.proposal)
        let retry = try await box.open()
        XCTAssertEqual(retry.current?.id, id)
        XCTAssertEqual(retry.current?.original, filler)
        XCTAssertEqual(retry.current?.text, entry)
        XCTAssertEqual(retry.current?.stage, .transcribed)
        retry.process()
        await retry.waitForProcessing()
        XCTAssertEqual(retry.proposal?.id, id)
        XCTAssertEqual(retry.current?.stage, .draft)
        XCTAssertEqual(retry.pages.count, 1)
    }

    func testStrictTogglesRemainOrderedThroughRenameTrashAndRestore() async throws {
        let box = try sandbox()
        let book = try await box.open()
        let page = try await acceptedPage(in: book)
        let focus = page.plan.focus.map(\.id)
        let errand = try XCTUnwrap(page.plan.later.first?.id)
        let first = try XCTUnwrap(focus.first)
        let last = try XCTUnwrap(focus.last)
        XCTAssertEqual(focus.count, 3)
        for id in focus.dropLast() { book.toggle(id) }
        book.toggle(errand)
        XCTAssertEqual(book.current?.plan.finishedCount, 2)
        book.toggle(last)
        book.toggle(errand)
        XCTAssertEqual(book.current?.plan.finishedCount, 3)
        XCTAssertEqual(book.current?.plan.later.first?.isDone, true)
        book.toggle(first)
        book.toggle(errand)
        book.toggle(errand)
        XCTAssertEqual(book.current?.plan.later.first?.isDone, false)
        book.toggle(first)
        for _ in 0..<5 { book.toggle(errand) }
        book.rename(page.id, "出门前")
        let latest = try XCTUnwrap(book.current)
        XCTAssertEqual(latest.plan.finishedCount, 3)
        XCTAssertEqual(latest.plan.later.first?.isDone, true)
        XCTAssertEqual(latest.title, "出门前")
        await book.move(page.id, toTrash: true)
        XCTAssertNil(book.current)
        XCTAssertTrue(book.pages.isEmpty)

        let history = try await box.open()
        XCTAssertEqual(history.deleted, [latest])
        await history.move(page.id, toTrash: false)
        history.select(page.id)
        let restored = try await box.open()
        XCTAssertTrue(restored.deleted.isEmpty)
        XCTAssertEqual(restored.current, latest)
    }

    func testReorganizingCorrectedTextKeepsAcceptedChecksUntilConfirmation() async throws {
        let box = try sandbox()
        let book = try await box.open()
        let page = try await acceptedPage(in: book)
        book.toggle(try XCTUnwrap(page.plan.focus.first?.id))
        let accepted = try XCTUnwrap(book.current?.plan)
        let corrected = "今天必须预约体检。"
        await book.showSource()
        XCTAssertEqual(book.panel, .source(nil))
        book.correct(corrected)
        book.process()
        book.cancelProcessing()
        await book.waitForChanges()
        let retry = try await box.open()
        XCTAssertEqual(retry.current?.original, entry)
        XCTAssertEqual(retry.current?.text, corrected)
        XCTAssertEqual(retry.current?.plan, accepted)
        XCTAssertEqual(retry.current?.stage, .ready)

        retry.process()
        await retry.waitForProcessing()
        let replacement = try XCTUnwrap(retry.proposal?.plan)
        XCTAssertEqual(replacement.focus.map(\.title), ["今天必须预约体检"])
        XCTAssertEqual(retry.current?.plan, accepted)
        let beforeAcceptance = try await box.open()
        XCTAssertEqual(beforeAcceptance.current?.plan, accepted)
        await retry.accept(replacement)
        let saved = try await box.open()
        XCTAssertEqual(saved.current?.id, page.id)
        XCTAssertEqual(saved.current?.plan, replacement)
        XCTAssertEqual(saved.current?.original, entry)
        XCTAssertEqual(saved.current?.correction, corrected)
        saved.correct(nil)
        await saved.waitForChanges()
        let original = try await box.open()
        XCTAssertEqual(original.current?.text, entry)
        XCTAssertEqual(original.current?.plan, replacement)
    }

    func testReorganizingKeepsProgressOnlyOnMatchingTasks() async throws {
        let box = try sandbox()
        let book = try await box.open()
        let first = try await acceptedPage(in: book)
        let id = try XCTUnwrap(first.plan.focus.first?.id)
        book.toggle(id)
        book.correct("今天必须提交设计稿。今天必须确认合同。今天必须复核报价。")
        book.process()
        await book.waitForProcessing()
        let result = try XCTUnwrap(book.proposal?.plan)
        XCTAssertEqual(result.focus.filter(\.isDone).map(\.id), [id])
        XCTAssertFalse(result.focus.contains { $0.title.contains("核对报价") })
        await book.accept(result)
        let reloaded = try await box.open()
        XCTAssertEqual(reloaded.current?.plan, result)
        let same = PlanItem(title: "打电话", isDone: true)
        let saved = DayPlan(focus: [same])
        let next = DayPlan(later: [PlanItem(title: same.title), PlanItem(title: same.title)])
            .carryingProgress(from: saved)
        XCTAssertEqual(next.later.first?.id, same.id)
        XCTAssertEqual(next.later.map(\.isDone), [true, false])
    }

    func testSelectingAnotherPageOrHomeInvalidatesQueuedWork() async throws {
        let box = try sandbox()
        let book = try await box.open()
        let first = try await acceptedPage(in: book)
        let second = try await acceptedPage(in: book, text: "给小林打电话。")
        book.select(first.id)
        book.process()
        book.select(second.id)
        await book.waitForProcessing()
        XCTAssertEqual(book.current, second)
        XCTAssertNil(book.panel)
        XCTAssertNil(book.proposal)

        book.process()
        book.select(nil)
        await book.waitForProcessing()
        XCTAssertNil(book.current)
        let next = try await acceptedPage(in: book, text: "下午开会。")
        XCTAssertEqual(next.original, "下午开会。")
        let restored = try await box.open()
        XCTAssertEqual(restored.current, next)
        XCTAssertEqual(restored.pages.first { $0.id == first.id }, first)
        XCTAssertEqual(restored.pages.first { $0.id == second.id }, second)
    }

    func testPreferencesAndExplicitEmptyHomeSurviveRestart() async throws {
        let box = try sandbox()
        let book = try await box.open()
        XCTAssertTrue(book.strict)
        let page = try await acceptedPage(in: book)
        book.language = .english
        book.mode = .automatic
        book.strict = false
        let resumed = try await box.open()
        XCTAssertEqual(resumed.language, .english)
        XCTAssertEqual(resumed.mode, .automatic)
        XCTAssertFalse(resumed.strict)
        resumed.toggle(try XCTUnwrap(page.plan.later.first?.id))
        resumed.select(nil)
        await resumed.waitForChanges()
        let home = try await box.open()
        XCTAssertNil(home.current)
        XCTAssertEqual(home.pages.map(\.id), [page.id])
        home.select(page.id)
        XCTAssertEqual(home.current?.plan.finishedCount, 0)
        XCTAssertEqual(home.current?.plan.later.first?.isDone, true)
        XCTAssertEqual(home.current?.plan.focusCompleted, false)
    }

    func testDismissingBeforeMicrophoneAccessLeavesHistoryUnchanged() async throws {
        let box = try sandbox()
        let book = try await box.open()
        let previous = try await acceptedPage(in: book)
        await book.prepareRecording()
        let pending = try XCTUnwrap(book.recording)
        guard case .record = book.panel else { return XCTFail("未显示录音页") }
        await book.prepareRecording()
        XCTAssertEqual(book.recording?.id, pending.id)
        await book.discardRecording()
        await book.discardRecording()
        XCTAssertNil(book.recording)
        XCTAssertNil(book.panel)
        XCTAssertNil(book.message)
        let restored = try await box.open()
        XCTAssertEqual(restored.current, previous)
        XCTAssertEqual(restored.pages, [previous])
        XCTAssertTrue(restored.deleted.isEmpty)
    }

    func testClosingNewProposalLeavesFirstDraftAndCorrectionIntactAfterRestart() async throws {
        let box = try sandbox()
        let book = try await box.open()
        book.writing = entry
        await book.submitText()
        await book.waitForProcessing()
        let first = try XCTUnwrap(book.current)
        XCTAssertEqual(first.stage, .draft)
        book.closePanel()
        await book.showSource()
        book.correct("今天必须预约体检。")
        book.process()
        await book.waitForProcessing()
        let proposal = try XCTUnwrap(book.proposal)
        XCTAssertNotEqual(proposal.plan, first.plan)
        XCTAssertEqual(book.current?.plan, first.plan)
        book.closePanel()
        XCTAssertNil(book.proposal)
        await book.accept(proposal.plan)
        let saved = try await box.open()
        XCTAssertEqual(saved.current?.plan, first.plan)
        XCTAssertEqual(saved.current?.original, entry)
        XCTAssertEqual(saved.current?.correction, "今天必须预约体检。")
        XCTAssertEqual(saved.current?.stage, .draft)
        saved.process()
        await saved.waitForProcessing()
        let next = try XCTUnwrap(saved.proposal)
        await saved.accept(next.plan)
        let reopened = try await box.open()
        XCTAssertEqual(reopened.current?.plan, next.plan)
        XCTAssertEqual(reopened.current?.stage, .ready)
    }

    func testTranscriptRetainsCustomTitleAndPreviouslySavedPlan() {
        let date = Date()
        var pending = JournalPage(createdAt: date, title: JournalPage.recordingTitle(at: date), kind: .recording)
        var custom = pending
        custom.title = "项目晨会"
        custom.setTranscript(entry)
        XCTAssertEqual(custom.title, "项目晨会")
        XCTAssertEqual(custom.stage, .transcribed)
        pending.setTranscript(entry)
        XCTAssertEqual(pending.title, JournalPage.suggestedTitle(from: entry))
        pending.setTranscript("此内容不应覆盖原文")
        XCTAssertEqual(pending.original, entry)
        for stage in [PageStage.draft, PageStage.ready] {
            let plan = DayPlan(focus: [PlanItem(title: "提交设计稿", isDone: true)])
            var manual = JournalPage(title: "已有清单", kind: .recording, plan: plan, stage: stage)
            manual.setTranscript(entry)
            XCTAssertEqual(manual.title, "已有清单")
            XCTAssertEqual(manual.plan, plan)
            XCTAssertEqual(manual.stage, stage)
            XCTAssertEqual(manual.original, entry)
        }
    }

    func testUnreadableTrashDoesNotHideOrClearTextDraft() async throws {
        let box = try sandbox()
        let store = PageStore(root: box.root)
        try await store.saveUnfinishedText(entry)
        try Data("invalid directory".utf8).write(to: box.root.appendingPathComponent("trash"))
        let prefs = try XCTUnwrap(UserDefaults(suiteName: box.name))
        let book = DayBook(store: store, preferences: prefs, isolation: box.name)
        await book.start()
        XCTAssertEqual(book.errorTitle, "无法加载“最近删除”")
        XCTAssertNotNil(book.message)
        XCTAssertTrue(book.loaded)
        XCTAssertEqual(book.writing, entry)
        book.message = nil
        await book.openEntry()
        XCTAssertEqual(book.panel, .entry)
        await book.flushDraft()
        let preserved = try await store.unfinishedText()
        XCTAssertEqual(preserved, entry)
    }

    func testFailedDraftReadBlocksOverwriteAndSupportsRetry() async throws {
        let box = try sandbox()
        let store = PageStore(root: box.root)
        try await store.saveUnfinishedText(entry)
        let draft = box.root.appendingPathComponent("pages/.entry.txt")
        let invalid = Data([0xff, 0xfe, 0xfd])
        try invalid.write(to: draft)
        let prefs = try XCTUnwrap(UserDefaults(suiteName: box.name))
        let book = DayBook(store: store, preferences: prefs, isolation: box.name)
        await book.start()
        XCTAssertEqual(book.errorTitle, "无法读取草稿")
        await book.openEntry()
        XCTAssertNil(book.panel)
        book.writing = "不能覆盖不可读的草稿"
        await book.flushDraft()
        await book.submitText()
        XCTAssertEqual(try Data(contentsOf: draft), invalid)
        XCTAssertTrue(book.pages.isEmpty)
        book.message = nil
        try Data(entry.utf8).write(to: draft)
        await book.openEntry()
        XCTAssertEqual(book.panel, .entry)
        XCTAssertEqual(book.writing, entry)
        XCTAssertNil(book.message)
    }

    func testPermanentDeleteRequiresTrashAndLeavesOtherRecordsOnDisk() async throws {
        let box = try sandbox()
        let book = try await box.open()
        let first = try await acceptedPage(in: book)
        let second = try await acceptedPage(in: book, text: "先给同事发报价。")
        await book.deletePermanently(second.id)
        XCTAssertEqual(book.pages.count, 2)
        await book.move(first.id, toTrash: true)
        let trash = try await box.open()
        XCTAssertEqual(trash.deleted.map(\.id), [first.id])
        await trash.deletePermanently(first.id)
        XCTAssertNil(trash.message)
        XCTAssertTrue(trash.deleted.isEmpty)
        let reopened = try await box.open()
        XCTAssertTrue(reopened.deleted.isEmpty)
        XCTAssertEqual(reopened.pages, [second])
        XCTAssertEqual(reopened.current, second)
    }
}
