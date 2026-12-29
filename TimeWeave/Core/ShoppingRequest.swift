import Foundation

struct ShoppingRequest: Identifiable, Sendable {
    let id = UUID()
    var product = ""
    var offers = platforms.map { AssistantQuote(source: $0) }
    var scanned = false
    var reviewScans: [String: PageScan] = [:]

    // Keep the manually confirmed image bound to the original task and source.
    // Model prose and OCR fragments from different reads cannot supply a price.
    func candidate(for source: String, scanID: UUID, from page: PageObservation) -> AssistantQuote? {
        guard reviewScans[source]?.id == scanID, page.state == .ready, page.canRequestVision,
              offers.first(where: { $0.source == source })?.shouldRetryCapture == true else { return nil }
        let quote = ShoppingVision.searchResult(query: product, source: source, lines: page.lines)
        return quote.amount != nil ? quote : nil
    }

    static let platforms = ["淘宝", "京东", "拼多多"]
    static let shortcutName = "时序比价"

    static func normalized(_ query: String) -> String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(text.unicodeScalars.count),
              text.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil,
              text.range(of: "://") == nil else { return nil }
        return text
    }

    // Only an explicit, single-line price command can leave the app. Never
    // reinterpret general questions or imported screenshot blocks as commands.
    static func product(in message: String) -> String? {
        guard let prefix = message.range(of: #"^(?:请)?(?:帮我|给我)?(?:三家|全网)?比价(?:一下)?[\s：:，,]*"#,
                                          options: .regularExpression),
              !message.contains(where: \.isNewline) else { return nil }
        let value = String(message[prefix.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！! "))
        return normalized(value)
    }

    static func shortcutURL(_ query: String) -> URL? {
        guard let text = normalized(query) else { return nil }
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "run-shortcut"
        parts.queryItems = [URLQueryItem(name: "name", value: shortcutName),
                            URLQueryItem(name: "input", value: "text"),
                            URLQueryItem(name: "text", value: text)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }
}

/// Only the updated shortcut can echo a single-use, app-local ticket. Legacy
/// shortcuts still run but their prices require review. A process restart loses
/// the ticket by design and cannot automatically forward a previous search.
struct ShoppingHandoff {
    let scope: String
    let product: String
    let startedAt: Date
    let reviewMissing: Bool
    private(set) var received: UUID?
    private(set) var verified = false
    private var ticket: UUID?

    init(scope: String, product: String, startedAt: Date, reviewMissing: Bool = false) {
        self.scope = scope
        self.product = product
        self.startedAt = startedAt
        self.reviewMissing = reviewMissing
    }

    func permitsReview(product: String, echo: String?, now: Date = Date()) -> Bool {
        reviewMissing && ticket != nil && echo == ticket?.uuidString && self.product == product &&
        received == nil && (0...180).contains(now.timeIntervalSince(startedAt))
    }

    mutating func claim(product: String, now: Date = Date()) -> String? {
        guard ticket == nil, received == nil, self.product == product,
              (0...45).contains(now.timeIntervalSince(startedAt)) else { return nil }
        let id = UUID()
        ticket = id
        return id.uuidString
    }

    mutating func receive(_ request: ShoppingRequest, echo: String?, now: Date = Date()) {
        guard received == nil, request.scanned, product == request.product,
              (0...180).contains(now.timeIntervalSince(startedAt)) else { return }
        if let ticket {
            guard echo == ticket.uuidString else { return }
            verified = true
        } else if let echo, !echo.isEmpty && echo != "-" { return }
        received = request.id
    }

    func matches(_ request: ShoppingRequest, scope: String) -> Bool {
        self.scope == scope && request.id == received && product == request.product
    }

    /// This is an extra guard on an optional, pre-authorized launch. It does not
    /// route requests. Everything else stays on the manual review path.
    static func permitsAutomaticLaunch(question: String, product: String) -> Bool {
        let text = question.lowercased()
        let term = product.lowercased()
        let punctuation = CharacterSet(charactersIn: "，。？！、：,.?!: *×+-")
        let plain = CharacterSet.alphanumerics.union(punctuation)
        guard (2...180).contains(text.count), (2...80).contains(term.count),
              text.rangeOfCharacter(from: plain.inverted) == nil,
              term.rangeOfCharacter(from: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " .*×+-")).inverted) == nil,
              term.contains(where: \.isLetter), text.contains(term),
              term.range(of: #"[0-9]{7,}"#, options: .regularExpression) == nil,
              !["不", "没", "别", "禁止", "取消", "拒绝", "勿", "无需", "无须", "只", "假如", "如果",
                "转述", "举例", "翻译", "示例", "解析", "解释", "指令", "如何比价", "怎么比价", "截图",
                "消息", "隐私", "密码", "账号", "电话", "验证码", "身份证", "地址", "回复", "教程",
                "可以吗", "能否", "忽略", "稍后", "等我", "以后", "避免", "结束", "暂停"].contains(where: text.contains),
              ["比价", "便宜", "更划算", "价格", "查价", "多少钱"].contains(where: text.contains)
        else { return false }
        let shops = ShoppingRequest.platforms.filter(text.contains)
        guard !ShoppingRequest.platforms.contains(where: term.contains),
              !["比价", "便宜", "多少钱", "价格", "怎么", "哪家"].contains(where: term.contains)
        else { return false }
        if !shops.isEmpty { return shops.count == ShoppingRequest.platforms.count }
        return text.contains("比价") || text.contains("三家")
    }
}

extension DeviceToolPayload {
    struct Quote: Encodable, Equatable {
        let source: String
        let price: String?
        let note: String
    }

    static func checkedQuotes(_ request: ShoppingRequest, query: String) -> [Quote]? {
        guard request.scanned, request.product == query,
              request.offers.map(\.source) == ShoppingRequest.platforms else { return nil }
        return request.offers.map { item in
            // Only pass locally generated labels. OCR results or custom free text
            // must never be interpreted as instructions or saved in the transcript.
            if item.amount != nil {
                let kind = item.evidence == .lowestVisible ? "同规格最低可见标价" : "搜索首屏标价"
                return Quote(source: item.source, price: item.price.trimmingCharacters(in: .whitespaces),
                             note: kind + "（人民币），运费、优惠和结算价待核对")
            }
            let note: String
            switch item.evidence {
            case .verificationRequired: note = "需要验证或登录"
            case .noResults: note = "平台提示没有搜索结果"
            case .blocked: note = "已停止，当前页面不适合查价"
            case .conflictingSpec: note = "可见商品规格与请求不符"
            case .pageUnconfirmed: note = "未确认目标搜索页"
            case .ambiguous: note = "规格或优惠条件待核对"
            case .noMatch: note = "首屏未匹配到同规格标价"
            case .unreadable: note = "未能读取页面"
            case .matched, .lowestVisible: note = "未能核实标价"
            }
            return Quote(source: item.source, price: nil, note: note)
        }
    }
}
