import SwiftUI

extension TimeStore {
    var syncStatus: String {
        if isSyncing { return "正在同步…" }
        if conflict != nil { return "有两份不同的账本" }
        if syncError != nil { return "同步暂停" }
        if hasPendingChanges { return "有修改待上传" }
        if let lastSync { return "已同步 · " + lastSync.formatted(date: .omitted, time: .shortened) }
        return "等待同步"
    }
}

struct AccountView: View {
    @EnvironmentObject private var service: AnalysisServiceSettings
    @EnvironmentObject private var store: TimeStore
    @State private var username = ""
    @State private var password = ""
    @State private var registering = false
    @State private var showingSettings = false
    @State private var working = false
    @State private var canLeaveOffline = false
    @State private var error: String?
    @State private var confirmation: Action?

    private enum Action: String, Identifiable {
        case leaveOffline = "仅退出这台设备？"
        case signOut = "退出当前账号？"
        case useLocal = "用本机账本覆盖云端？"
        case useRemote = "用云端账本覆盖本机？"
        case importHistory = "将本机账本移入这个账号？"
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            if service.accountID != nil {
                Section {
                    Label(service.username ?? "原配对账号", systemImage: "person.crop.circle.fill")
                        .font(.title3.weight(.semibold))
                    Text(service.remoteAddress).font(.footnote).foregroundStyle(.secondary)
                }
                syncSection
                if store.canImportLocal {
                    Section {
                        Button("导入本机账本") { confirmation = .importHistory }
                            .disabled(store.lastSync == nil || store.isSyncing || store.syncError != nil)
                    } footer: {
                        Text("检测到未归属账号的本机数据。确认后，分类、历史记录和备注将移入当前空白账号并上传。")
                    }
                }
                if let name = service.username, store.syncError != nil {
                    Section("重新登录") {
                        passwordField
                        Button("重新登录") { authenticate(name, register: false) }.disabled(password.isEmpty)
                    }
                }
                Section {
                    Button("退出登录", role: .destructive) { confirmation = .signOut }
                    if canLeaveOffline {
                        Button("仅退出这台设备", role: .destructive) { confirmation = .leaveOffline }
                    }
                } footer: {
                    Text("退出后将显示未归属账号的本机账本。已配对设备保留原配对凭证。服务器上的每日复盘将继续执行，停用请前往插件。")
                }
            } else {
                signInSection
                Section {
                    Button { showingSettings = true } label: {
                        Label("服务设置与扫码配对", systemImage: "qrcode.viewfinder")
                    }
                    Button("使用原配对账号同步") {
                        perform { try await service.usePairedAccount() }
                    }
                } header: { Text("已配对设备") } footer: {
                    Text("原配对账号由同一服务的已配对设备共用。个人账号独立保存时间记录、对话和记忆。")
                }
            }
            if working { ProgressView("正在处理…") }
        }
        .navigationTitle("账号与同步")
        .disabled(working)
        .sheet(isPresented: $showingSettings) { AnalysisServiceSettingsView(service: service) }
        .alert("操作未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
        .confirmationDialog(confirmation?.rawValue ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { action in
            switch action {
            case .signOut:
                Button("退出登录", role: .destructive) {
                    perform {
                        do { try await service.signOut() }
                        catch { canLeaveOffline = true; throw error }
                    }
                }
            case .leaveOffline:
                Button("仅退出这台设备", role: .destructive) { perform { try service.signOutLocally() } }
            case .importHistory:
                Button("移入并上传") { perform { try store.importLocalLedger() } }
            case .useLocal, .useRemote:
                Button("确认覆盖", role: .destructive) {
                    perform { try store.resolveConflict(useRemote: action == .useRemote) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { action in
            switch action {
            case .leaveOffline: Text("远端会话无法撤销，将在到期后失效。未上传的数据保留在本机，重新登录同一账号即可继续同步。")
            case .signOut: Text(store.hasPendingChanges ? "未上传的修改保留在这台设备上。重新登录同一账号后才能继续同步。" : "该账号的云端数据将保留。")
            case .importHistory: Text("目标账号为「\(service.username ?? "原配对账号")」。导入后，退出账号将无法在本机账本中看到这些记录。")
            case .useRemote, .useLocal: Text("只保留所选的整份账本，另一份账本的独有修改将丢失。")
            }
        }
    }

    private var signInSection: some View {
        Section {
            Picker("账号操作", selection: $registering) {
                Text("登录").tag(false)
                Text("注册").tag(true)
            }.pickerStyle(.segmented)
            TextField("用户名", text: $username)
                .textContentType(.username).textInputAutocapitalization(.never)
                .autocorrectionDisabled().accessibilityIdentifier("accountUsername")
            passwordField
            Button(registering ? "注册并登录" : "登录并同步") { authenticate(username, register: registering) }
                .disabled(username.isEmpty || password.isEmpty)
                .accessibilityIdentifier("submitAccount")
        } header: { Text("个人账号") } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if registering {
                    Text("首次注册需先配对。用户名为 3–32 位英文字母、数字、下划线或短横线，密码为 10–128 个字符。")
                }
                Text("登录后，分类、记录及备注自动同步至 \(service.remoteAddress)。现有本机数据需另行确认导入。时间分析会发送所选时段的明细与完整备注。通用助手不自动附带账本。")
            }
        }
    }

    private var passwordField: some View {
        SecureField("密码", text: $password)
            .textContentType(registering ? .newPassword : .password)
            .privacySensitive().accessibilityIdentifier("accountPassword")
    }

    private var syncSection: some View {
        Section {
            Label(store.syncStatus, systemImage: store.syncError == nil ? "icloud" : "exclamationmark.icloud")
            if let error = store.syncError { Text(error).foregroundStyle(.red).font(.footnote) }
            if let remote = store.conflict?.ledger {
                Text("本机 \(store.ledger.entries.count) 条记录，云端 \(remote.entries.count) 条记录。两个版本都有修改，已暂停自动覆盖。")
                Button("保留本机版本") { confirmation = .useLocal }
                Button("保留云端版本") { confirmation = .useRemote }
            }
            Button("立即同步") { Task { await store.synchronize() } }.disabled(store.isSyncing)
        } header: { Text("云端账本") } footer: {
            Text("自动同步分类、时间记录及备注。正在进行的计时只保存在当前设备。时间分析会发送所选时段的明细和完整备注，通用助手仅提交本轮输入。每日复盘是否包含备注可在插件中设置。")
        }
    }

    private func authenticate(_ name: String, register: Bool) {
        let secret = password
        password = ""
        perform {
            try await service.signIn(username: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                     password: secret, register: register)
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}
