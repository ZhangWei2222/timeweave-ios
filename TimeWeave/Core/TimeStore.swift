import Combine
import CryptoKit
import Foundation

struct LedgerScope: Hashable, Codable {
    let origin: String
    let accountID: String

    var cacheName: String {
        let key = Data((origin + "\n" + accountID).utf8)
        return SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined() + ".json"
    }
}

private extension TimeLedger {
    var withoutTimer: TimeLedger {
        var copy = self
        copy.activeTimerStart = nil
        return copy
    }
}

@MainActor
final class TimeStore: ObservableObject {
    // Store the revision and unsent edits in the same atomic write as the ledger.
    private struct Cache: Codable {
        let scope: LedgerScope
        let ledger: TimeLedger
        let revision: Int
        let pending: Bool
    }

    @Published private(set) var ledger = TimeLedger()
    @Published private(set) var loadError: String?
    @Published private(set) var syncError: String?
    @Published private(set) var isSyncing = false
    @Published private(set) var hasPendingChanges = false
    @Published private(set) var conflict: RemoteLedger?
    @Published private(set) var lastSync: Date?
    private(set) var revision = 0
    let scope: LedgerScope?
    private let local: LedgerFile
    private let sessionIsCurrent: @MainActor () -> Bool
    private let clientProvider: @MainActor () throws -> any LedgerServing
    private var scheduledSync: Task<Void, Never>?

    init(directory: URL, scope: LedgerScope? = nil,
         sessionIsCurrent: @escaping @MainActor () -> Bool = { true },
         clientProvider: @escaping @MainActor () throws -> any LedgerServing = { throw LedgerError("请先登录。") }) {
        local = LedgerFile(url: directory.appendingPathComponent("ledger.json"))
        self.scope = scope
        self.sessionIsCurrent = sessionIsCurrent
        self.clientProvider = clientProvider
        reload()
    }

    convenience init(service: AnalysisServiceSettings) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let scope = service.ledgerScope
#if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--reset-ledger-for-ui-testing") {
            self.init(directory: base.appendingPathComponent("TimeWeaveUITests/" + UUID().uuidString))
            if args.contains("--seed-many-categories-for-ui-testing") {
                for index in 1...36 {
                    ledger.categories.append(TimeCategory(name: "测试分类 \(index)", color: .blue))
                }
            }
            return
        }
#endif
        let generation = service.revision
        self.init(directory: base.appendingPathComponent("TimeWeave"), scope: scope, sessionIsCurrent: {
            scope == service.ledgerScope && (scope == nil || generation == service.revision)
        }) { try service.makeClient() }
    }

    private func cacheURL(_ scope: LedgerScope) -> URL {
        local.url.deletingLastPathComponent().appendingPathComponent("accounts").appendingPathComponent(scope.cacheName)
    }

    func reload() {
        do {
            if let scope {
                let url = cacheURL(scope)
                if FileManager.default.fileExists(atPath: url.path) {
                    let cache = try JSONDecoder().decode(Cache.self, from: Data(contentsOf: url))
                    guard cache.scope == scope, cache.revision >= 0 else { throw LedgerError("账号缓存不匹配。") }
                    try cache.ledger.validate()
                    ledger = cache.ledger
                    revision = cache.revision
                    hasPendingChanges = cache.pending
                }
            } else {
                ledger = try local.load()
            }
            loadError = nil
        } catch {
            loadError = "无法读取本地数据。原文件已保留，不会被覆盖。\n\(error.localizedDescription)"
        }
    }

    private func persist(_ next: TimeLedger, revision: Int, pending: Bool) throws {
        guard sessionIsCurrent() else { throw CancellationError() }
        guard loadError == nil else { throw LedgerError("请先重试读取本地数据。") }
        if let scope {
            try next.validate()
            let cache = Cache(scope: scope, ledger: next, revision: revision, pending: pending)
            let url = cacheURL(scope)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(cache).write(to: url, options: .atomic)
        } else {
            try local.save(next)
        }
        ledger = next
        self.revision = revision
        hasPendingChanges = pending
    }

    private func update<Result>(_ action: (inout TimeLedger) throws -> Result) throws -> Result {
        var next = ledger
        let result = try action(&next)
        let changed = scope != nil && next.withoutTimer != ledger.withoutTimer
        do { try persist(next, revision: revision, pending: hasPendingChanges || changed) }
        catch { throw LedgerError("保存失败，修改尚未生效，请重试。\n\(error.localizedDescription)") }
        if changed { scheduleSync() }
        return result
    }

    var canImportLocal: Bool {
        scope != nil && revision == 0 && !hasPendingChanges && conflict == nil &&
            FileManager.default.fileExists(atPath: local.url.path)
    }

    func importLocalLedger() throws {
        guard canImportLocal, let scope, !isSyncing, lastSync != nil, syncError == nil else {
            throw LedgerError("请先同步并确认账号账本为空。")
        }
        let history = try local.load()
        guard history.activeTimerStart == nil, ledger.activeTimerStart == nil else {
            throw LedgerError("请先结束正在进行的计时。")
        }
        try persist(history, revision: 0, pending: true)
        // Archive the guest original under this account only after its cache is durable.
        let archive = cacheURL(scope).deletingPathExtension().appendingPathExtension("imported.json")
        do { try FileManager.default.moveItem(at: local.url, to: archive) }
        catch { syncError = "已导入，但未能归档本机原文件。请勿重复导入。" }
        scheduleSync()
    }

    private func scheduleSync(delay: UInt64 = 500_000_000) {
        guard scope != nil, conflict == nil else { return }
        scheduledSync?.cancel()
        scheduledSync = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            self?.scheduledSync = nil
            await self?.synchronize()
        }
    }

    func synchronize() async {
        guard let scope, !isSyncing, loadError == nil, sessionIsCurrent() else { return }
        scheduledSync?.cancel()
        scheduledSync = nil
        isSyncing = true
        syncError = nil
        defer { isSyncing = false }
        do {
            let client = try clientProvider()
            let remote = try await client.fetchLedger()
            try Task.checkCancellation()
            guard sessionIsCurrent() else { return }
            guard remote.accountID == scope.accountID else { throw LedgerError("远端账号不匹配，已停止同步。") }
            guard remote.revision >= revision else { throw LedgerError("云端版本早于本机上次同步的版本，已暂停同步。") }
            if let data = remote.ledger, data == ledger.withoutTimer {
                // Also acknowledges a PUT that succeeded but lost its response.
                if hasPendingChanges || revision != remote.revision {
                    try persist(ledger, revision: remote.revision, pending: false)
                }
            } else if remote.revision > revision {
                guard !hasPendingChanges else {
                    conflict = remote
                    return
                }
                try adopt(remote)
            } else if hasPendingChanges {
                let sent = ledger.withoutTimer
                let updated = try await client.uploadLedger(sent, accountID: scope.accountID, baseRevision: revision)
                try Task.checkCancellation()
                try persist(ledger, revision: updated, pending: ledger.withoutTimer != sent)
                if hasPendingChanges { scheduleSync() }
            }
            conflict = nil
            lastSync = Date()
        } catch is CancellationError {
            return
        } catch {
            guard sessionIsCurrent() else { return }
            switch error {
            case AgentClientError.transport: syncError = "暂时无法连接云端，记录已保存在本机，会自动重试。"
            case AgentClientError.invalidResponse: syncError = "无法识别云端账本，请检查服务版本。"
            default: syncError = error.localizedDescription
            }
            if case AgentClientError.server("ledger_conflict", _, _, _) = error {
                scheduleSync()
            } else if (error as? AgentClientError)?.retryable == true {
                scheduleSync(delay: 30_000_000_000)
            }
        }
    }

    private func adopt(_ remote: RemoteLedger) throws {
        guard var next = remote.ledger else { throw LedgerError("远端账本为空，已保留本机记录。") }
        next.activeTimerStart = ledger.activeTimerStart
        try persist(next, revision: remote.revision, pending: false)
    }

    func resolveConflict(useRemote: Bool) throws {
        guard let conflict, !isSyncing else { throw LedgerError("请先检查云端版本。") }
        if useRemote {
            try adopt(conflict)
            lastSync = Date()
        } else {
            try persist(ledger, revision: conflict.revision, pending: true)
        }
        self.conflict = nil
        syncError = nil
        if !useRemote { scheduleSync() }
    }

    func requireUnchanged(_ original: TimeEntry?) throws {
        if let original, !ledger.entries.contains(original) {
            throw LedgerError("这条记录已在其他设备更改或删除，请重新打开后再编辑。")
        }
    }

    func requireUnchanged(_ original: TimeCategory?) throws {
        if let original, !ledger.categories.contains(original) {
            throw LedgerError("该分类已在其他设备更改或删除，请重新打开后再编辑。")
        }
    }

    func save(_ entry: TimeEntry) throws { try update { try $0.saveEntry(entry) } }
    func deleteEntry(_ id: UUID) throws { try update { $0.deleteEntry(id) } }
    func save(_ category: TimeCategory) throws { try update { try $0.saveCategory(category) } }
    func deleteCategory(_ id: UUID, replacement: UUID?) throws {
        try update { try $0.deleteCategory(id, replacement: replacement) }
    }
    func startTimer(at date: Date = Date()) throws {
        try update { try $0.startTimer(at: date) }
    }
    func stopTimer(at date: Date = Date()) throws -> DateInterval {
        try update { try $0.stopTimer(at: date) }
    }
    func cancelTimer() throws { try update { $0.cancelTimer() } }
    func category(_ id: UUID) -> TimeCategory? { ledger.categories.first { $0.id == id } }
}

extension AnalysisServiceSettings {
    var ledgerScope: LedgerScope? {
        accountID.map { LedgerScope(origin: remoteAddress, accountID: $0) }
    }
}
