import AVFAudio
import XCTest
@testable import DayPage

@MainActor
final class PageStoreTests: XCTestCase {
    private func sandbox() throws -> URL {
        let base = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: base) }
        return base.appendingPathComponent("Journal", isDirectory: true)
    }

    private func makeAudio(_ url: URL, interrupted: Bool = false) throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true
        ))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_000))
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            samples[frame] = 0.2 * sin(Float(frame) * 0.15)
        }
        for _ in 0..<(interrupted ? 80 : 1) {
            try file.write(from: buffer)
        }
        let snapshot = interrupted ? try Data(contentsOf: url) : nil
        file.close()
        try snapshot?.write(to: url)
    }

    private func expectFailure(_ operation: () async throws -> Void, line: UInt = #line) async {
        do {
            try await operation()
            XCTFail("应当拒绝此操作", line: line)
        } catch {}
    }

    func testCorrectionAndCompletionSurviveRelaunchWithoutReplacingOriginal() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let later = JournalPage(createdAt: Date(timeIntervalSince1970: 40), original: "第二天", stage: .transcribed)
        var page = JournalPage(createdAt: Date(timeIntervalSince1970: 10), original: "十点发报价", stage: .transcribed)
        try await store.save(later)
        try await store.save(page)
        page.correction = "十点前发报价"
        page.plan = DayPlan(focus: [PlanItem(title: "报价", isDone: true)], notes: ["花店"])
        page.stage = .ready
        try await store.save(page)
        var overwritten = page
        overwritten.original = "错误覆盖"
        await expectFailure { try await store.save(overwritten) }
        let pages = try await PageStore(root: root).load()
        XCTAssertEqual(pages, [later, page])
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testCancellingBeforeMicrophoneAccessLeavesNoRecordOnDisk() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        for _ in 0..<3 {
            let draft = try await store.createRecording()
            try await store.remove(draft.page)
            XCTAssertFalse(FileManager.default.fileExists(atPath: draft.url.deletingLastPathComponent().path))
        }
        let reopened = PageStore(root: root)
        let active = try await reopened.load()
        let deleted = try await reopened.trashed()
        XCTAssertTrue(active.isEmpty)
        XCTAssertTrue(deleted.isEmpty)
        for location in ["pages", "trash"] {
            let directory = root.appendingPathComponent(location)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }

    func testDiscardingRecordedAudioBeforeDurationIsSavedPreservesItForRestore() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let draft = try await store.createRecording()
        try makeAudio(draft.url)
        let audio = try Data(contentsOf: draft.url)
        try await store.remove(draft.page)
        let reopened = PageStore(root: root)
        let deleted = try await reopened.trashed()
        let item = try XCTUnwrap(deleted.first)
        XCTAssertEqual(item.id, draft.page.id)
        XCTAssertEqual(item.createdAt, draft.page.createdAt)
        XCTAssertEqual(item.duration, 0.25, accuracy: 0.001)
        try await reopened.restore(item)
        let restored = try await reopened.load()
        XCTAssertEqual(restored, [item])
        XCTAssertEqual(try Data(contentsOf: draft.url), audio)
    }

    func testCancellingCannotEraseEditsOrUnexpectedFiles() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let changed = try await store.createRecording()
        var edited = changed.page
        edited.original = "保留文字"
        try await store.save(edited)
        try await store.remove(changed.page)
        let renamed = try await store.createRecording()
        var titled = renamed.page
        titled.title = "保留标题"
        try await store.save(titled)
        try await store.remove(renamed.page)
        let other = try await store.createRecording()
        let hidden = other.url.deletingLastPathComponent().appendingPathComponent(".unknown")
        let bytes = Data("保留文件".utf8)
        try bytes.write(to: hidden)
        try await store.remove(other.page)
        let reopened = PageStore(root: root)
        let deleted = try await reopened.trashed()
        XCTAssertEqual(Set(deleted.map(\.id)), [edited.id, titled.id, other.page.id])
        XCTAssertTrue(deleted.contains(edited))
        XCTAssertTrue(deleted.contains(titled))
        try await reopened.restore(other.page)
        XCTAssertEqual(try Data(contentsOf: hidden), bytes)
    }

    func testDiscardKeepsAnUnreadableRecordingFileAndItsRecoveryEntry() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let draft = try await store.createRecording()
        try Data().write(to: draft.url)
        try await store.remove(draft.page)
        let reopened = PageStore(root: root)
        let deleted = try await reopened.trashed()
        XCTAssertEqual(deleted, [draft.page])
        try await reopened.restore(draft.page)
        XCTAssertEqual(try Data(contentsOf: draft.url), Data())
    }

    func testInterruptedRecordingRecoversAndMissingAudioKeepsTranscript() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let first = try await store.createRecording()
        let second = try await store.createRecording()
        XCTAssertNotEqual(first.url, second.url)
        XCTAssertEqual(first.url.pathExtension, "caf")
        let empty = try await store.load()
        XCTAssertTrue(empty.isEmpty)
        try makeAudio(first.url, interrupted: true)
        let relaunched = PageStore(root: root)
        let recovered = try await relaunched.load()
        var page = try XCTUnwrap(recovered.first)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(page.id, first.page.id)
        XCTAssertEqual(page.stage, .pending)
        XCTAssertEqual(page.duration, 20, accuracy: 0.25)
        page.original = "记一下金额"
        page.stage = .transcribed
        try await relaunched.save(page)
        try FileManager.default.moveItem(at: first.url, to: root.appendingPathComponent("saved.caf"))
        let afterLoss = try await relaunched.load()
        let audio = await relaunched.audioURL(for: page)
        XCTAssertEqual(afterLoss, [page])
        XCTAssertNil(audio)
    }

    func testImportsOwnIndependentCopiesAndRestoreCannotBeBypassedByLateWrite() async throws {
        let root = try sandbox()
        let source = root.deletingLastPathComponent().appendingPathComponent("散步.WAV")
        try makeAudio(source)
        let store = PageStore(root: root)
        let first = try await store.importAudio(from: source)
        let second = try await store.importAudio(from: source)
        let firstURL = await store.audioURL(for: first)
        let secondURL = await store.audioURL(for: second)
        let imported = try XCTUnwrap(firstURL)
        XCTAssertNotEqual(firstURL, secondURL)
        XCTAssertNotEqual(imported, source)
        XCTAssertEqual(imported.pathExtension, "WAV")
        XCTAssertEqual(first.title, "散步")
        XCTAssertEqual(first.duration, 0.25, accuracy: 0.001)
        XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: imported))
        try await store.remove(first)
        await expectFailure { try await store.save(first) }
        let restarted = PageStore(root: root)
        let active = try await restarted.load()
        let deleted = try await restarted.trashed()
        let absent = await restarted.audioURL(for: first)
        XCTAssertEqual(active, [second])
        XCTAssertEqual(deleted, [first])
        XCTAssertNil(absent)
        XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: XCTUnwrap(secondURL)))
        try await restarted.restore(first)
        let restored = try await restarted.load()
        let trash = try await restarted.trashed()
        XCTAssertEqual(Set(restored.map(\.id)), [first.id, second.id])
        XCTAssertTrue(trash.isEmpty)
        XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: imported))
    }

    func testPermanentDeleteRemovesOnlyTheSelectedRecordingAndItsMetadata() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let active = JournalPage(original: "进行中")
        let keep = JournalPage(original: "仍可恢复")
        try await store.save(active)
        try await store.save(keep)
        try await store.remove(keep)
        let draft = try await store.createRecording()
        try makeAudio(draft.url)
        try await store.remove(draft.page)
        let reopened = PageStore(root: root)
        let deleted = try await reopened.trashed()
        let selected = try XCTUnwrap(deleted.first { $0.id == draft.page.id })
        XCTAssertEqual(selected.duration, 0.25, accuracy: 0.001)
        try await reopened.deletePermanently(selected)
        let directory = root.appendingPathComponent("trash/\(selected.id.uuidString)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        await expectFailure { try await reopened.deletePermanently(selected) }
        await expectFailure { try await reopened.restore(selected) }
        let restarted = PageStore(root: root)
        let remaining = try await restarted.trashed()
        let pages = try await restarted.load()
        XCTAssertEqual(remaining, [keep])
        XCTAssertEqual(pages, [active])
        try await restarted.restore(keep)
    }

    func testPermanentDeleteAcceptsLegacyMetadataAndRecoveredRecordings() async throws {
        let root = try sandbox()
        let writer = PageStore(root: root)
        let legacy = JournalPage(original: "旧版文字")
        try await writer.save(legacy)
        try await writer.save(legacy)
        let metadata = root.appendingPathComponent("pages/\(legacy.id.uuidString)/page.json")
        try JSONEncoder().encode(legacy).write(to: metadata)
        try await writer.remove(legacy)
        let draft = try await writer.createRecording()
        try makeAudio(draft.url, interrupted: true)
        let reopened = PageStore(root: root)
        let active = try await reopened.load()
        let recovered = try XCTUnwrap(active.first)
        XCTAssertEqual(recovered.id, draft.page.id)
        try await reopened.remove(recovered)
        let trash = try await reopened.trashed()
        XCTAssertEqual(Set(trash.map(\.id)), [legacy.id, recovered.id])
        try await reopened.deletePermanently(legacy)
        try await reopened.deletePermanently(recovered)
        let remaining = try await reopened.trashed()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testPermanentDeleteRejectsActiveRestoredAndStaleSelections() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let page = JournalPage(original: "保留内容")
        try await store.save(page)
        await expectFailure { try await store.deletePermanently(page) }
        try await store.remove(page)
        try await store.restore(page)
        await expectFailure { try await store.deletePermanently(page) }
        var changed = page
        changed.title = "新标题"
        try await store.save(changed)
        try await store.remove(changed)
        await expectFailure { try await store.deletePermanently(page) }
        let active = root.appendingPathComponent("pages/\(changed.id.uuidString)")
        let trashed = root.appendingPathComponent("trash/\(changed.id.uuidString)")
        try FileManager.default.copyItem(at: trashed, to: active)
        await expectFailure { try await store.deletePermanently(changed) }
        let pages = try await store.load()
        let deleted = try await store.trashed()
        XCTAssertEqual(pages, [changed])
        XCTAssertEqual(deleted, [changed])
    }

    func testPermanentDeleteRejectsReplacedDirectoryAndMetadataEvenWithIdenticalBytes() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let page = JournalPage(original: "同一条记录")
        try await store.save(page)
        try await store.remove(page)
        let directory = root.appendingPathComponent("trash/\(page.id.uuidString)")
        let original = root.appendingPathComponent("original")
        try FileManager.default.moveItem(at: directory, to: original)
        try FileManager.default.copyItem(at: original, to: directory)
        await expectFailure { try await store.deletePermanently(page) }
        let deleted = try await store.trashed()
        XCTAssertEqual(deleted, [page])
        let metadata = directory.appendingPathComponent("page.json")
        let copy = root.appendingPathComponent("copy.json")
        try FileManager.default.moveItem(at: metadata, to: copy)
        try FileManager.default.copyItem(at: copy, to: metadata)
        await expectFailure { try await store.deletePermanently(page) }
        XCTAssertEqual(try Data(contentsOf: metadata), try Data(contentsOf: copy))
    }

    func testPermanentDeleteRequiresAnIntactPrimaryEvenWhenTheBackupLoads() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let page = JournalPage(original: "备份可恢复")
        try await store.save(page)
        try await store.save(page)
        try await store.remove(page)
        let metadata = root.appendingPathComponent("trash/\(page.id.uuidString)/page.json")
        let corrupt = Data("broken".utf8)
        try corrupt.write(to: metadata)
        let reopened = PageStore(root: root)
        let deleted = try await reopened.trashed()
        XCTAssertEqual(deleted, [page])
        await expectFailure { try await reopened.deletePermanently(page) }
        XCTAssertEqual(try Data(contentsOf: metadata), corrupt)
        try await reopened.restore(page)
        let active = try await reopened.load()
        XCTAssertEqual(active, [page])
    }

    func testPermanentDeleteRejectsLinkedDirectoryAttachmentAndUnknownFile() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let files = FileManager.default
        let page = JournalPage(original: "其他位置")
        try await store.save(page)
        try await store.remove(page)
        let directory = root.appendingPathComponent("trash/\(page.id.uuidString)")
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside")
        try files.moveItem(at: directory, to: outside)
        try files.createSymbolicLink(at: directory, withDestinationURL: outside)
        await expectFailure { try await store.deletePermanently(page) }
        let type = try files.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType
        XCTAssertEqual(type, .typeSymbolicLink)

        let target = outside.appendingPathComponent("page.json")
        let original = try Data(contentsOf: target)
        let recording = try await store.createRecording()
        try files.createSymbolicLink(at: recording.url, withDestinationURL: target)
        try await store.remove(recording.page)
        await expectFailure { try await store.deletePermanently(recording.page) }
        XCTAssertEqual(try Data(contentsOf: target), original)

        let unknown = JournalPage(original: "未识别的附加文件")
        try await store.save(unknown)
        let path = root.appendingPathComponent("pages/\(unknown.id.uuidString)/.other")
        try original.write(to: path)
        try await store.remove(unknown)
        await expectFailure { try await store.deletePermanently(unknown) }
        try await store.restore(unknown)
        XCTAssertEqual(try Data(contentsOf: path), original)
    }

    func testRejectedImportsLeaveNoFilesOrHistoryBehind() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let base = root.deletingLastPathComponent()
        let invalid = base.appendingPathComponent("坏文件.m4a")
        try Data("无有效内容".utf8).write(to: invalid)
        await expectFailure { _ = try await store.importAudio(from: invalid) }
        await expectFailure { _ = try await store.importAudio(from: base) }
        let source = base.appendingPathComponent("取消.wav")
        try makeAudio(source)
        let cancelled = Task { @MainActor in
            try await store.importAudio(from: source)
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("已取消的导入不应提交")
        } catch is CancellationError {}
        let pages = try await store.load()
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("pages").path)
        XCTAssertTrue(pages.isEmpty)
        XCTAssertTrue(files.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testCorruptOrFutureEntriesDoNotBlockOtherPages() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let healthy = JournalPage(original: "保留所有内容")
        let damaged = JournalPage(original: "损坏")
        let newer = JournalPage(original: "新版")
        let backup = JournalPage(original: "上一版")
        for page in [healthy, damaged, newer, backup] {
            try await store.save(page)
        }
        try await store.save(newer)
        var edited = backup
        edited.correction = "下一版"
        try await store.save(edited)
        func record(_ page: JournalPage) -> URL {
            root.appendingPathComponent("pages/\(page.id.uuidString)/page.json")
        }
        try JSONEncoder().encode(healthy).write(to: record(healthy))
        try Data("broken".utf8).write(to: record(damaged))
        try Data("broken".utf8).write(to: record(backup))
        let future = Data(#"{"version":999,"page":{}}"#.utf8)
        try future.write(to: record(newer))
        let reloaded = try await store.load()
        XCTAssertEqual(Set(reloaded.map(\.id)), [healthy.id, backup.id])
        XCTAssertEqual(reloaded.first(where: { $0.id == backup.id }), backup)
        await expectFailure { try await store.save(newer) }
        XCTAssertEqual(try Data(contentsOf: record(newer)), future)
    }

    func testMalformedLegacyAttachmentLeavesTheTextAccessible() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let page = JournalPage(kind: .imported, original: "原始文字", correction: "校对文字", stage: .transcribed)
        try await store.save(page)
        let metadata = root.appendingPathComponent("pages/\(page.id.uuidString)/page.json")
        var legacy = page
        legacy.audioFilename = "../outside.caf"
        try JSONEncoder().encode(legacy).write(to: metadata)
        let reopened = try await PageStore(root: root).load()
        XCTAssertEqual(reopened, [page])
        let audio = await store.audioURL(for: legacy)
        XCTAssertNil(audio)
    }

    func testUntrustedPathsAndSymlinksStayOutsideTheStore() async throws {
        let root = try sandbox()
        let store = PageStore(root: root)
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.caf")
        try makeAudio(outside)
        let untouched = try Data(contentsOf: outside)
        let (valid, file) = try await store.createRecording()
        for forged in ["../outside.caf", "audio./../outside", "%2Foutside.caf", outside.path, "page.json"] {
            var page = valid
            page.audioFilename = forged
            await expectFailure { try await store.save(page) }
            let audio = await store.audioURL(for: page)
            XCTAssertNil(audio)
        }
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        let url = await store.audioURL(for: valid)
        XCTAssertNil(url)
        let backup = file.deletingLastPathComponent().appendingPathComponent("previous.json")
        try FileManager.default.createSymbolicLink(at: backup, withDestinationURL: outside)
        await expectFailure { try await store.save(valid) }
        let malicious = JournalPage(original: "越界")
        let directory = root.appendingPathComponent("pages/\(malicious.id.uuidString)")
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: root.deletingLastPathComponent())
        await expectFailure { try await store.save(malicious) }
        await expectFailure { try await store.remove(malicious) }
        XCTAssertEqual(try Data(contentsOf: outside), untouched)
    }
}
