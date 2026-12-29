import XCTest
@testable import TimeWeaveCore

final class ShoppingComparisonTests: XCTestCase {
    private let water = "农夫山泉 天然水 550ml 24瓶"
    private let band = "小米手环10 标准版"

    func testOnlyMissingEvidenceGetsOneMoreReadAndOnePossibleRecapture() {
        let name = "清洁剂 500ml 2瓶"
        let header = [line(name, 0.11, 0.07), line("综合  筛选", 0.05, 0.17)]
        let body = [line("清洁剂 500毫升×2瓶", 0.04, 0.3), line("¥19.9", 0.04, 0.38)]
        var reads = 0
        let recovered = ShoppingVision.read(query: name, source: "淘宝") { smallText in
            reads += 1
            return smallText ? header + body : header
        }
        XCTAssertEqual(recovered.price, "19.9")
        XCTAssertFalse(recovered.shouldRetryCapture)
        XCTAssertEqual(reads, 2)
        reads = 0
        let missing = ShoppingVision.read(query: name, source: "淘宝") { _ in
            reads += 1
            return []
        }
        XCTAssertTrue(missing.shouldRetryCapture)
        XCTAssertEqual(reads, 2)
        for page in [header + body, [line("请先登录", 0.1, 0.3)], [line("安全验证", 0.1, 0.25)],
                     [line("立即支付", 0.1, 0.25)], [line("暂无搜索结果", 0.2, 0.3)],
                     header + [line("清洁剂 300ml 2瓶", 0.03, 0.3), line("¥9.9", 0.04, 0.38)],
                     header + [line("清洁剂 500ml 2瓶 新人专享", 0.03, 0.3), line("¥9.9", 0.04, 0.38)]] {
            reads = 0
            let evidence = ShoppingVision.read(query: name, source: "淘宝") { _ in
                reads += 1
                return page
            }
            XCTAssertEqual(reads, 1, page.description)
            XCTAssertFalse(evidence.shouldRetryCapture, page.description)
        }
    }

    func testPackAndModelRulesAreNotSpecificToOneCategory() {
        for (name, title) in [
            ("汽水 330ml 12罐", "汽水 330×12罐"),
            ("洗发露 450ml 2瓶", "洗发露 450*2瓶"),
            ("纸巾 3层 24包", "纸巾 3层 24包"),
            ("咖啡豆 250g 2袋", "咖啡豆 250克 × 2袋"),
            ("固态硬盘 P8 2TB", "固态硬盘 P8 2 TB")
        ] {
            let result = quote(name, [line(title, 0.03, 0.3), line("¥68", 0.04, 0.38)])
            XCTAssertEqual(result.price, "68", name)
        }
        for title in ["汽水 330×24罐", "汽水 1330×12罐", "汽水 330g×12罐", "汽水 330ml×12罐/24罐"] {
            let result = quote("汽水 330ml 12罐", [line(title, 0.03, 0.3), line("¥68", 0.04, 0.38)])
            XCTAssertNil(result.amount, title)
        }
    }

    func testOCRMayFuseAnAlphanumericModelAndStorageButCannotChangeTheirDigits() {
        let query = "蓝牙音箱 X8 128GB"
        for (title, expected) in [("蓝牙音箱 X8128GB", "149.90"), ("蓝牙音箱 X81 28GB", ""),
                                  ("蓝牙音箱 X8 512GB", ""), ("蓝牙音箱 AX8128GB", ""),
                                  ("蓝牙音箱 X8 128GB/256GB", "")] {
            let result = quote(query, [line(title, 0.36, 0.31), line("¥149.90", 0.36, 0.38)])
            XCTAssertEqual(result.price, expected, title)
        }
    }

    func testSearchHeaderUsesTheDisplayedSpecsAndAllowsEquivalentTypography() {
        let rows = [
            line("综合  销量  筛选", 0.02, 0.13),
            line("农夫山泉 天然水 550mL×24瓶", 0.03, 0.33),
            line("¥32.9", 0.04, 0.39)
        ]
        for field in ["农夫山泉 天然水 550毫升 * 24瓶", "农夫山泉天然水550ｍＬ×24瓶", "农夫山泉天然水550m1 …"] {
            let match = ShoppingVision.searchResult(query: water, source: "淘宝",
                lines: [line(field, 0.13, 0.07, 0.76)] + rows)
            XCTAssertEqual(match.price, "32.9", field)
        }
        for field in ["农夫山泉天然水550ml 12瓶", "农夫山泉纯净水550ml 24瓶", "农夫山泉…", "其他搜索"] {
            let stale = ShoppingVision.searchResult(query: water, source: "淘宝",
                lines: [line(field, 0.13, 0.07, 0.76)] + rows)
            XCTAssertNil(stale.amount, field)
        }
    }

    func testPriceIsNotComparedAcrossImplicitOrConflictingVariants() {
        let lines = [
            line("农夫山泉", 0.02, 0.27),
            line("饮用天然水 550*24瓶", 0.02, 0.31),
            line("¥29.9", 0.02, 0.36),
            line("农夫山泉 纯净水550ml×24瓶", 0.52, 0.31),
            line("¥22.9", 0.52, 0.36)
        ]
        let vague = quote("农夫山泉 550ml 24瓶", lines)
        XCTAssertNil(vague.amount)
        XCTAssertEqual(Set(vague.candidates), ["29.9", "22.9"])
        XCTAssertEqual(quote(water, lines).price, "29.9")
    }

    func testSelectsOnlyTheLowestIndependentlyMatchedUnconditionalOffer() {
        let lines = [
            line("蓝牙音箱 X8 128GB", 0.04, 0.25),
            line("¥169.90", 0.04, 0.30),
            line("蓝牙音箱 X8 128GB", 0.53, 0.25),
            line("¥149.9", 0.53, 0.30),
            line("蓝牙音箱 X8 128GB 新人券后", 0.04, 0.55),
            line("¥90", 0.04, 0.60),
            line("蓝牙音箱 X8 64GB", 0.53, 0.55),
            line("¥99", 0.53, 0.60)
        ]
        let offer = quote("蓝牙音箱 X8 128GB", lines)
        XCTAssertEqual(offer.price, "149.9")
        XCTAssertEqual(offer.evidence, .lowestVisible)
        XCTAssertEqual(Set(offer.candidates), ["169.90", "149.9", "90"])
    }

    private func line(_ text: String, _ x: Double, _ y: Double, _ width: Double = 0.36) -> ShoppingLine {
        ShoppingLine(text: text, x: x, y: y, width: width, height: 0.019)
    }

    private func quote(_ query: String, _ lines: [ShoppingLine], source: String = "淘宝") -> AssistantQuote {
        let result = ShoppingComparison.quote(query: query, source: source, lines: lines)
        XCTAssertEqual(result.source, source)
        XCTAssertLessThanOrEqual(result.terms.count, 60)
        XCTAssertFalse(result.terms.isEmpty)
        return result
    }

    func testTaobaoListMatchesTheLabelAndWrappedSpecifications() {
        let offer = quote(water, [
            line("¥31.9", 0.398, 0.932),
            line("百亿补贴 农夫山泉红盖天然水550ml", 0.398, 0.843, 0.58),
            line("*24瓶天然矿物质纸箱塑膜随机发", 0.389, 0.867, 0.55)
        ])
        XCTAssertEqual(offer.price, "31.9")
    }

    func testJDSeparateNaturalWaterFromPurifiedWaterAndIgnoreImagePrice() {
        let lines = [
            line("农夫山泉 纯净水550ml*24瓶", 0.4, 0.17, 0.5),
            line("¥21.9", 0.41, 0.25),
            line("农夫山泉 饮用水饮用天然水", 0.485, 0.42, 0.45),
            line("550ml*24瓶 整装 塑膜随机发", 0.409, 0.446, 0.5),
            line("¥1.99", 0.02, 0.49, 0.15),
            line("¥33.9", 0.406, 0.515)
        ]
        XCTAssertEqual(quote(water, lines, source: "京东").price, "33.9")
        let ambiguous = quote("农夫山泉 550ml 24瓶", lines, source: "京东")
        XCTAssertEqual(ambiguous.price, "")
        XCTAssertEqual(ambiguous.candidates, ["21.9", "33.9"])
    }

    func testPriceOnRecommendationTileCannotBorrowAnotherListingsTitle() {
        let lines = [
            line("整装农夫山泉天然饮用水5", 0.485, 0.420, 0.485),
            line("50ml*24瓶 塑膜随机发货", 0.406, 0.446),
            line("¥33.9", 0.406, 0.515),
            line("农夫山泉 天然水550ml 24瓶", 0.315, 0.76, 0.45),
            line("¥25.9", 0.64, 0.88, 0.11)
        ]
        let offer = quote(water, lines, source: "京东")
        XCTAssertEqual(offer.price, "33.9")
        XCTAssertEqual(offer.candidates, ["33.9"])
    }

    func testPDDKeepsWaterfallColumnsSeparateAndReadsImpliedBottleVolume() {
        let lines = [
            line("农夫山泉", 0.017, 0.159),
            line("-饮用天然水550*24瓶-", 0.069, 0.372),
            line("百江补贴", 0.026, 0.411, 0.12),
            line("品牌 农夫山泉【农夫山", 0.162, 0.409, 0.31),
            line("¥23.49", 0.023, 0.464, 0.15),
            line("农夫山泉纯净水 550mL×24瓶", 0.51, 0.371, 0.45),
            line("¥18.78", 0.52, 0.463, 0.15),
            line("新人 农夫山泉 天然水 550毫升 24瓶", 0.52, 0.74, 0.46),
            line("¥7.99", 0.54, 0.812, 0.14)
        ]
        XCTAssertEqual(quote(water, lines, source: "拼多多").price, "23.49")
    }

    func testMergedSalesCountDoesNotAlterCentsOrResolveMixedVersions() {
        let lines = [
            line(band, 0.12, 0.075),
            line("小米手环10/10NFC", 0.39, 0.31),
            line("¥257.218万+人付款", 0.39, 0.40)
        ]
        let offer = quote(band, lines)
        XCTAssertEqual(offer.price, "")
        XCTAssertEqual(offer.candidates, ["257.21"])
    }

    func testJDRejectedVersionsDoNotBorrowAHeaderOrCrossOutPrice() {
        let lines = [
            line(band, 0.12, 0.075),
            line("智能运动NFC小米手环10标", 0.403, 0.22, 0.56),
            line("准版", 0.4, 0.246),
            line("¥229到手价 ¥249", 0.4, 0.305),
            line("小米手环10 Pro", 0.39, 0.427),
            line("¥279", 0.39, 0.50),
            line("荣耀手环10 标准版", 0.39, 0.636),
            line("¥199", 0.39, 0.71)
        ]
        let result = quote(band, lines, source: "京东")
        XCTAssertEqual(result.price, "")
        XCTAssertTrue(result.candidates.contains("229"))
        XCTAssertFalse(result.candidates.contains("249"))
        XCTAssertFalse(result.candidates.contains("199"))
    }

    func testWaterfallRejectsOtherModelAndUnrelatedPrice() {
        let lines = [
            line("小米手环10 标准版", 0.52, 0.31),
            line("Smart Band 11", 0.03, 0.32),
            line("抢券后¥219", 0.03, 0.39)
        ]
        let result = quote(band, lines, source: "拼多多")
        XCTAssertEqual(result.price, "")
        XCTAssertTrue(result.candidates.isEmpty)
    }

    func testOnlyTheActualPriceSurvivesSavingsInstalmentsAndQuantity() {
        for noise in ["省¥128", "已优惠￥200", "立减 ¥50", "原价¥6,999", "分期¥99", "¥99/期", "¥40优惠券", "¥12件"] {
            let offer = quote("iPhone 16 Pro 256GB", [
                line("Apple iPhone 16 Pro 256GB", 0.391, 0.30, 0.57),
                line(noise, 0.397, 0.35),
                line("到手价 ￥5,999.90", 0.40, 0.39)
            ])
            XCTAssertEqual(offer.price, "5999.90", noise)
            XCTAssertEqual(offer.candidates, ["5999.90"], noise)
        }
    }

    func testWrongStorageAccessoriesAndOtherModelsDoNotQualify() {
        for name in ["适用小米手环10 标准版", "小米手环10 标准版表带", "小米手环100 标准版", "荣耀手环10 标准版"] {
            let offer = quote(band, [line(name, 0.4, 0.3), line("¥90", 0.4, 0.39)])
            XCTAssertEqual(offer.price, "", name)
            XCTAssertTrue(offer.candidates.isEmpty, name)
        }
        XCTAssertEqual(quote("iPhone 16 256GB", [line("iPhone 16 512GB", 0.4, 0.31), line("¥5999", 0.4, 0.4)]).price, "")
    }

    func testAmbiguousPriceNeedsSelectionAndNoPrivateTextAppearsInTerms() {
        let offer = quote(band, [
            line("小米手环10 标准版", 0.36, 0.23),
            line("联系张先生 13812345678", 0.36, 0.26),
            line("¥229 ¥249", 0.36, 0.32)
        ])
        XCTAssertEqual(offer.price, "")
        XCTAssertEqual(offer.candidates, ["229", "249"])
        XCTAssertFalse(offer.terms.contains("张先生"))
        XCTAssertFalse(offer.terms.contains("138"))
    }

    func testBlockedScreensAndQueryInSearchBoxCannotProduceOffers() {
        for block in ["请填写验证码", "拖动滑块", "广告 跳过 3 秒", "请先登录", "立即支付"] {
            let offer = quote(band, [line(block, 0.16, 0.08), line(band, 0.4, 0.21), line("¥199", 0.4, 0.29)])
            XCTAssertEqual(offer.price, "", block)
            XCTAssertTrue(offer.candidates.isEmpty, block)
        }
        XCTAssertTrue(quote(band, [line(band, 0.22, 0.086), line("¥199", 0.4, 0.165)]).candidates.isEmpty)
        XCTAssertTrue(quote("", []).candidates.isEmpty)
    }
}
