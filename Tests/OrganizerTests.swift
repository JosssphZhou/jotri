import FoundationModels
import XCTest
@testable import DayPage

final class OrganizerTests: XCTestCase {
    private let planner = PlanOrganizer()
    private let walk = "恩,今天最重要的,有三件事,第一,十点前把报价发给小林,第二,中午确认周五的场地,还有,下午交第一版设计稿,哦,其他的事,顺路买咖啡豆,刚才路过花店时看到了向日葵,真好看。"
    private let expected = ["十点前把报价发给小林", "中午确认周五的场地", "下午交第一版设计稿"]

    func testWhisperTranscriptSeparatesCommitmentsErrandAndObservation() {
        let plan = planner.rules(walk)
        XCTAssertEqual(plan.focus.map(\.title), expected)
        XCTAssertEqual(plan.later.map(\.title), ["买咖啡豆"])
        XCTAssertEqual(plan.notes, ["刚才路过花店时看到了向日葵，真好看"])
        XCTAssertEqual(plan.summary, expected.joined(separator: "，") + "。")
        XCTAssertEqual(plan.engine, .rules)
    }

    func testTraditionalSpeechAndMixedPunctuation() {
        let plan = planner.rules("今天上午10點確認合同,中午去超市買蘋果,晚上給媽媽打電話。")
        XCTAssertEqual(plan.focus.map(\.title), ["今天上午10点确认合同", "中午去超市买苹果", "晚上给妈妈打电话"])
        XCTAssertTrue(plan.notes.isEmpty)
    }

    func testHandwrittenLinesAndUnpunctuatedDictation() {
        let typed = planner.rules("上午开会\n记录支出\n给陈总打电话")
        XCTAssertEqual(typed.focus.map(\.title), ["上午开会", "记录支出", "给陈总打电话"])
        let list = planner.rules("- [x] 还书\n- [ ] 整理文档\n\u{2022} 预约体检\n3. 备份照片")
        XCTAssertEqual(list.focus.map(\.title), ["整理文档", "预约体检", "备份照片"])
        XCTAssertTrue(list.later.isEmpty)
        let spoken = planner.rules("上午十点确认合同下午交第一版设计稿然后给同事打电话")
        XCTAssertEqual(spoken.focus.map(\.title), ["上午十点确认合同", "下午交第一版设计稿", "给同事打电话"])
    }

    func testHighPriorityAtEndCanDisplaceEarlierErrands() {
        let plan = planner.rules("买菜。取快递。打印资料。今天必须给客户回信。下周再约场地。")
        XCTAssertEqual(plan.focus.map(\.title), ["今天必须给客户回信", "买菜", "取快递"])
        XCTAssertEqual(plan.later.map(\.title), ["打印资料", "下周再约场地"])
    }

    func testDeferredWorkDoesNotFillPrioritySlots() {
        let plan = planner.rules("明早给陈总发邮件。下个月支付租金。周末，去郊游。顺路买水果。")
        XCTAssertTrue(plan.focus.isEmpty)
        XCTAssertEqual(plan.later.map(\.title), ["明早给陈总发邮件", "下个月支付租金", "周末去郊游", "买水果"])
    }

    func testOptionalAndFutureCuesAreNotTodayDeadlines() {
        let plan = planner.rules("有空再买苹果。打算三年后去旅行。Next week call Jenny. Send invoices next month.")
        XCTAssertTrue(plan.focus.isEmpty)
        XCTAssertEqual(plan.later.map(\.title), ["有空再买苹果", "打算三年后去旅行", "Next week call Jenny", "Send invoices next month"])
    }

    func testRepeatedCommitmentAndUnfinishedSpeech() {
        let plan = planner.rules("今天必须发邮件。记得发邮件。把问题换成，你上一次使用这个功能是为了做什么？")
        XCTAssertEqual(plan.focus.map(\.title), ["今天必须发邮件"])
        XCTAssertTrue(plan.later.isEmpty)
        XCTAssertEqual(plan.notes, ["把问题换成，你上一次使用这个功能是为了做什么？"])
    }

    func testNegationCompletionAndIdeasStayOutOfTasks() {
        let plan = planner.rules("今天不用打电话。报价已经发出去了。昨天写完了计划。今天看到一只白鹭。想法，周末也许可以去露营。")
        XCTAssertTrue(plan.focus.isEmpty)
        XCTAssertTrue(plan.later.isEmpty)
        XCTAssertTrue(plan.notes.contains { $0.contains("白鹭") })
        XCTAssertTrue(plan.notes.contains { $0.contains("露营") })
    }

    func testRepetitionWithdrawalAndPositiveReminder() {
        let plan = planner.rules("给小陈打电话。提醒我，买牛奶。不要忘了买牛奶。今天不用给小陈打电话了。")
        XCTAssertEqual(plan.focus.map(\.title), ["买牛奶"])
        XCTAssertTrue(plan.later.isEmpty)
        XCTAssertTrue(plan.notes.contains { $0.contains("不用给小陈打电话") })
    }

    func testPreservesTimeAndTechnicalIdentifiers() {
        let plan = planner.rules("下午3:30前，更新 A P I v1.5。中午确认明天的上线时间。")
        XCTAssertEqual(plan.focus.map(\.title), ["下午3:30前更新 API v1.5", "中午确认明天的上线时间"])
    }

    func testIndependentActionsAndSingleObjectList() {
        let plan = planner.rules("写完周报 发送邮件。Buy bread and cheese and call Jenny.")
        XCTAssertEqual(plan.focus.map(\.title), ["写完周报", "发送邮件", "Buy bread and cheese"])
        XCTAssertEqual(plan.later.map(\.title), ["call Jenny"])
    }

    func testUnsegmentedParagraphStaysReadableInNotes() {
        let paragraph = String(repeating: "记得那天我们一起散步的时候看到了彩虹", count: 100)
        let plan = planner.rules(paragraph + "。最后必须寄出样品。")
        XCTAssertEqual(plan.focus.map(\.title), ["寄出样品"])
        XCTAssertEqual(plan.notes, [paragraph])
    }

    func testEnglishListAndNegativeStatements() {
        let plan = planner.rules("""
        First, write a report; second, send it to John; third, review the budget.
        Tomorrow call Dave. I already completed the audit. Don't buy milk. I saw some flowers.
        """)
        XCTAssertEqual(plan.focus.map(\.title), ["write a report", "send it to John", "review the budget"])
        XCTAssertEqual(plan.later.map(\.title), ["Tomorrow call Dave"])
        XCTAssertTrue(plan.notes.contains("I saw some flowers"))
    }

    func testEnglishReminderAndExplicitDates() {
        let plan = planner.rules("Don't forget to call Chris. Call Megan tomorrow. Remember to buy tea if I have time.")
        XCTAssertEqual(plan.focus.map(\.title), ["call Chris"])
        XCTAssertEqual(plan.later.map(\.title), ["Call Megan tomorrow", "buy tea if I have time"])
    }

    func testBlankAndFillerOnly() {
        XCTAssertTrue(planner.rules("\n  嗯，呃，哦。Well, um. ").isEmpty)
    }

    @MainActor
    func testLongTranscriptIncludesFirstLastAndUnselectedStatements() async throws {
        let notes = (1...250).map { "路边看到了第\($0)棵树。" }.joined()
        let input = "第一件事是给阳台上的薄荷浇水。" + notes + "中午记得去邮局寄明信片。晚上七点，去天文馆看星星。"
        let plan = try await planner.organize(input, mode: .rules)
        XCTAssertEqual(Set(plan.focus.map(\.title)), ["给阳台上的薄荷浇水", "中午记得去邮局寄明信片", "晚上七点去天文馆看星星"])
        XCTAssertEqual(plan.notes.count, 250)
        XCTAssertTrue(plan.notes.contains("路边看到了第125棵树"))
        XCTAssertLessThanOrEqual(plan.summary.count, 100)
    }

    @MainActor
    func testAutomaticModePreservesSourceAndUsesRulesIfUnavailable() async throws {
        let plan = try await planner.organize(walk, mode: .automatic)
        let titles = (plan.focus + plan.later).map(\.title)
        XCTAssertLessThanOrEqual(plan.focus.count, 3)
        XCTAssertTrue(titles.allSatisfy { walk.contains($0) })
        XCTAssertTrue(plan.notes.contains { $0.contains("向日葵") })
        if #available(iOS 26, macOS 26, *), SystemLanguageModel.default.isAvailable {
            XCTAssertTrue(Set(expected).isSubset(of: titles))
        } else {
            XCTAssertEqual(plan.engine, .rules)
            XCTAssertEqual(plan.focus.map(\.title), expected)
        }
    }

    @MainActor
    func testCancellationNeverReturnsAReplacementPlan() async throws {
        for mode in OrganizeMode.allCases {
            let task = Task { @MainActor [walk, planner] in
                try await planner.organize(walk, mode: mode)
            }
            task.cancel()
            do {
                _ = try await task.value
                XCTFail("取消后收到了新清单")
            } catch is CancellationError {}
        }
        let retry = try await planner.organize(walk, mode: .rules)
        XCTAssertEqual(retry.focus.map(\.title), expected)
    }
}
