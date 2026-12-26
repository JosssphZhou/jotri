import PDFKit
import XCTest
@testable import DayPage

final class PrintTests: XCTestCase {
    private func open(_ data: Data) throws -> PDFDocument {
        let document = try XCTUnwrap(PDFDocument(data: data))
        for index in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: index))
            let size = page.bounds(for: .mediaBox).size
            XCTAssertEqual(size.width, 595.28, accuracy: 0.1)
            XCTAssertEqual(size.height, 841.89, accuracy: 0.1)
        }
        return document
    }

    private func compact(_ document: PDFDocument) -> String {
        (document.string ?? "").filter { !$0.isWhitespace }
    }

    func testPrintableSheetUsesRealTextAndOmitsPrivateSource() throws {
        let plan = DayPlan(
            focus: [
                PlanItem(title: "十点前把报价发给小林", isDone: true),
                PlanItem(title: "Confirm the venue"),
                PlanItem(title: "下午交第一版设计稿")
            ],
            later: [PlanItem(title: "买咖啡豆")],
            notes: ["路过花店时看到了向日葵。"]
        )
        let input = JournalPage(original: "未整理的录音内容", correction: "仅供校对", plan: plan)
        let document = try open(PrintDocument.pdf(for: input))
        XCTAssertEqual(document.pageCount, 1)
        XCTAssertFalse(document.findString("Confirm", withOptions: []).isEmpty)
        XCTAssertFalse(document.findString("报价", withOptions: []).isEmpty)
        let text = compact(document)
        for phrase in ["优先事项", "十点前把报价发给小林", "Confirmthevenue", "下午交第一版设计稿",
                       "其他事项", "买咖啡豆", "备注", "向日葵"] {
            XCTAssertTrue(text.contains(phrase), phrase)
        }
        XCTAssertFalse(text.contains("未整理的录音内容"))
        XCTAssertFalse(text.contains("仅供校对"))
        XCTAssertFalse(text.contains("省略"))
        XCTAssertFalse(text.contains("上午"))
        XCTAssertTrue(input.plan.focus[0].isDone)
    }

    func testSequenceUsesOnlyKnownTimeLabels() throws {
        let plan = DayPlan(focus: [PlanItem(title: "上午写信"), PlanItem(title: "晚上去跑步")])
        let document = try open(PrintDocument.pdf(for: JournalPage(plan: plan)))
        let text = compact(document)
        XCTAssertEqual(text.components(separatedBy: "上午").count, 3)
        XCTAssertEqual(text.components(separatedBy: "晚上").count, 3)
        XCTAssertFalse(text.contains("中午"))
    }

    func testSequenceKeepsDeadlinesAndNumbersOnlyUntimedItems() throws {
        let plan = DayPlan(focus: [
            PlanItem(title: "十点前交预算"), PlanItem(title: "确认地址"), PlanItem(title: "14:30开会")
        ])
        let document = try open(PrintDocument.pdf(for: JournalPage(plan: plan)))
        let text = compact(document)
        XCTAssertEqual(text.components(separatedBy: "十点前").count, 3)
        XCTAssertEqual(text.components(separatedBy: "14:30").count, 3)
        XCTAssertTrue(text.contains("第2项"))
        XCTAssertFalse(text.contains("上午"))
        XCTAssertFalse(text.contains("下午"))
    }

    func testUnbrokenWordsAndChineseRemainInPrintableBounds() throws {
        let plan = DayPlan(
            focus: (1...3).map { PlanItem(title: "\($0)" + String(repeating: "W", count: 200)) },
            later: [PlanItem(title: String(repeating: "先确定有空的日期，再安排行程。", count: 28))],
            notes: [String(repeating: "An idea for a walk. ", count: 60)]
        )
        let document = try open(PrintDocument.pdf(for: JournalPage(plan: plan)))
        XCTAssertEqual(document.pageCount, 1)
        let page = try XCTUnwrap(document.page(at: 0))
        let bounds = page.bounds(for: .mediaBox).insetBy(dx: 24, dy: 16)
        XCTAssertGreaterThan(page.numberOfCharacters, 120)
        for index in 0..<page.numberOfCharacters {
            let glyph = page.characterBounds(at: index)
            if !glyph.isEmpty { XCTAssertTrue(bounds.contains(glyph), "字符 \(index) 越界 \(glyph)") }
        }
    }

    func testDenseListShrinksWithoutOmission() throws {
        let plan = DayPlan(focus: (1...3).map { PlanItem(title: "优先事项\($0)") },
                           later: (1...8).map { PlanItem(title: "待办\($0)") },
                           notes: ["周末出发"])
        let sheet = try PrintDocument.sheet(for: JournalPage(plan: plan))
        XCTAssertFalse(sheet.abbreviated)
        let document = try open(sheet.data)
        XCTAssertEqual(document.pageCount, 1)
        XCTAssertTrue(compact(document).contains("待办8"))
        XCTAssertTrue(compact(document).contains("周末出发"))
    }

    func testOverflowHasAPrintedNoticeAndLosslessSeparateArchive() throws {
        let focus = String(repeating: "SwiftUI ", count: 180) + "重点末尾"
        let plan = DayPlan(
            summary: "这是摘要",
            focus: [PlanItem(title: focus)],
            later: (1...95).map { PlanItem(title: "下一步第\($0)条事项") },
            notes: ["第一个灵感", String(repeating: "随手记录。", count: 120) + "笔记末尾"]
        )
        let original = String(repeating: "这段话要被完整保留。\n", count: 150) + "原文结束"
        let page = JournalPage(title: "行走时的记录", original: original, correction: "新版内容", plan: plan)
        let sheet = try PrintDocument.sheet(for: page)
        XCTAssertTrue(sheet.abbreviated)
        let preview = try open(sheet.data)
        XCTAssertEqual(preview.pageCount, 1)
        XCTAssertTrue(compact(preview).contains("部分内容已省略"))
        XCTAssertTrue(compact(preview).contains("导出完整清单"))
        XCTAssertTrue(compact(preview).contains("第一个灵感"))

        let archive = try open(PrintDocument.fullPDF(for: page))
        XCTAssertGreaterThan(archive.pageCount, 1)
        let text = compact(archive)
        for phrase in ["行走时的记录", "这是摘要", "重点末尾", "笔记末尾", "新版内容", "原文结束"] {
            XCTAssertTrue(text.contains(phrase), phrase)
        }
        for index in 1...95 {
            XCTAssertTrue(text.contains("下一步第\(index)条事项"), "任务\(index)")
        }
    }

    func testFullDocumentUsesStandardSectionTitles() throws {
        let plan = DayPlan(summary: "准备设计评审", focus: [PlanItem(title: "提交设计稿")],
                           later: [PlanItem(title: "预订会议室")], notes: ["下周一评审"])
        let page = JournalPage(original: "初稿内容", correction: "修订内容", plan: plan)
        let document = try open(PrintDocument.fullPDF(for: page))
        let text = compact(document)
        XCTAssertTrue(text.hasPrefix("清单"))
        for label in ["优先事项", "其他事项", "备注", "摘要", "校对稿", "原文"] {
            XCTAssertTrue(text.contains(label), label)
        }
    }

    func testOtherItemsWithoutPrioritiesUseTodayTitle() throws {
        let plan = DayPlan(later: [PlanItem(title: "预订会议室")])
        let text = compact(try open(PrintDocument.pdf(for: JournalPage(plan: plan))))
        XCTAssertTrue(text.hasPrefix("清单"))
        XCTAssertTrue(text.contains("其他事项"))
        XCTAssertTrue(text.contains("预订会议室"))
        XCTAssertFalse(text.contains("优先事项"))
    }

    func testNotesAndSummaryWithoutTasksDoNotInventPriorities() throws {
        for plan in [DayPlan(summary: "听到一只小鸟"), DayPlan(notes: ["听到一只小鸟"])] {
            let document = try open(PrintDocument.pdf(for: JournalPage(plan: plan)))
            XCTAssertEqual(document.pageCount, 1)
            let text = compact(document)
            XCTAssertTrue(text.contains("听到一只小鸟"))
            XCTAssertTrue(text.contains("清单"))
            XCTAssertTrue(text.contains("备注"))
            XCTAssertFalse(text.contains("优先事项"))
            XCTAssertFalse(text.contains("第1项"))
        }
    }
}
