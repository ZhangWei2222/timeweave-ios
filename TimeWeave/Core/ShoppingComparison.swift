import Foundation

/// A Vision observation in normalized screen coordinates, measured from the top left.
struct ShoppingLine: Sendable {
    let text: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

enum ShoppingComparison {
    static func quote(query: String, source: String, lines: [ShoppingLine]) -> AssistantQuote {
        var result = AssistantQuote(source: source)
        let product = Product(query)
        let ordered = lines.filter {
            (0...1).contains($0.x) && (0...1).contains($0.y) && $0.width > 0 && $0.height > 0
        }.sorted { $0.y < $1.y }
        let page = compact(ordered.map(\.text).joined(separator: " "))
        if page.containsAny(["验证码", "滑动验证", "拖动滑块", "安全验证", "请完成验证", "登录后查看",
                             "请先登录", "短信登录", "账号登录", "一键登录", "访问异常", "操作频繁"]) {
            result.terms = "请在平台完成验证或登录后重试"
            return result
        }
        guard product.words.contains(where: { $0.first?.isLetter == true }),
              !page.containsAny(["跳过", "开屏广告", "摇一摇", "扭动手机", "立即下载", "重新加载", "网络异常",
                                 "暂无搜索结果", "没有找到相关", "提交订单", "确认订单", "收银台", "立即支付"]) else {
            result.terms = "未识别到商品搜索结果，请核对页面后重试"
            return result
        }

        // Keep the search box and filter bar out of the evidence for a matching SKU.
        let header = ordered.last { $0.y < 0.25 && compact($0.text).containsAny(["综合", "筛选", "销量优先"]) }
        if header == nil && page.contains("广告") {
            result.terms = "当前可能是广告页，请等待搜索结果加载"
            return result
        }
        let body = ordered.filter { $0.y > max(0.10, header?.y ?? 0) }
        // List titles start beside the photo and extend past the screen midpoint.
        // In a waterfall the price on the left must never inherit the title on the right.
        let list = body.contains {
            $0.x > 0.24 && $0.x < 0.50 && $0.x + $0.width > 0.56 && product.hasName(in: compact($0.text))
        }
        let lanes = list ? [body.filter { $0.x > 0.24 }] :
            [body.filter { $0.x < 0.5 }, body.filter { $0.x >= 0.5 }]

        var certain = [String]()
        var possible = [String]()
        for lane in lanes {
            var card = [Row]()
            for row in rows(in: lane) {
                card.removeAll { row.y - $0.y > 0.15 }
                card.append(row)
                let prices = amounts(in: row.text)
                guard !prices.isEmpty else { continue }
                // A list can also contain horizontal carousels. Require the visible
                // price to line up with an actual title, not a nearby mini-card.
                let aligned = !list || card.contains { title in
                    guard let priceX = row.priceX else { return false }
                    return title.lines.contains {
                        $0.x + $0.width > 0.56 && abs($0.x - priceX) <= 0.12 &&
                        product.hasName(in: compact($0.text))
                    }
                }
                let text = card.map(\.text).joined(separator: " ")
                card.removeAll()
                guard aligned, let match = product.match(text) else { continue }
                let conditional = compact(text).containsAny(["新人", "新客", "会员价", "首单", "抢券", "券后", "以旧换新",
                                                           "换购", "预估", "低至", "起售", "每件", "多件", "预售"]) ||
                                  row.text.matches(#"¥\s*[\d.,]+\s*元?起"#)
                if match && !conditional && prices.count == 1 {
                    certain.append(prices[0])
                } else {
                    possible.append(contentsOf: prices)
                }
            }
        }
        var seen = Set<Decimal>()
        for price in certain + possible {
            guard let amount = AssistantQuote(source: source, price: price).amount else { continue }
            if seen.insert(amount).inserted { result.candidates.append(price) }
            if result.candidates.count == 8 { break }
        }
        if let first = certain.first, certain.allSatisfy({ $0 == first }) {
            result.price = first
            result.terms = "同款搜索页标价，请核对优惠资格、运费和最终结算价"
        } else if !result.candidates.isEmpty {
            result.terms = "存在多个报价或版本、优惠条件不明，请核对后选价"
        } else {
            result.terms = "未识别到匹配的商品与报价，请核对搜索结果或手动填写"
        }
        return result
    }

    private struct Row {
        let text: String
        let y: Double
        let lines: [ShoppingLine]

        var priceX: Double? {
            lines.first(where: { !ShoppingComparison.amounts(in: normalized($0.text)).isEmpty })?.x
        }
    }

    private static func rows(in lane: [ShoppingLine]) -> [Row] {
        var rows = [Row]()
        var remaining = lane[...]
        while let first = remaining.first {
            let center = first.y + first.height / 2
            let items = remaining.prefix {
                abs($0.y + $0.height / 2 - center) < max(0.009, first.height * 0.65)
            }
            let ordered = items.sorted { $0.x < $1.x }
            let text = ordered.map(\.text).joined(separator: " ")
            rows.append(Row(text: normalized(text), y: first.y, lines: ordered))
            remaining = remaining.dropFirst(items.count)
        }
        return rows
    }

    private static let money = try! NSRegularExpression(
        pattern: #"(?:¥|到手价|实付|券后价|补贴后|拼单价|售价)\s*[:：]?\s*((?:\d{1,3}(?:,\d{3})+|\d{1,8})(?:\.\d{1,2})?)(?![\d.,])"#
    )

    private static func amounts(in line: String) -> [String] {
        // Vision may concatenate the payment count with the fractional part of a price.
        let text = line.replacingOccurrences(of: #"(\.\d{2})\d+万\+?人(?:付款|购买|已买)"#,
                                            with: "$1 ", options: .regularExpression)
        let hits = money.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var prices = [String]()
        var labelled = [String]()
        for hit in hits {
            guard let range = Range(hit.range(at: 1), in: text) else { continue }
            let before = String(text[..<range.lowerBound]).replacingOccurrences(of: " ", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "¥:："))
            let after = String(text[range.upperBound...]).replacingOccurrences(of: " ", with: "")
            guard !before.matches(#"(省|原价|原售价|划线价|市场价|建议价|参考价|日常价|分期|月付|每期|月供|立减|减|抵扣?|优惠券?|补贴|券|直降|返现?|满|运费|定金|订金|首付|尾款|降价)$"#),
                  !after.matches(#"^(?:[x×*]?\d*期|/期|/月|月付|分期|优惠券|代金券|元?券|元?立减|件|人付款|万|原价(?!¥))"#)
            else { continue }
            let price = String(text[range]).replacingOccurrences(of: ",", with: "")
            guard AssistantQuote(source: "", price: price).amount != nil else { continue }
            prices.append(price)
            if after.hasPrefix("到手价") || before.matches(#"(?<!\d)(?:到手价|实付|券后价|补贴后)$"#) {
                labelled.append(price)
            }
        }
        return labelled.isEmpty ? prices : labelled
    }

    private struct Product {
        let query: String
        let words: [String]

        init(_ input: String) {
            query = compact(input)
            words = ShoppingComparison.tokens(in: normalized(input))
        }

        func hasName(in text: String) -> Bool {
            words.first.map { text.contains($0) } ?? false
        }

        /// nil for unrelated items, false for candidates requiring manual review.
        func match(_ card: String) -> Bool? {
            // Never treat a price (or a nearby payment count) as evidence for a model number.
            let details = card.replacingOccurrences(of: #"(?:¥|到手价|实付|券后价|补贴后|拼单价|售价)\s*[:：]?\s*[\d,.]+|\d+万?\+?人付款"#,
                                                     with: " ", options: .regularExpression)
            var title = compact(details)
            if query.contains("ml") && query.contains("水") {
                title = title.replacingOccurrences(of: #"(\d{2,4})[×*x](?=\d+瓶)"#, with: "$1ml*", options: .regularExpression)
            }
            guard hasName(in: title), !title.containsAny(["广告", "赞助", "推广"]) else { return nil }
            let accessories = ["适用", "适配", "专用", "兼容", "配件", "保护壳", "保护套", "手机壳", "贴膜", "钢化膜",
                               "表带", "腕带", "替换带", "充电线", "支架", "展示机", "模型机", "二手", "翻新"]
            guard !accessories.contains(where: { title.contains($0) && !query.contains($0) }) else { return nil }
            let parts = ShoppingComparison.tokens(in: title) + ShoppingComparison.tokens(in: details)
            let numeric = words.filter { $0.first?.isNumber == true }
            guard numeric.allSatisfy(parts.contains) else { return nil }
            let variants = ["标准版", "普通版", "nfc", "pro", "max", "plus", "ultra", "mini", "lite", "青春版", "国际版",
                            "陶瓷版", "纯净水", "天然水", "矿泉水", "苏打水"]
            let extraVersion = variants.contains { title.contains($0) && !query.contains($0) }
            let enoughDetail = !numeric.isEmpty || query.count >= 6
            return enoughDetail && words.allSatisfy(title.contains) && !extraVersion &&
                !title.matches(#"\d(?:gb|tb|ml|瓶|件|盒)?[/、或]\d"#)
        }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "毫升", with: "ml")
            .replacingOccurrences(of: "天然饮用水", with: "天然水")
    }

    private static func compact(_ text: String) -> String {
        normalized(text).filter { !$0.isWhitespace }
    }

    private static let token = try! NSRegularExpression(
        pattern: #"\d+(?:\.\d+)?(?:ml|gb|tb|kg|瓶|袋|件|支|盒|片|包|罐|升|克)?|[a-z]+|\p{Han}+"#
    )

    private static func tokens(in text: String) -> [String] {
        token.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }
}

private extension String {
    func containsAny(_ words: [String]) -> Bool { words.contains(where: contains) }
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}
