import XCTest
@testable import TimeWeaveCore

final class ShoppingRequestTests: XCTestCase {
    func testOnlyExplicitSingleLinePriceCommandsTriggerShortcut() {
        XCTAssertEqual(ShoppingRequest.product(in: "比价农夫山泉 天然水 550ml 24瓶"), "农夫山泉 天然水 550ml 24瓶")
        XCTAssertEqual(ShoppingRequest.product(in: "请帮我比价一下：iPhone 17 256GB。"), "iPhone 17 256GB")
        for query in ["比价", "帮我比价", "如何比价商品", "【图片 1】\n比价商品", "比价\n商品", "比价 https://example.org", "比价 " + String(repeating: "物", count: 81)] {
            XCTAssertNil(ShoppingRequest.product(in: query))
        }
    }

    func testKeywordCannotAddParametersOrChangeShortcut() throws {
        let name = "C++充电器 &name=别的指令#%20"
        let url = try XCTUnwrap(ShoppingRequest.shortcutURL(name))
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "shortcuts")
        XCTAssertEqual(parts.host, "run-shortcut")
        XCTAssertEqual(parts.queryItems, [.init(name: "name", value: "时序比价"),
                                          .init(name: "input", value: "text"),
                                          .init(name: "text", value: name)])
        XCTAssertFalse(url.absoluteString.contains("+"))
        XCTAssertNil(ShoppingRequest.shortcutURL("   "))
        XCTAssertNil(ShoppingRequest.shortcutURL("a\u{00}b"))
        XCTAssertNil(ShoppingRequest.shortcutURL("产品\n第二项"))
    }
}
