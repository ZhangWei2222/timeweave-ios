import PhotosUI
import SwiftUI

/// One selected page or one capture belonging to an existing task. Approving
/// its upload and adopting the result are separate, account-scoped actions.
struct PageReview: View {
    static let draftPrefix = "【页面内容 · 外部资料】\n"
    static let draftAction = "加入草稿"

    let goal: String
    let client: AgentClient?
    var confirmation = "确认提交文字"
    var fixedScan: PageScan? = nil
    var validate: ((PageObservation) -> String?)? = nil
    let onAccept: (PageObservation) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var service: AnalysisServiceSettings
    @State private var revision: Int?
    @State private var selection: PhotosPickerItem?
    @State private var scan: PageScan?
    @State private var preview: UIImage?
    @State private var enlarged = false
    @State private var reviewing = false
    @State private var remote: PageObservation?
    @State private var candidate: String?
    @State private var showingRemote = false
    @State private var confirmedGoal = false
    @State private var localText = ""
    @State private var remoteText = ""
    @State private var issue: String?
    @State private var uploadPrompt = false
    @State private var work: Task<Void, Never>?

    private var draft: Bool { confirmation == Self.draftAction }
    private var limit: Int { draft ? AssistantImport.maxScalars - Self.draftPrefix.unicodeScalars.count : 2_000 }
    private var result: PageObservation? { showingRemote ? remote : scan?.observation }
    private var text: String { (showingRemote ? remoteText : localText).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var textIssue: String? {
        guard let result, result.state == .ready || result.state == .unknown,
              !result.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fixedScan == nil ? "未识别到文字，请重新选择截图。" : "未识别到可提交的文字。"
        }
        if text.isEmpty { return "核对后的文字不能为空。" }
        if text.unicodeScalars.count > limit { return "字数超出限制，请删减后再继续。" }
        if text.utf8.contains(0) { return "文字中含有无效字符，请删除后重试。" }
        if PageObservation.sensitive(text) { return "文字中可能含有敏感信息，请先删除。" }
        return nil
    }
    private var canAccept: Bool {
        guard revision == service.revision, work == nil else { return false }
        if validate != nil { return remote != nil && candidate != nil }
        return textIssue == nil
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: goal).font(.headline)
                    if fixedScan == nil {
                        PhotosPicker(selection: $selection, matching: .images) { [hasScan = scan != nil] in
                            Label(hasScan ? "重新选择截图" : "选择一张页面截图", systemImage: "photo")
                        }
                        .accessibilityIdentifier("pageChooseImage")
                        .disabled(work != nil)
                    }
                } footer: {
                    if fixedScan == nil {
                        Text("先在本机识别。请选择已遮挡私人信息的截图，避免包含密码、验证码或支付信息。")
                    } else {
                        Text("仅复核本次任务的这一张截图。如有私人信息，请取消并保留原结果。")
                    }
                }
                if let scan {
                    if let preview {
                        Section {
                            Button { enlarged.toggle() } label: {
                                Image(uiImage: preview)
                                    .resizable().scaledToFit()
                                    .frame(maxWidth: .infinity, maxHeight: enlarged ? nil : 245)
                                    .overlay(alignment: .bottomTrailing) {
                                        Image(systemName: enlarged ? "minus.magnifyingglass" : "plus.magnifyingglass")
                                            .padding(6).background(.regularMaterial, in: Circle())
                                    }
                                    .privacySensitive()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(enlarged ? "缩小压缩图片预览" : "放大压缩图片预览")
                            if scan.observation.canRequestVision, let client, remote == nil {
                                Button { uploadPrompt = true } label: {
                                    Label("用视觉模型复核", systemImage: "eye")
                                }
                                .disabled(work != nil)
                                .accessibilityIdentifier("pageReviewVision")
                                .alert("允许发送这张预览图？", isPresented: $uploadPrompt) {
                                    Button("取消", role: .cancel) {}
                                    Button("仅本次发送") { review(scan, client: client) }
                                } message: {
                                    Text("将上方压缩图和核对目标发送给 \(client.baseURL.host ?? "当前服务") 及其视觉模型提供商。请先检查图片中的个人信息。核对目标为「\(goal)」。")
                                }
                            }
                        } footer: {
                            if client == nil {
                                Text("当前仅使用本机识别。")
                            } else if remote == nil {
                                Text("只有选择「仅本次发送」才会上传预览图。")
                            }
                        }
                    }
                    if scan.attempts > 1 {
                        Label("已在本机重新识别", systemImage: "arrow.clockwise")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if work != nil {
                    HStack {
                        ProgressView()
                        Text(reviewing ? "正在复核页面…" : "正在本机识别…")
                        Spacer()
                        Button("取消") { cancelWork() }.buttonStyle(.borderless)
                    }
                }
                if let issue { Label(issue, systemImage: "exclamationmark.circle").font(.subheadline) }
                if validate != nil {
                    if let candidate {
                        Section("核对候选结果") {
                            Text(verbatim: candidate).privacySensitive().accessibilityIdentifier("pageCandidate")
                        }
                    } else if remote != nil {
                        Text("复核后仍无法核实，已保留原结果。").accessibilityIdentifier("pageUnverified")
                    } else if let scan, preview == nil || !scan.observation.canRequestVision || client == nil {
                        Text("此页暂时无法复核，已保留原结果。")
                    }
                } else if let result {
                    details(result)
                }
                if draft && fixedScan == nil && scan == nil {
                    DisclosureGroup("用快捷指令问屏幕") {
                        Text("在「快捷指令」中新建指令，依次添加「截屏」和「问屏幕」，把截图传入。可将指令绑定到操作按钮。文字会在本机识别，核对后再发送。")
                            .font(.subheadline)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(fixedScan == nil ? "问屏幕" : "复核页面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { cancelWork(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmation) {
                        guard canAccept else { return }
                        if validate != nil {
                            guard let remote else { return }
                            onAccept(remote)
                        } else {
                            guard var approved = result else { return }
                            approved.summary = text
                            approved.goalConfirmed = !draft && confirmedGoal && approved.state == .ready
                            onAccept(approved)
                        }
                        dismiss()
                    }
                    .disabled(!canAccept)
                    .accessibilityIdentifier("pageConfirmText")
                }
            }
        }
        .tint(AssistantTheme.accent)
        .onAppear {
            guard revision == nil else { return }
            revision = service.revision
            if let fixedScan { display(fixedScan) }
        }
        .onChange(of: fixedScan?.id) { _ in cancelWork(); dismiss() }
        .onChange(of: goal) { _ in cancelWork(); dismiss() }
        .onChange(of: text) { _ in confirmedGoal = false }
        .onChange(of: showingRemote) { _ in confirmedGoal = false }
        .onChange(of: scan?.id) { _ in confirmedGoal = false }
        .onChange(of: service.revision) { _ in cancelWork(); dismiss() }
        .onChange(of: selection) { item in
            guard let item else { return }
            selection = nil
            read(item)
        }
        .onDisappear { cancelWork() }
    }

    @ViewBuilder private func details(_ observation: PageObservation) -> some View {
        Section {
            if remote != nil {
                Picker("查看结果", selection: $showingRemote) {
                    Text("本机识别").tag(false)
                    Text("视觉复核").tag(true)
                }.pickerStyle(.segmented)
            }
            switch observation.state {
            case .blocked:
                Label("此页面可能含敏感信息，已停止处理。", systemImage: "lock")
            case .empty:
                Text("页面没有可用信息，请确认截图包含所需结果。")
            case .loading:
                Text("页面尚未加载完成，请稍后重新截屏。")
            case .unknown, .ready:
                if !observation.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if observation.state == .unknown {
                        Text("本次只识别到部分内容，请仔细核对。").font(.footnote)
                    }
                    TextEditor(text: showingRemote ? $remoteText : $localText)
                        .frame(minHeight: 156)
                        .privacySensitive()
                        .accessibilityIdentifier("pageReviewText")
                    Text("\(text.unicodeScalars.count) / \(limit) 字")
                        .font(.caption)
                        .foregroundStyle(text.unicodeScalars.count > limit ? Color.red : AssistantTheme.muted)
                }
                if let textIssue { Text(textIssue).font(.footnote).foregroundStyle(.red) }
                if !draft, observation.state == .ready, textIssue == nil {
                    Toggle("内容已回答本次核对的问题", isOn: $confirmedGoal)
                        .accessibilityIdentifier("pageGoalConfirmed")
                    if !confirmedGoal {
                        Text("未勾选时，仅作为部分信息提交。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("核对并编辑")
        } footer: {
            Text(draft ? "只将核对过的文字加入草稿，稍后自行发送。" : "确认后，只将编辑框中的文字和页面状态提交给当前任务。")
        }
    }

    private func cancelWork() {
        work?.cancel()
        work = nil
        uploadPrompt = false
    }

    private func display(_ page: PageScan) {
        scan = page
        localText = page.observation.summary
        if page.observation.state != .blocked, let jpeg = page.jpeg {
            preview = UIImage(data: jpeg)
        }
    }

    private func read(_ item: PhotosPickerItem) {
        guard fixedScan == nil, revision == service.revision else { return }
        cancelWork()
        enlarged = false
        showingRemote = false
        reviewing = false
        remote = nil
        candidate = nil
        remoteText = ""
        scan = nil
        localText = ""
        preview = nil
        issue = nil
        work = Task { @MainActor in
            defer { if !Task.isCancelled { work = nil } }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw AssistantImport.Issue.unreadableImage }
                try Task.checkCancellation()
                let page = try await PageReader.scan(data: data)
                guard !Task.isCancelled, revision == service.revision else { return }
                display(page)
            } catch {
                guard !Task.isCancelled else { return }
                issue = (error as? AssistantImport.Issue)?.localizedDescription ?? "无法读取这张图片，请重新选择。"
            }
        }
    }

    private func review(_ page: PageScan, client: AgentClient) {
        guard scan?.id == page.id, page.observation.canRequestVision, page.jpeg != nil, work == nil,
              preview != nil, revision == service.revision else { return }
        issue = nil
        reviewing = true
        work = Task { @MainActor in
            defer { if !Task.isCancelled { work = nil } }
            do {
                let capabilities = try await client.capabilities()
                guard !Task.isCancelled, revision == service.revision else { return }
                guard capabilities.pageVision == true else {
                    issue = "当前服务未启用视觉复核，图片未上传。"
                    return
                }
                let check = try await client.reviewPage(goal: goal, scan: page)
                guard !Task.isCancelled, revision == service.revision else { return }
                if let validate {
                    // A task may need structured evidence (e.g. positions) even
                    // when the model's prose is empty. Never substitute edits.
                    remote = check
                    if check.canRequestVision, let message = validate(check),
                       !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        candidate = message
                    }
                    return
                }
                guard check.canRequestVision, !check.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    issue = check.state == .blocked
                        ? "复核提示页面可能含敏感信息，已保留本机结果。请遮挡后重选。"
                        : "视觉模型未能确认页面，已保留本机结果。"
                    return
                }
                remote = check
                remoteText = check.summary
                showingRemote = check.state == .ready || page.observation.state != .ready
            } catch {
                guard !Task.isCancelled else { return }
                issue = "视觉复核失败，已保留本机结果。"
            }
        }
    }
}
