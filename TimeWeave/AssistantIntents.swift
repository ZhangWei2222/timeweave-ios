import AppIntents
import Combine
import Foundation
import UniformTypeIdentifiers

/// Foreground intents deliver drafts to the app process. Only explicit, matched
/// requests can return checked price fields to the initiating assistant task.
@MainActor
final class AssistantInbox: ObservableObject {
    enum Content {
        case text(String)
        case page(PageScan)
        case comparison(ShoppingRequest)
    }

    struct Draft: Identifiable {
        let id = UUID()
        let content: Content
    }

    static let shared = AssistantInbox()
    @Published private(set) var pending: Draft?
    private(set) var shopping: ShoppingHandoff?
    private(set) var generation = UUID()

    func beginShopping(scope: String, product: String, reviewMissing: Bool = false) {
        shopping = ShoppingHandoff(scope: scope, product: product, startedAt: Date(), reviewMissing: reviewMissing)
    }

    func endShopping(scope: String) {
        if shopping?.scope == scope { shopping = nil }
    }

    func resetForServiceChange() {
        generation = UUID()
        pending = nil
        shopping = nil
        DeviceUserInput.shared.clear()
    }

    func claimShoppingTicket(product: String) -> String? {
        shopping?.claim(product: product)
    }

    func take() -> Content? {
        defer { pending = nil }
        return pending?.content
    }

    func offer(_ text: String) {
        pending = Draft(content: .text(text))
    }

    func offer(_ page: PageScan) {
        pending = Draft(content: .page(page))
    }

    func offer(_ comparison: ShoppingRequest, ticket: String?) {
        shopping?.receive(comparison, echo: ticket)
        // Never show a previous account's late, ticketed response as a fresh
        // local comparison. Legacy and standalone shortcuts have no ticket.
        if let ticket, !ticket.isEmpty, ticket != "-", shopping?.received != comparison.id { return }
        pending = Draft(content: .comparison(comparison))
    }
}

struct AskAssistantTextIntent: AppIntent {
    static let title: LocalizedStringResource = "把文字交给助手"
    static let description = IntentDescription("打开助手并填入可编辑的文字，确认后才能发送。")
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "文字", inputConnectionBehavior: .connectToPreviousIntentResult)
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult {
        AssistantInbox.shared.offer(try AssistantImport.draft(text))
        return .result()
    }
}

struct AskAssistantScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "问屏幕"
    static let description = IntentDescription("接收快捷指令的截图或共享的图片，在本机识别文字并填入助手草稿。")
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "截图或图片", supportedTypeIdentifiers: ["public.image"], inputConnectionBehavior: .connectToPreviousIntentResult)
    var screenshot: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult {
        let generation = AssistantInbox.shared.generation
        let page = try await PageReader.scan(data: screenshot.data)
        try Task.checkCancellation()
        guard generation == AssistantInbox.shared.generation else { throw CancellationError() }
        AssistantInbox.shared.offer(page)
        return .result()
    }
}

/// A read-only building block for any shortcut with an authorized screenshot.
/// Do not return page text to other actions or open the host application.
struct InspectPageIntent: AppIntent {
    static let title: LocalizedStringResource = "检查页面是否需要补截"
    static let description = IntentDescription("本机检查页面。retry 表示可补截一次，keep 保留当前图，stop 停止处理。")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "页面截图", supportedTypeIdentifiers: ["public.image"]) var image: IntentFile
    @Parameter(title: "第几次截屏", default: 1) var attempt: Int

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard (1...2).contains(attempt) else { return .result(value: "stop") }
        let page = try await PageReader.scan(data: image.data, includePreview: false)
        try Task.checkCancellation()
        return .result(value: page.observation.captureDecision(attempt: attempt).rawValue)
    }
}

/// The generated shortcut requests a correlation token before switching apps.
/// It never includes that token in a shopping URL or returns it to the server.
struct ShoppingTicketIntent: AppIntent {
    static let title: LocalizedStringResource = "关联当前比价任务"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "商品和规格") var query: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: AssistantInbox.shared.claimShoppingTicket(product: query) ?? "-")
    }
}

/// Shortcuts stays on the currently selected shop. Only a retry/keep decision
/// leaves this action, never an image, a price or recognized page content.
struct InspectShoppingPageIntent: AppIntent {
    static let title: LocalizedStringResource = "检查是否需要重新识别商品页"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "商品和规格") var query: String
    @Parameter(title: "平台") var source: String
    @Parameter(title: "搜索页", supportedTypeIdentifiers: ["public.image"]) var image: IntentFile

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let product = ShoppingRequest.normalized(query),
              ShoppingRequest.platforms.contains(source) else { return .result(value: "keep") }
        try Task.checkCancellation()
        let result = try? await CompareShoppingScreensIntent.recognize(product, source, image.data)
        try Task.checkCancellation()
        return .result(value: (result?.shouldRetryCapture ?? true) ? "retry" : "keep")
    }
}

struct CompareShoppingScreensIntent: AppIntent {
    static let title: LocalizedStringResource = "比较三家商品截图"
    static let description = IntentDescription("本机识别淘宝、京东和拼多多三张搜索结果中的同款报价，打开时序核对。")
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "商品和规格") var query: String
    @Parameter(title: "本机任务标记") var ticket: String?
    @Parameter(title: "淘宝", supportedTypeIdentifiers: ["public.image"]) var taobao: IntentFile
    @Parameter(title: "京东", supportedTypeIdentifiers: ["public.image"]) var jd: IntentFile
    @Parameter(title: "拼多多", supportedTypeIdentifiers: ["public.image"]) var pdd: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let product = ShoppingRequest.normalized(query) else {
            throw LedgerError("请输入 1 到 80 字的商品名和规格。")
        }
        let generation = AssistantInbox.shared.generation
        var request = ShoppingRequest(product: product, offers: [], scanned: true)
        for (shop, file) in zip(ShoppingRequest.platforms, [taobao, jd, pdd]) {
            try Task.checkCancellation()
            do {
                let quote = try await Self.recognize(product, shop, file.data)
                request.offers.append(quote)
                if quote.shouldRetryCapture,
                   AssistantInbox.shared.shopping?.permitsReview(product: product, echo: ticket) == true,
                   let scan = try? await PageReader.scan(data: file.data), scan.jpeg != nil {
                    request.reviewScans[shop] = scan
                }
            } catch {
                request.offers.append(AssistantQuote(source: shop, terms: "图片读取失败，请重新搜索。"))
            }
        }
        try Task.checkCancellation()
        guard generation == AssistantInbox.shared.generation else { throw CancellationError() }
        AssistantInbox.shared.offer(request, ticket: ticket)
        return .result()
    }

    @concurrent
    fileprivate static func recognize(_ product: String, _ shop: String, _ data: Data) async throws -> AssistantQuote {
        try ShoppingVision.quote(query: product, source: shop, data: data)
    }
}

struct AssistantShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskAssistantTextIntent(),
                    phrases: ["问一下\(.applicationName)", "用\(.applicationName)起草问题"],
                    shortTitle: "问助手", systemImageName: "text.bubble")
    }
}
