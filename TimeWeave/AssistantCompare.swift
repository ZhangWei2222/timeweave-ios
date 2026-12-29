import PhotosUI
import SwiftUI

struct AssistantCompare: View {
    @ObservedObject var model: AIChatViewModel
    let onCompose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var product: String
    @State private var offers = ShoppingRequest.platforms.map { AssistantQuote(source: $0) }
    @State private var result: [DeviceToolPayload.Quote]?
    @State private var manual: Bool
    @State private var failure: String?
    @AppStorage("shopping.shortcut.confirmed") private var ready = false
    private let request: ShoppingRequest

    init(request: ShoppingRequest, model: AIChatViewModel, onCompose: @escaping (String) -> Void) {
        self.request = request
        self.model = model
        self.onCompose = onCompose
        _product = State(initialValue: request.product)
        _manual = State(initialValue: !request.scanned && !model.supportsShoppingVision)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("商品、型号和规格", text: $product)
                        .accessibilityIdentifier("comparisonProduct")
                        .disabled(request.scanned || result != nil)
                    if result == nil {
                        Button {
                            guard let url = ShoppingRequest.shortcutURL(product) else { return }
                            openURL(url) { ok in
                                if ok { dismiss() } else { failure = "请先添加比价快捷指令。" }
                            }
                        } label: {
                            Label(request.scanned ? "重新截取三家" : "自动查三家", systemImage: "bolt.fill")
                        }
                        .accessibilityIdentifier("compareThreeStores")
                        .disabled(ShoppingRequest.shortcutURL(product) == nil)
                        if !ready { ShoppingInstaller() }
                        if let failure { Text(failure).foregroundStyle(.secondary) }
                    }
                }
                if let result {
                    Section { ShoppingReceipt(quotes: result) }
                } else {
                    Section {
                        ShoppingReview(product: product, images: request.screenshots,
                                       model: model.supportsShoppingVision ? model.selectedModel : nil) {
                            result = $0
                        }
                    }
                    if !request.scanned {
                        DisclosureGroup("手动填写报价", isExpanded: $manual) {
                            manualPrices
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("商品比价").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }

    @ViewBuilder private var manualPrices: some View {
        ForEach($offers) { $quote in
            HStack {
                Text(quote.source)
                TextField("价格", text: $quote.price).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("price_" + quote.source)
            }
        }
        let ranked = AssistantQuote.ranked(offers)
        if ranked.count > 1, let lowest = ranked.first?.amount {
            Text("请核对同款和规格，以下只计算手填价差。").font(.caption)
            ForEach(ranked) { item in
                HStack {
                    Text(item.source)
                    Spacer()
                    Text(item.amount == lowest ? "最低" : "+" + money((item.amount ?? lowest) - lowest))
                }
            }
            Button("生成比价分析草稿") {
                let rows = ranked.map { "\($0.source) ¥\($0.price)" }.joined(separator: "\n")
                dismiss()
                onCompose("请比较手填报价，规格及优惠条件待核实。\n\(product)\n" + rows)
            }
        }
    }
}

private func money(_ value: Decimal) -> String {
    value.formatted(.number.precision(.fractionLength(2)))
}

/// Both entry points preview the same three re-encoded JPEGs. Only the
/// confirmation button creates a network task, even on a trusted shortcut run.
private struct ShoppingReview: View {
    let product: String
    let model: AssistantModel?
    let complete: ([DeviceToolPayload.Quote]) -> Void
    @EnvironmentObject private var service: AnalysisServiceSettings
    @State private var images: [String: Data]
    @State private var enlarged: String?
    @State private var problem: String?
    @State private var loading: String?
    @State private var job: Task<Void, Never>?

    init(product: String, images: [String: Data], model: AssistantModel?,
         complete: @escaping ([DeviceToolPayload.Quote]) -> Void) {
        self.product = product
        self.model = model
        self.complete = complete
        _images = State(initialValue: images)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(ShoppingRequest.platforms, id: \.self) { shop in
                    VStack(spacing: 6) {
                        Text(shop).font(.subheadline.bold())
                        if let data = images[shop], let image = UIImage(data: data) {
                            Button { enlarged = shop } label: {
                                Image(uiImage: image).resizable().scaledToFit()
                                    .frame(maxWidth: .infinity, maxHeight: 206)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).accessibilityLabel("放大" + shop + "截图")
                        } else {
                            Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 90)
                                .background(AssistantTheme.soft, in: RoundedRectangle(cornerRadius: 10))
                        }
                        if loading == shop { ProgressView() }
                        else { QuotePicker(hasImage: images[shop] != nil) { load($0, for: shop) } }
                    }.frame(maxWidth: .infinity)
                }
            }
            .accessibilityIdentifier("shoppingScreens")
            .disabled(job != nil)
            if images.count < 3 {
                Text("请按平台补齐三张商品截图。隐私、验证、支付或未加载完成的页面请重新选图。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
            if let model {
                Text("点图可放大。确认后，商品名和上面三张截图将一起发给当前服务及\(model.title)。请先检查通知和个人信息。")
                    .font(.footnote).foregroundStyle(.secondary)
                if job != nil && loading == nil {
                    ProgressView("正在核对三家规格和标价…")
                } else {
                    Button { send(model) } label: {
                        Label("确认发送给 " + model.title, systemImage: "paperplane.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("confirmShoppingUpload")
                    .disabled(job != nil || images.count != 3 || ShoppingRequest.normalized(product) == nil)
                }
            } else {
                Text("请连接支持截图比价的服务，再选择对话模型。").font(.footnote)
            }
        }
        .sheet(isPresented: Binding(get: { enlarged != nil }, set: { if !$0 { enlarged = nil } })) {
            if let shop = enlarged, let data = images[shop], let image = UIImage(data: data) {
                NavigationStack {
                    ScrollView { Image(uiImage: image).resizable().scaledToFit() }
                        .navigationTitle(shop).navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("完成") { enlarged = nil } }
                }
            }
        }
        .onDisappear { job?.cancel(); job = nil; loading = nil }
    }

    private func load(_ item: PhotosPickerItem, for shop: String) {
        guard job == nil else { return }
        loading = shop
        images[shop] = nil
        problem = nil
        job = Task {
            defer { loading = nil; job = nil }
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let jpeg = try await PageReader.scan(data: data).jpeg else {
                    problem = "\(shop)截图未通过本机检查，请换一张。"
                    return
                }
                try Task.checkCancellation()
                images[shop] = jpeg
            } catch {
                if !Task.isCancelled { problem = "\(shop)截图未能读取，请重新选择。" }
            }
        }
    }

    private func send(_ choice: AssistantModel) {
        guard job == nil, choice == model else { return }
        guard let input = ShoppingUpload(product: product, model: choice, screenshots: images) else {
            problem = "请检查商品名称和三张截图，移除隐私信息。"
            return
        }
        let revision = service.revision
        problem = nil
        job = Task {
            defer { job = nil }
            do {
                guard service.revision == revision else { return }
                let client = try service.makeClient()
                let result = try await client.compareShopping(input)
                guard !Task.isCancelled, revision == service.revision else { return }
                guard let quotes = result.quotes else { throw AgentClientError.invalidResponse }
                images.removeAll()
                complete(quotes)
            } catch {
                guard !Task.isCancelled else { return }
                problem = "没有获得可核对的报价。请检查截图和所选模型，确认后可重新发送。"
            }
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
    var hasImage = false
    let ready: (PhotosPickerItem) -> Void
    @State private var item: PhotosPickerItem?
    var body: some View {
        PhotosPicker(selection: $item, matching: .images) {
            Label(hasImage ? "换图" : "选图", systemImage: "photo").font(.footnote)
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
    @EnvironmentObject private var service: AnalysisServiceSettings
    @AppStorage("shopping.authorized.ticket.v1") private var approvedAccount = ""

    var body: some View {
        if approvedAccount == service.shoppingAccount {
            Button {
                approvedAccount = ""
                DeviceUserInput.shared.clear()
            } label: {
                Label("关闭自动查价", systemImage: "hand.raised")
            }.accessibilityIdentifier("shoppingDisableAuto")
        }
    }
}

struct ShoppingReceipt: View {
    let quotes: [DeviceToolPayload.Quote]

    private var heading: String {
        let count = quotes.compactMap(\.amount).count
        if count < 2 { return "仅\(count)/3 家有报价，暂不能比较" }
        return "\(count)/3 家同款同规格 · 按标价排序"
    }

    var body: some View {
        let sorted = quotes.sorted { ($0.amount ?? .greatestFiniteMagnitude) < ($1.amount ?? .greatestFiniteMagnitude) }
        let amounts = sorted.compactMap(\.amount)
        VStack(alignment: .leading, spacing: 10) {
            Text(heading).font(.headline).accessibilityIdentifier("shoppingReceiptSummary")
            ForEach(sorted, id: \.source) { quote in
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text(quote.source).fontWeight(.semibold)
                    Spacer()
                    if let price = quote.amount, let minimum = amounts.first {
                        if amounts.count >= 2 {
                            Text(price == minimum ? "最低" : "+¥" + money(price - minimum)).font(.caption)
                        }
                        Text("¥" + money(price)).monospacedDigit().bold().foregroundStyle(AssistantTheme.accent)
                    } else {
                        Text(quote.note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let offer = quote.offer {
                    Text(verbatim: [offer.title, offer.spec].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                    if !offer.terms.isEmpty { Text(verbatim: offer.terms).font(.footnote) }
                    if !offer.evidence.isEmpty {
                        Text(verbatim: "截图原文  " + offer.evidence).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text("仅核对截图可见标价，运费和优惠以结算页为准。").font(.caption).foregroundStyle(.secondary)
        }
        .font(.subheadline)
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
    let chosenModel: AssistantModel?
    let recordQuotes: ([DeviceToolPayload.Quote]) -> Void
    let finish: (DeviceResult.Status, String) -> Void

    @EnvironmentObject private var service: AnalysisServiceSettings
    @Environment(\.scenePhase) private var phase
    @AppStorage("shopping.authorized.ticket.v1") private var approvedAccount = ""
    @AppStorage("shopping.shortcut.confirmed") private var ready = false
    @State private var optIn = false
    @State private var waiting = false
    @State private var failure: String?
    @State private var showSetup = false

    var body: some View {
        Text(product).font(.body).fixedSize(horizontal: false, vertical: true)
            .task { startIfAuthorized() }
        if chosenModel == nil {
            Text("当前服务暂不支持所选模型截图比价，请先更新服务或切换到可用的模型。").font(.footnote)
        } else if let returned = comparison, let handoff = AssistantInbox.shared.shopping,
           returned.product == product, handoff.matches(returned, scope: scope) {
            ShoppingReview(product: product, images: returned.screenshots, model: chosenModel) { quotes in
                guard comparison?.id == returned.id,
                      AssistantInbox.shared.shopping?.matches(returned, scope: scope) == true else { return }
                submit(quotes, verified: handoff.verified)
            }.id(returned.id)
            Button("重新截取三家") { launch() }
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
            Text("将在淘宝、京东、拼多多搜索并截屏。三张图先一起预览，确认后才会上传。")
                .font(.footnote).foregroundStyle(.secondary)
            if let failure { Text(failure).foregroundStyle(.secondary).font(.footnote) }
            if !ready || showSetup { ShoppingInstaller() }
            else { Button("重新添加快捷指令") { showSetup = true }.font(.footnote) }
            if approvedAccount == service.shoppingAccount {
                ShoppingAutoRunToggle()
            } else {
                Toggle("以后自动查三家", isOn: $optIn)
                    .accessibilityIdentifier("shoppingOptIn")
                Text("只授权自动搜索和截屏。每次发图仍需单独确认，可在助手首页关闭自动查价。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button(failure == nil ? "查三家并预览" : "重新查询") { launch() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("deviceStartShopping")
#if DEBUG && targetEnvironment(simulator) && TIMEWEAVE_AGENT_INTEGRATION
            // Explicit loopback fixture only. Exercise the actual receipt delivery
            // and UI with synthetic evidence, without granting automatic launch.
            if ProcessInfo.processInfo.arguments.contains("--reset-ledger-for-ui-testing"),
               ProcessInfo.processInfo.arguments.contains("--test-agent-loop") {
                Button("模拟三张截图") {
                    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 250))
                    var request = ShoppingRequest(product: product, scanned: true)
                    for shop in ShoppingRequest.platforms {
                        request.screenshots[shop] = renderer.jpegData(withCompressionQuality: 0.8) { _ in
                            (shop + "  " + product + " ¥21.9" as NSString).draw(at: CGPoint(x: 5, y: 60), withAttributes: [.foregroundColor: UIColor.black])
                        }
                    }
                    AssistantInbox.shared.beginShopping(scope: scope, product: product)
                    let ticket = AssistantInbox.shared.claimShoppingTicket(product: product)
                    AssistantInbox.shared.offer(request, ticket: ticket)
                }.accessibilityIdentifier("testShoppingScreens")
            }
#endif
        }
        Button("跳过本次查价") {
            comparison = nil
            AssistantInbox.shared.endShopping(scope: scope)
            finish(.declined, "用户跳过本次查询，没有获得三家可核实的报价。请勿自动重试。")
        }
    }

    private func startIfAuthorized() {
        let scope = service.remoteAddress + "#" + (service.accountID ?? "remote") + "#" + String(service.revision)
        guard chosenModel != nil, DeviceUserInput.shared.consume(id: turn.messageID, question: turn.question, scope: scope),
              ready, approvedAccount == service.shoppingAccount, phase == .active,
              UIApplication.shared.applicationState == .active, !Task.isCancelled,
              !waiting, comparison == nil, turn.steeredInputs.isEmpty, turn.deviceSteps.isEmpty,
              ShoppingHandoff.permitsAutomaticLaunch(question: turn.question, product: product)
        else { return }
        launch()
    }

    private func revoke() {
        if approvedAccount == service.shoppingAccount { approvedAccount = "" }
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

    private func launch() {
        guard let url = ShoppingRequest.shortcutURL(product) else { return }
        comparison = nil
        waiting = true
        failure = nil
        AssistantInbox.shared.beginShopping(scope: scope, product: product)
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
