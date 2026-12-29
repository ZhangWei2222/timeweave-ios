import Foundation
import XCTest
@testable import TimeWeaveCore

final class ShoppingComparisonTests: XCTestCase {
    private let product = "便携咖啡杯 350ml"
    private func offer(_ source: String, _ price: String, _ spec: String = "咖啡杯 350ml",
                       _ status: ShoppingComparison.Offer.Status = .match, terms: String = "") -> ShoppingComparison.Offer {
        .init(source: source, title: "便携咖啡杯", spec: spec, price: price, terms: terms,
              evidence: "便携咖啡杯 350ml ¥" + price, status: status)
    }

    func testOneConsentPayloadBindsAllThreeCleanPreviewsAndChosenModel() throws {
        let previews = ["京东": Data([255,216,2]), "拼多多": Data([255,216,3]), "淘宝": Data([255,216,1])]
        for model in AssistantModel.allCases {
            let input = try XCTUnwrap(ShoppingUpload(product: product, model: model, screenshots: previews))
            XCTAssertEqual(input.model, model.rawValue)
            XCTAssertEqual(input.images, ShoppingRequest.platforms.compactMap { previews[$0] })
        }
        var partial = previews
        partial["淘宝"] = nil
        XCTAssertNil(ShoppingUpload(product: product, model: .plus, screenshots: partial))
        partial["淘宝"] = Data(repeating: 1, count: 4096)
        XCTAssertNil(ShoppingUpload(product: product, model: .plus, screenshots: partial))
        XCTAssertNil(ShoppingUpload(product: "支付密码", model: .plus, screenshots: previews))
    }

    func testMismatchAndCouponAreVisibleButNeverRankedOrForwarded() throws {
        let other = offer("拼多多", "1", "咖啡杯 200ml", .mismatch)
        let result = ShoppingComparison(offers: [offer("淘宝","19.90"), offer("京东","22.30"), other])
        let rows = try XCTUnwrap(result.quotes)
        XCTAssertEqual(rows.map(\.price), ["19.90","22.30",nil])
        XCTAssertEqual(try XCTUnwrap(rows[1].amount) - XCTUnwrap(rows[0].amount), Decimal(240)/100)
        let payload = try XCTUnwrap(DeviceToolPayload.json(rows))
        XCTAssertFalse(payload.contains("咖啡杯"))
        XCTAssertFalse(payload.contains("¥"))
        let conditional = offer("淘宝","2","咖啡杯 350ml", .conditional, terms: "新客")
        let partial = ShoppingComparison(offers: [conditional, offer("京东","22.30"),other])
        XCTAssertEqual(partial.quotes?.compactMap(\.price), ["22.30"])
    }

    func testConflictingResultsNeverProduceALowestPrice() {
        let a = offer("淘宝","10")
        let b = offer("京东","9","200ml")
        let c = offer("拼多多","38元")
        XCTAssertTrue(ShoppingComparison(offers: [a,b,c]).quotes?.compactMap(\.price).isEmpty == true)
        XCTAssertNil(ShoppingComparison(offers: [a,a,c]).quotes)
        XCTAssertNil(ShoppingComparison(offers: [a,b]).quotes)
        XCTAssertNil(ShoppingComparison(offers: [b,a,c]).quotes)
        XCTAssertNil(offer("京东","1","").amount)
        XCTAssertNil(offer("淘宝","1",terms: "需会员").amount)
        XCTAssertNil(ShoppingComparison(offers: [a,b,offer("拼多多","10","支付密码")]).quotes)
    }
}
