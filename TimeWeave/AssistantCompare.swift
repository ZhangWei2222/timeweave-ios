import PhotosUI
import SwiftUI

struct AssistantCompare: View {
    let onCompose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var product: String
    @State private var offers: [AssistantQuote]
    private let scanned: Bool
    @Environment(\.openURL) private var openURL

    init(request: ShoppingRequest, onCompose: @escaping (String) -> Void) {
        self.onCompose = onCompose
        self.scanned = request.scanned
        _product = State(initialValue: request.product)
        _offers = State(initialValue: request.offers)
    }
    @State private var error: String?
    @State private var reader: Task<Void, Never>?
    @State private var reading: UUID?
    private var ranked: [AssistantQuote] { AssistantQuote.ranked(offers) }
    @AppStorage("shopping.shortcut.confirmed") private var shoppingReady = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("商品、容量、版本等", text: $product)
                        .accessibilityIdentifier("comparisonProduct")
                    if !scanned {
                        Button {
                            guard let url = ShoppingRequest.shortcutURL(product) else { return }
                            openURL(url) { opened in
                                if !opened { error = "请先在系统中添加「时序比价」快捷指令。" }
                            }
                        } label: {
                            Label("自动查三家", systemImage: "bolt.fill")
                        }
                        .accessibilityIdentifier("compareThreeStores")
                        .disabled(ShoppingRequest.shortcutURL(product) == nil || reader != nil)
                        if !shoppingReady { ShoppingInstaller() }
                    }
                } footer: {
                    if scanned {
                        Text("仅比较本次搜索首屏中匹配的报价。请核对型号、规格、优惠条件和运费。尚未匹配的候选价可点选补充。")
                    } else if shoppingReady {
                        Text("运行时临时截取三家购物页面并在本机识别。请保持屏幕解锁，不要切换应用。")
                    } else {
                        Text("首次使用先添加「时序比价」快捷指令。运行时会在淘宝、京东和拼多多搜索并临时截屏，请勿切换页面。也可手填报价或选图。")
                    }
                }
                if ranked.count > 1, let lowest = ranked.first?.amount {
                    Section("已填报价 · 由低到高") {
                        ForEach(ranked) { quote in
                            if let price = quote.amount {
                                HStack {
                                    Text(quote.source)
                                    Spacer()
                                    Text("¥" + money(price)).monospacedDigit()
                                    Text(price == lowest ? "最低" : "+" + money(price - lowest))
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(price == lowest ? AssistantTheme.accent : .secondary)
                                }
                            }
                        }
                        Button("生成比价分析草稿") {
                            let items = ranked.map { "\($0.source)  ¥\($0.price)  \($0.terms)" }.joined(separator: "\n")
                            let text = "请根据下列待核对的页面报价比较价差、优惠条件、售后风险和选择建议。没有证据时标注待核实。\n\(product)\n" + items
                            dismiss()
                            onCompose(text)
                        }
                    }
                }
                ForEach($offers) { $quote in
                    Section {
                        HStack {
                            TextField("平台", text: $quote.source).frame(maxWidth: 100)
                            Text("¥").foregroundStyle(.secondary)
                            TextField("到手价", text: $quote.price).keyboardType(.decimalPad)
                                .accessibilityIdentifier("price_" + quote.source)
                            if reading == quote.id { ProgressView() }
                            else {
                                QuotePicker { item in recognize(item, id: quote.id) }
                                    .disabled(reader != nil)
                            }
                        }
                        if !quote.price.isEmpty && quote.amount == nil {
                            Text("请填正数，最多两位小数").font(.caption).foregroundStyle(.red)
                        }
                        if scanned, !quote.terms.isEmpty {
                            Text(quote.terms).font(.footnote).foregroundStyle(.secondary)
                        }
                        if !quote.candidates.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack {
                                    ForEach(quote.candidates, id: \.self) { value in
                                        Button("¥" + value) { quote.price = value }.buttonStyle(.bordered)
                                    }
                                }
                            }
                        }
                        if !scanned {
                            TextField("优惠条件、保修或版本差异", text: $quote.terms)
                                .font(.subheadline)
                        }
                    }
                }
                Section {
                    Button("添加其他报价") { offers.append(.init(source: "")) }.disabled(offers.count >= 8)
                } footer: {
                    Text("比较在本机完成。生成草稿只带入上面填写的商品和报价，发送前仍可修改。")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("商品比价").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .alert("无法提取报价", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("知道了") {}
            } message: { Text(error ?? "") }
        }.onDisappear { reader?.cancel() }
    }

    private func money(_ value: Decimal) -> String {
        value.formatted(.number.precision(.fractionLength(2)))
    }

    private func recognize(_ item: PhotosPickerItem, id: UUID) {
        guard reader == nil else { return }
        reading = id
        reader = Task {
            defer { reading = nil; reader = nil }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw AssistantImport.Issue.unreadableImage }
                let tokens = AssistantQuote.prices(in: try await AssistantReader.image(data))
                try Task.checkCancellation()
                guard let index = offers.firstIndex(where: { $0.id == id }) else { return }
                offers[index].candidates = tokens
                if tokens.isEmpty { error = "没有识别到明确的人民币报价，请手动填写。" }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

/// The installer is supplied by the owner, never by the model or conversation.
/// A release can embed an Apple sharing URL; personal builds can use a signed file.
struct ShoppingInstaller: View {
    private var link: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "TimeWeaveShortcutLink") as? String,
              text.range(of: #"^https://(?:www\.)?icloud\.com/shortcuts/[a-zA-Z0-9]+$"#,
                         options: .regularExpression) != nil else { return nil }
        return URL(string: text)
    }

    private var file: URL? {
        if let bundled = Bundle.main.url(forResource: ShoppingRequest.shortcutName, withExtension: "shortcut") {
            return bundled
        }
        guard let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let item = cache.appendingPathComponent(ShoppingRequest.shortcutName + ".shortcut")
        return FileManager.default.fileExists(atPath: item.path) ? item : nil
    }

    var body: some View {
        if let link {
            Link(destination: link) { Label("启用手机比价", systemImage: "plus.app") }
            Text("请在系统中添加「时序比价」，回来后直接查价。").font(.footnote).foregroundStyle(.secondary)
        } else if let file {
            ShareLink(item: file, preview: SharePreview("时序比价")) {
                Label("添加「时序比价」", systemImage: "square.and.arrow.up")
            }.accessibilityIdentifier("saveComparisonShortcut")
            Text("请在系统中打开签名文件并按原名添加。若没有直接打开选项，请存储到“文件”，再轻点该文件。")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("如果尚未添加「时序比价」，本机缺少安装文件。请先使用随 App 提供的签名快捷指令。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct QuotePicker: View {
    let ready: (PhotosPickerItem) -> Void
    @State private var item: PhotosPickerItem?
    var body: some View {
        PhotosPicker(selection: $item, matching: .images) {
            Label("选图", systemImage: "photo").font(.subheadline)
        }.buttonStyle(.borderless).onChange(of: item) { next in
            guard let next else { return }
            item = nil
            ready(next)
        }
    }
}

private extension AnalysisServiceSettings {
    var shoppingAccount: String {
        LedgerScope(origin: remoteAddress, accountID: accountID ?? "remote").cacheName
    }
}

/// Only a verified run may grant this permission. The home menu can revoke it.
struct ShoppingAutoRunToggle: View {
    var supportsPageVision = false
    @EnvironmentObject private var service: AnalysisServiceSettings
    @AppStorage("shopping.authorized.ticket.v1") private var approvedAccount = ""
    @AppStorage("shopping.preview.missing.v1") private var reviewAccount = ""

    var body: some View {
        if approvedAccount == service.shoppingAccount {
            if supportsPageVision {
                Toggle("自动查价缺价时预览复核", isOn: Binding(
                    get: { reviewAccount == service.shoppingAccount },
                    set: { reviewAccount = $0 ? service.shoppingAccount : "" }
                ))
            }
            Button {
                approvedAccount = ""
                reviewAccount = ""
                DeviceUserInput.shared.clear()
            } label: {
                Label("关闭自动查价", systemImage: "hand.raised")
            }.accessibilityIdentifier("shoppingDisableAuto")
        }
    }
}

struct ShoppingReceipt: View {
    let quotes: [DeviceToolPayload.Quote]

    private var count: Int { quotes.compactMap(\.price).count }
    private var heading: String {
        let fraction = "\(count)/\(quotes.count) 家有报价"
        if count == 0 { return fraction + "，暂不能比较" }
        if count == 1 { return "仅" + fraction + "，暂不能比较" }
        return count == quotes.count ? fraction : fraction + "，仅比较已核实报价"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: count < quotes.count ? "exclamationmark.circle" : "tag.fill")
                    .foregroundStyle(count < quotes.count ? Color.orange : AssistantTheme.accent)
                    .accessibilityHidden(true)
                Text(heading).fontWeight(.semibold).accessibilityIdentifier("shoppingReceiptSummary")
            }
            ForEach(quotes, id: \.source) { quote in
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(quote.source).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    if let raw = quote.price, let price = AssistantQuote(source: quote.source, price: raw).amount {
                        if quote.note.hasPrefix("同规格最低可见标价") {
                            Text("同规格最低标价").font(.caption).foregroundStyle(AssistantTheme.muted)
                        }
                        Text("¥" + price.formatted(.number.precision(.fractionLength(2))))
                            .monospacedDigit().fontWeight(.semibold).foregroundStyle(AssistantTheme.accent)
                    } else {
                        Text(quote.note).foregroundStyle(AssistantTheme.muted).font(.footnote)
                            .multilineTextAlignment(.trailing)
                    }
                }.accessibilityElement(children: .combine)
            }
            if count > 0 {
                Text("搜索页标价，运费和优惠以结算页为准。").font(.caption).foregroundStyle(AssistantTheme.muted)
            }
        }
        .font(.subheadline)
        .foregroundStyle(AssistantTheme.ink)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shoppingReceipt")
    }
}

struct ShoppingOperation: View {
    let scope: String
    let product: String
    let turn: ConversationTurn
    @Binding var comparison: ShoppingRequest?
    let supportsPageVision: Bool
    let recordQuotes: ([DeviceToolPayload.Quote]) -> Void
    let finish: (DeviceResult.Status, String) -> Void

    @EnvironmentObject private var service: AnalysisServiceSettings
    @Environment(\.scenePhase) private var phase
    @AppStorage("shopping.authorized.ticket.v1") private var approvedAccount = ""
    @AppStorage("shopping.shortcut.confirmed") private var ready = false
    @AppStorage("shopping.preview.missing.v1") private var reviewAccount = ""
    @State private var optIn = false
    @State private var reviewMissing = false
    @State private var selectedScan: PageScan?
    @State private var waiting = false
    @State private var failure: String?
    @State private var showSetup = false

    var body: some View {
        Text(product).font(.body).fixedSize(horizontal: false, vertical: true)
            .task { startIfAuthorized() }
        if let returned = comparison, let handoff = AssistantInbox.shared.shopping,
           handoff.matches(returned, scope: scope),
           let quotes = DeviceToolPayload.checkedQuotes(returned, query: product) {
            if handoff.verified, supportsPageVision, !returned.reviewScans.isEmpty {
                reviewMissingPages(returned, quotes: quotes)
            } else {
                quoteReview(quotes, verified: handoff.verified)
            }
        } else if waiting {
            ProgressView("正在等待手机返回搜索结果…")
            Text("请保持屏幕解锁。若系统提示找不到快捷指令或运行中断，可返回安装或重试。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("没有返回结果") { interrupted() }
                .task {
                    try? await Task.sleep(for: .seconds(180))
                    if !Task.isCancelled, waiting { interrupted() }
                }
        } else {
            Text("快捷指令将在淘宝、京东、拼多多搜索，并在本机临时截屏。仅回传各平台的匹配标价和核对提示。")
                .font(.footnote).foregroundStyle(.secondary)
            if let failure { Text(failure).foregroundStyle(.secondary).font(.footnote) }
            if !ready || showSetup { ShoppingInstaller() }
            else { Button("重新添加快捷指令") { showSetup = true }.font(.footnote) }
            if supportsPageVision {
                Toggle("本次缺价时逐张复核", isOn: $reviewMissing)
                Text("本机重试后仍未读清的页面会临时保留预览。每张图片都要经你确认才会发送给视觉模型。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if approvedAccount == service.shoppingAccount {
                ShoppingAutoRunToggle()
            } else {
                Toggle("以后自动查三家", isOn: $optIn)
                    .accessibilityIdentifier("shoppingOptIn")
                Text("新版快捷指令验证通过后，允许当前账号在你直接提出比价请求时自动搜索、临时截屏并回传匹配报价。可在首页「手机能力」关闭。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button(failure == nil ? "查三家并分析" : "重新查询") { launch() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("deviceStartShopping")
#if DEBUG && targetEnvironment(simulator) && TIMEWEAVE_AGENT_INTEGRATION
            // Explicit loopback fixture only. Exercise the actual receipt delivery
            // and UI with synthetic evidence, without granting automatic launch.
            if ProcessInfo.processInfo.arguments.contains("--reset-ledger-for-ui-testing"),
               ProcessInfo.processInfo.arguments.contains("--test-agent-loop") {
                Button("模拟部分回执") {
                    var request = ShoppingRequest(product: product, scanned: true)
                    request.offers[0].evidence = .pageUnconfirmed
                    request.offers[1].price = "21.9"
                    request.offers[1].evidence = .matched
                    request.offers[2].evidence = .noMatch
                    if let quotes = DeviceToolPayload.checkedQuotes(request, query: product) { submit(quotes) }
                }.accessibilityIdentifier("testPartialReceipt")
            }
#endif
        }
        Button("跳过本次查价") {
            comparison = nil
            AssistantInbox.shared.endShopping(scope: scope)
            finish(.declined, "用户跳过本次查询，没有获得三家可核实的报价。请勿自动重试。")
        }
    }

    @ViewBuilder
    private func reviewMissingPages(_ request: ShoppingRequest, quotes: [DeviceToolPayload.Quote]) -> some View {
        ShoppingReceipt(quotes: quotes)
        Text("本机未读清以下页面。可以逐张检查，也可以只用现有结果。")
            .font(.footnote).foregroundStyle(.secondary)
        ForEach(ShoppingRequest.platforms, id: \.self) { shop in
            if let scan = request.reviewScans[shop] {
                Button("复核\(shop)页面") { selectedScan = scan }
            }
        }
        Button("按现有结果分析") { submit(quotes, verified: true) }
            .buttonStyle(.borderedProminent)
            .sheet(item: $selectedScan) { scan in
                if let shop = request.reviewScans.first(where: { $0.value.id == scan.id })?.key {
                    PageReview(goal: "核对\(shop)搜索的「\(product)」。逐行保留搜索框、筛选栏、标题、规格与标价及其位置。",
                               client: try? service.makeClient(), confirmation: "采用这条标价", fixedScan: scan,
                               validate: { page in
                        request.candidate(for: shop, scanID: scan.id, from: page).map {
                            "匹配到 \(shop) ¥\($0.price)。请核对截图中的商品、规格和价格。"
                        }
                    }) { page in
                        guard var current = comparison, current.id == request.id,
                              AssistantInbox.shared.shopping?.matches(current, scope: scope) == true,
                              let index = current.offers.firstIndex(where: { $0.source == shop }),
                              let quote = current.candidate(for: shop, scanID: scan.id, from: page) else { return }
                        current.offers[index] = quote
                        current.reviewScans[shop] = nil
                        comparison = current
                    }
                }
            }
    }

    @ViewBuilder
    private func quoteReview(_ quotes: [DeviceToolPayload.Quote], verified: Bool) -> some View {
        ShoppingReceipt(quotes: quotes)
        if verified {
            ProgressView("正在核对报价…")
                .task {
                    guard !Task.isCancelled else { return }
                    submit(quotes, verified: true)
                }
        } else {
            Text("旧版快捷指令没有任务标记。请核对以上搜索首屏标价，确认属于本次查询后再交给助手。")
                .font(.footnote).foregroundStyle(.secondary)
                .onAppear { revoke() }
            Button("确认并分析") { submit(quotes) }.buttonStyle(.borderedProminent)
            Button("重新查询") { launch() }
        }
    }

    private func startIfAuthorized() {
        let scope = service.remoteAddress + "#" + (service.accountID ?? "remote") + "#" + String(service.revision)
        guard DeviceUserInput.shared.consume(id: turn.messageID, question: turn.question, scope: scope),
              ready, approvedAccount == service.shoppingAccount, phase == .active,
              UIApplication.shared.applicationState == .active, !Task.isCancelled,
              !waiting, comparison == nil, turn.steeredInputs.isEmpty, turn.deviceSteps.isEmpty,
              ShoppingHandoff.permitsAutomaticLaunch(question: turn.question, product: product)
        else { return }
        launch(automatic: true)
    }

    private func revoke() {
        if approvedAccount == service.shoppingAccount { approvedAccount = "" }
        if reviewAccount == service.shoppingAccount { reviewAccount = "" }
    }

    private func submit(_ quotes: [DeviceToolPayload.Quote], verified: Bool = false) {
        if verified, optIn, quotes.contains(where: { $0.price != nil }) { approvedAccount = service.shoppingAccount }
        comparison = nil
        AssistantInbox.shared.endShopping(scope: scope)
        guard let output = DeviceToolPayload.json(quotes) else {
            finish(.failed, "本机未能读取本次搜索结果。")
            return
        }
        recordQuotes(quotes)
        finish(quotes.contains(where: { $0.price != nil }) ? .succeeded : .failed, output)
    }

    private func launch(automatic: Bool = false) {
        guard let url = ShoppingRequest.shortcutURL(product) else { return }
        comparison = nil
        waiting = true
        failure = nil
        let offerPreview = automatic ? reviewAccount == service.shoppingAccount : reviewMissing
        AssistantInbox.shared.beginShopping(scope: scope, product: product,
                                            reviewMissing: supportsPageVision && offerPreview)
        UIApplication.shared.open(url) { opened in
            if !opened { interrupted() }
        }
    }

    private func interrupted() {
        AssistantInbox.shared.endShopping(scope: scope)
        revoke()
        waiting = false
        showSetup = true
        failure = "未收到结果。请检查「时序比价」是否已添加、应用是否已安装或登录。"
    }
}
