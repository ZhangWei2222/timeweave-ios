import Foundation
import XCTest
@testable import TimeWeaveCore

final class AssistantImportTests: XCTestCase {
    func testOrderedPhotosAreDistinguishedFromCommands() throws {
        let draft = try AssistantImport.photos(["\r\n  商品 A  ¥999 \n", "商品 B\r\n¥899"])
        XCTAssertEqual(draft, "【图片 1】\n商品 A  ¥999\n\n【图片 2】\n商品 B\n¥899")
        XCTAssertThrowsError(try AssistantImport.photos([]))
        XCTAssertThrowsError(try AssistantImport.photos(["A", "  "]))
        XCTAssertThrowsError(try AssistantImport.photos(Array(repeating: "a", count: AssistantImport.maxPhotos + 1)))
    }

    func testTextDocumentEncodingAndBinaryRejection() throws {
        let text = "下午见\r\n第二行"
        for encoding: String.Encoding in [.utf8, .utf16] {
            XCTAssertEqual(try AssistantImport.documentText(Data(text.data(using: encoding)!)), "下午见\n第二行")
        }
        XCTAssertEqual(try AssistantImport.documentText(Data("\u{feff}中文".utf8)), "中文")
        XCTAssertThrowsError(try AssistantImport.documentText(Data([0x00, 0x42])))
        XCTAssertThrowsError(try AssistantImport.documentText(Data([0xff, 0xff])))
        XCTAssertThrowsError(try AssistantImport.documentText(Data(" \n".utf8)))
    }

    func testDraftLimitsNeverSilentlyDropContent() throws {
        let exact = String(repeating: "汉", count: AssistantImport.maxScalars)
        XCTAssertEqual(try AssistantImport.draft(exact), exact)
        XCTAssertThrowsError(try AssistantImport.draft(exact + "字"))
        XCTAssertThrowsError(try AssistantImport.draft("  "))
        XCTAssertThrowsError(try AssistantImport.photos([exact])) // labels also consume space
        XCTAssertThrowsError(try AssistantImport.draft(String(repeating: "🇨🇳", count: AssistantImport.maxScalars)))
    }
}
