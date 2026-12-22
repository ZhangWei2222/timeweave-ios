import SwiftUI

enum ChatDestination: String, Identifiable {
    case history, plugins, memories, settings
    var id: String { rawValue }
}

struct ChatSidebar: View {
    @ObservedObject var model: AIChatViewModel
    @EnvironmentObject private var reviews: DailyReviewCenter
    let dismiss: () -> Void
    let navigate: (ChatDestination) -> Void
    @State private var query = ""
    @State private var searchResults: [ConversationSummary]?
    @State private var renaming: ConversationSummary?
    @State private var name = ""
    @State private var deleting: ConversationSummary?
    @State private var failure: String?
    @State private var editing = false
    @FocusState private var focused: Bool

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sections: [ChatSection] {
        ChatSection.grouped(term.isEmpty ? model.conversations : searchResults ?? [])
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("对话").font(.title2.bold())
                Spacer()
                Button(action: dismiss) { Label("关闭", systemImage: "xmark.circle.fill").labelStyle(.iconOnly) }
                    .foregroundStyle(.secondary).font(.title2)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            if model.mode == .chat {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField(model.supportsManagement ? "搜索标题和聊天内容" : "搜索标题", text: $query)
                        .focused($focused).accessibilityIdentifier("chatSearch")
                    if !query.isEmpty {
                        Button { query = "" } label: { Label("清空", systemImage: "xmark.circle.fill").labelStyle(.iconOnly) }
                    }
                }
                .padding(10).background(Palette.background, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 14).padding(.bottom, 8)
                .onChange(of: term) { _ in searchResults = nil; failure = nil }
                .task(id: term) { await search() }
            }
            List {
                if !term.isEmpty && searchResults == nil && failure == nil {
                    ProgressView()
                } else if !term.isEmpty && sections.isEmpty && failure == nil {
                    Text("没有匹配的对话").foregroundStyle(.secondary)
                }
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
                ForEach(sections) { section in
                    Section(section.title) {
                        ForEach(section.items) { item in
                            row(item).listRowSeparator(.hidden)
                        }
                    }
                }
                Section {
                    Button { navigate(.history) } label: {
                        HStack {
                            Label("复盘历史", systemImage: "clock.arrow.circlepath")
                            Spacer()
                            if reviews.unreadCount > 0 {
                                Text("\(reviews.unreadCount)").font(.caption.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 7).padding(.vertical, 2).background(Palette.accent, in: Capsule())
                            }
                        }
                    }
                    Button { navigate(.plugins) } label: { Label("插件", systemImage: "puzzlepiece.extension") }
                        .accessibilityIdentifier("sidebarPlugins")
                    if model.supportsMemories {
                        Button { navigate(.memories) } label: { Label("AI 对我的了解", systemImage: "brain.head.profile") }
                            .accessibilityIdentifier("analysisMemories")
                    }
                    Button { navigate(.settings) } label: { Label("服务设置", systemImage: "gearshape") }
                        .accessibilityIdentifier("analysisServiceSettings")
                }
            }
            .listStyle(.plain).scrollDismissesKeyboard(.immediately)
            .disabled(editing)
            if model.mode == .chat {
                Button {
                    dismiss()
                    Task { await model.newConversation() }
                } label: {
                    Label("新对话", systemImage: "square.and.pencil").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent).padding(14).disabled(editing)
            }
        }
        .background(Palette.card)
        .alert("重命名对话", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("对话标题", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if let item = renaming {
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    change { try await model.updateConversation(id: item.id, title: title) }
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.unicodeScalars.count > 60)
        } message: { Text("最多 60 个字符") }
        .confirmationDialog("删除这段对话？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { item in
            Button("删除对话", role: .destructive) {
                change {
                    try await model.deleteConversation(id: item.id)
                    if item.reviewDate != nil { reviews.didDelete(item.id) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text(item.reviewDate == nil ? "「\(item.title)」将永久删除，保留已确认的长期记忆。" : "对应的每日复盘和所有追问都会永久删除。")
        }
    }

    private func row(_ item: ConversationSummary) -> some View {
        HStack(spacing: 4) {
            Button {
                focused = false
                dismiss()
                if item.id != model.currentConversation?.id {
                    Task { await model.selectConversation(id: item.id) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: item.reviewDate == nil ? "bubble.left" : "moon.stars").foregroundStyle(.secondary)
                    Text(item.title).lineLimit(2)
                    Spacer(minLength: 2)
                    if model.currentConversation?.id == item.id { Image(systemName: "checkmark").foregroundStyle(Palette.accent) }
                }.frame(minHeight: 38).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu { actions(item) } label: {
                Label("管理对话", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 34, height: 40)
            }.buttonStyle(.borderless)
        }
        .contextMenu { actions(item) }
        .listRowBackground(model.currentConversation?.id == item.id ? Palette.accent.opacity(0.10) : Color.clear)
    }

    @ViewBuilder private func actions(_ item: ConversationSummary) -> some View {
        if model.supportsManagement {
            let pinned = item.pinned == true
            Button { change { try await model.updateConversation(id: item.id, pinned: !pinned) } } label: {
                Label(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin")
            }
            Button { name = item.title; renaming = item } label: { Label("重命名", systemImage: "pencil") }
        }
        Button(role: .destructive) { deleting = item } label: { Label("删除", systemImage: "trash") }
    }

    private func change(_ operation: @escaping @MainActor () async throws -> Void) {
        editing = true
        failure = nil
        Task {
            defer { editing = false }
            do {
                try await operation()
                query = ""
            } catch { failure = error.localizedDescription }
        }
    }

    private func search() async {
        let keyword = term
        guard !keyword.isEmpty else { return }
        guard keyword.unicodeScalars.count <= 200 else { failure = "搜索内容最多 200 个字符"; return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let matches = try await model.search(keyword)
            if !Task.isCancelled && term == keyword { searchResults = matches }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled && term == keyword { failure = error.localizedDescription }
        }
    }
}
