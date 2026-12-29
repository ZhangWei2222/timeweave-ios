import Foundation
import XCTest
@testable import TimeWeaveCore

final class PageObservationTests: XCTestCase, @unchecked Sendable {
    private func line(_ text: String, y: Double = 0.25) -> PageLine {
        PageLine(text: text, x: 0.06, y: y, width: 0.38, height: 0.03)
    }

    func testRetriesOnlyAnInconclusivePageAndNeverMergesPasses() {
        for initial in ["", "加载中", "网络异常", "路线�", "请稍候"] {
            var passes = [Bool]()
            let read = PageReader.observe { second in
                passes.append(second)
                return [line(second ? "地铁预计到达 08:30" : initial)]
            }
            XCTAssertEqual(passes, [false, true])
            XCTAssertEqual(read.value.state, .ready)
            XCTAssertEqual(read.value.summary, "地铁预计到达 08:30")
            XCTAssertEqual(read.value.lines.count, 1)
        }
        let lost = PageReader.observe { [line($0 ? "" : "14:30")] }
        XCTAssertEqual(lost.value.summary, "14:30")
        let sensitive = PageReader.observe { [line($0 ? "请输入验证码" : "会议")] }
        XCTAssertEqual(sensitive.value.state, .blocked)
        XCTAssertNil(sensitive.value.reviewedOutput())
        XCTAssertEqual(PageReader.observe { _ in [line("暂无结果")] }.attempts, 1)
        XCTAssertEqual(PageReader.observe { _ in [line("发车时间 15:50")] }.attempts, 1)
        XCTAssertThrowsError(try PageReader.input(Data([1, 2, 3])))
    }

    func testPrivatePagesCannotRetryOrSupplyReviewText() {
        for marker in ["安全验证", "请先登录", "提交订单", "账户余额", "立即付款", "转账", "收款码", "ＡＰＩ Ｋｅｙ",
                       "验证码", "支付\u{200b}密码", "密码", "请填写 verification code", "AccessToken",
                       "联系电话 138 1234 5678", "６２２２２２２２２２２２２２２２", "私钥"] {
            let read = PageReader.observe { _ in [line(marker)] }
            XCTAssertEqual(read.attempts, 1, marker)
            XCTAssertEqual(read.value.state, .blocked, marker)
            XCTAssertEqual(read.value.summary, "")
            XCTAssertTrue(read.value.lines.isEmpty)
            XCTAssertFalse(read.value.canRequestVision)
            XCTAssertNil(read.value.reviewedOutput())
        }
        XCTAssertTrue(PageObservation.local([line("20261225")]).canRequestVision)
    }

    func testReadOnlyShortcutsCanRecaptureOnceAndKeepPartialReadsOnError() throws {
        for text in ["加载中", "请稍候", "模糊"] {
            let page = PageObservation.local([line(text)])
            XCTAssertEqual(page.captureDecision(attempt: 1), .retry)
            XCTAssertEqual(page.captureDecision(attempt: 2), .keep)
        }
        XCTAssertEqual(PageObservation.local([line("预计步行 15 分钟")]).captureDecision(attempt: 1), .keep)
        for text in ["暂无结果", "请先登录", "输入验证码", "提交订单"] {
            XCTAssertEqual(PageObservation.local([line(text)]).captureDecision(attempt: 1), .stop)
        }
        let read = try PageReader.observe { again in
            if again { throw PageReader.Issue.unreadable }
            return [line("14:30")]
        }
        XCTAssertEqual(read.value.summary, "14:30")
        XCTAssertEqual(read.value.state, .unknown)
        XCTAssertThrowsError(try PageReader.observe { again in
            if again { throw CancellationError() }
            return []
        })
    }

    func testUserConfirmationAndReadyPageAreBothRequired() throws {
        func receipt(_ page: PageObservation) throws -> [String: Any] {
            let text = try XCTUnwrap(page.reviewedOutput())
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }
        var page = PageObservation.local([line("产品发布会定在周二 12:30"), line("备注无需提交")])
        page.summary = "周二 12:30"
        XCTAssertEqual(try receipt(page)["outcome"] as? String, "partial")
        page.goalConfirmed = true
        let output = try receipt(page)
        XCTAssertEqual(Set(output.keys), ["summary", "state", "goal_confirmed", "outcome"])
        XCTAssertEqual(output["goal_confirmed"] as? Bool, true)
        XCTAssertEqual(output["outcome"] as? String, "completed")
        XCTAssertEqual(output["summary"] as? String, page.summary)
        var unclear = PageObservation.local([line("？")])
        unclear.goalConfirmed = true
        XCTAssertEqual(try receipt(unclear)["outcome"] as? String, "partial")
        for text in ["", "验证码", String(repeating: "字", count: 2001), "\u{0000}"] {
            page.summary = text
            XCTAssertNil(page.reviewedOutput())
        }
    }

    func testStepEvidenceDoesNotOverstateHandoffsOrLegacyResults() throws {
        func read(_ name: String, _ outcome: String?, _ status: String = "succeeded") throws -> TaskOutcome {
            var object = ["id": "call", "name": name, "status": status]
            object["outcome"] = outcome
            let step = try JSONDecoder().decode(DeviceStep.self, from: JSONEncoder().encode(object))
            return step.completion
        }
        XCTAssertEqual(try read("navigate", "completed"), .handedOff)
        XCTAssertEqual(try read("reply", "completed"), .needsConfirmation)
        XCTAssertEqual(try read("calendar", "completed", "failed"), .failed)
        XCTAssertEqual(try read("calendar", nil), .completed)
        XCTAssertEqual(try read("calendar", "completed", "declined"), .declined)
        XCTAssertEqual(try read("search_products", nil), .partial)
        XCTAssertEqual(try read("inspect_page", "blocked", "failed"), .blocked)
        XCTAssertEqual(try read("inspect_page", "partial"), .partial)
        XCTAssertEqual(try read("inspect_page", "unexpected"), .needsConfirmation)
        XCTAssertFalse(DeviceTools.available(web: true).contains("inspect_page"))
        XCTAssertTrue(DeviceTools.available(web: false, pageObservation: true).contains("inspect_page"))
    }

    func testNoPolicyCanAutomaticallyRepeatWritesOrUploads() {
        for reason: TaskPolicy.Evidence in [.confirmed, .insufficient, .blocked, .refused, .conflicting, .transient] {
            for op: TaskPolicy.Operation in [.sendImage, .sideEffect] {
                XCTAssertFalse(TaskPolicy.retry(op, evidence: reason, attempts: 1))
            }
            XCTAssertFalse(TaskPolicy.retry(.read, evidence: reason, attempts: 2))
            XCTAssertFalse(TaskPolicy.retry(.recapture, evidence: reason, attempts: 2))
            XCTAssertEqual(TaskPolicy.retry(.deliverReceipt, evidence: reason, attempts: 1), reason == .transient)
        }
    }

    @MainActor
    func testTransientDeliveryReplaysExactReceiptAtMostOnce() async throws {
        let result = DeviceResult(callID: "saved-event", status: .succeeded, output: "已保存日程")
        var sent: [DeviceResult] = []
        try await TaskPolicy.deliver(result, delay: .zero) { value in
            sent.append(value)
            if sent.count == 1 { throw AgentClientError.transport(.networkConnectionLost) }
        }
        XCTAssertEqual(sent, [result, result])
        for error: AgentClientError in [.transport(.timedOut), .transport(.cancelled), .invalidResponse,
                                        .configuration("账号切换"), .server(code: "denied", message: "拒绝", retryable: false, runID: nil)] {
            sent.removeAll()
            do {
                try await TaskPolicy.deliver(result, delay: .zero) { sent.append($0); throw error }
                XCTFail("must propagate error")
            } catch let caught as AgentClientError { XCTAssertEqual(caught, error) }
            XCTAssertEqual(sent.count, error == .transport(.timedOut) ? 2 : 1)
        }
        sent.removeAll()
        let work = Task {
            try await TaskPolicy.deliver(result) { value in
                sent.append(value)
                withUnsafeCurrentTask { $0?.cancel() }
                throw AgentClientError.transport(.timedOut)
            }
        }
        _ = await work.result
        XCTAssertEqual(sent.count, 1)
    }

    func testOptionalReviewBoundToInitiatingTaskAndSameProduct() throws {
        let now = Date()
        let name = "咖啡豆 250g 2袋"
        var handoff = ShoppingHandoff(scope: "active", product: name, startedAt: now, reviewMissing: true)
        XCTAssertFalse(handoff.permitsReview(product: name, echo: nil))
        let echo = try XCTUnwrap(handoff.claim(product: name))
        XCTAssertTrue(handoff.permitsReview(product: name, echo: echo))
        XCTAssertFalse(handoff.permitsReview(product: "别的商品", echo: echo))
        XCTAssertFalse(handoff.permitsReview(product: name, echo: "错误标记"))
        XCTAssertFalse(handoff.permitsReview(product: name, echo: echo, now: now.addingTimeInterval(181)))
        let scan = PageScan(observation: .local([]), jpeg: nil, attempts: 2)
        var request = ShoppingRequest(product: name, scanned: true, reviewScans: ["京东": scan])
        handoff.receive(request, echo: echo)
        XCTAssertFalse(handoff.permitsReview(product: name, echo: echo))
        let header = [line(name, y: 0.07), line("综合 筛选", y: 0.15)]
        var page = PageObservation.local(header + [line("咖啡豆 250克 × 2袋", y: 0.3), line("¥68", y: 0.38)])
        page.summary = "模型猜测 ¥1，只能从位置和原文中取价"
        XCTAssertEqual(request.candidate(for: "京东", scanID: scan.id, from: page)?.price, "68")
        XCTAssertNil(request.candidate(for: "京东", scanID: UUID(), from: page))
        XCTAssertNil(request.candidate(for: "淘宝", scanID: scan.id, from: page))
        let mismatched = PageObservation.local(header + [line("咖啡豆 100克 × 2袋", y: 0.3), line("¥20", y: 0.38)])
        XCTAssertNil(request.candidate(for: "京东", scanID: scan.id, from: mismatched))
        request.offers[1].price = "80"
        XCTAssertNil(request.candidate(for: "京东", scanID: scan.id, from: page))
    }
}
