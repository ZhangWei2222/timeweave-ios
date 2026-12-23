import AppIntents
import Combine
import Foundation
import UniformTypeIdentifiers

/// Foreground intents deliver a draft to the app process only. Nothing enters shared defaults,
/// the clipboard or an assistant conversation automatically.
@MainActor
final class AssistantInbox: ObservableObject {
    struct Draft: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }

    static let shared = AssistantInbox()
    @Published private(set) var pending: Draft?

    func take() -> String? {
        defer { pending = nil }
        return pending?.text
    }

    func offer(_ text: String) {
        pending = Draft(text: text)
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
        let text = try await AssistantReader.image(screenshot.data)
        try Task.checkCancellation()
        AssistantInbox.shared.offer(try AssistantImport.photos([text]))
        return .result()
    }
}

struct AssistantShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskAssistantTextIntent(),
                    phrases: ["问一下\(.applicationName)", "用\(.applicationName)起草问题"],
                    shortTitle: "问助手", systemImageName: "text.bubble")
    }
}
