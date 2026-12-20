import XCTest
@testable import TimeWeaveCore

@MainActor
final class AccountLedgerTests: XCTestCase {
    private let alice = LedgerScope(origin: "https://agent.example.com", accountID: "user_alice")
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000.25)

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func entry(in ledger: TimeLedger, note: String) -> TimeEntry {
        TimeEntry(start: start, end: start.addingTimeInterval(3600), note: note, categoryID: ledger.categories[0].id)
    }

    func testChangingAccountOrOriginCannotExposeAnotherAccountsPendingEdits() async throws {
        let root = try directory()
        let server = LedgerServerStub()
        server.offline = true
        let first = TimeStore(directory: root, scope: alice, clientProvider: { server })
        let record = entry(in: first.ledger, note: "私人记录")
        try first.save(record)
        for scope in [
            LedgerScope(origin: alice.origin, accountID: "user_bob"),
            LedgerScope(origin: "https://agent.example.com:8443", accountID: alice.accountID)
        ] {
            let other = TimeStore(directory: root, scope: scope, clientProvider: { server })
            XCTAssertNil(other.loadError)
            XCTAssertTrue(other.ledger.entries.isEmpty)
            XCTAssertFalse(other.hasPendingChanges)
            try other.save(entry(in: other.ledger, note: "另一份账本"))
        }
        XCTAssertTrue(TimeStore(directory: root).ledger.entries.isEmpty)
        let reopened = TimeStore(directory: root, scope: alice, clientProvider: { server })
        XCTAssertEqual(reopened.ledger.entries, [record])
        XCTAssertTrue(reopened.hasPendingChanges)
    }

    func testLocalHistoryRequiresExplicitImportAndCannotOverwriteExistingAccount() async throws {
        let root = try directory()
        let local = TimeStore(directory: root)
        let record = entry(in: local.ledger, note: "未归属的旧记录")
        try local.save(record)
        let server = LedgerServerStub()
        let account = TimeStore(directory: root, scope: alice, clientProvider: { server })
        await account.synchronize()
        XCTAssertTrue(account.ledger.entries.isEmpty)
        XCTAssertTrue(server.uploads.isEmpty)

        try account.importLocalLedger()
        await account.synchronize()
        XCTAssertEqual(server.state.ledger?.entries, [record])
        XCTAssertEqual(server.uploads, [0])
        XCTAssertFalse(account.hasPendingChanges)

        let otherRoot = try directory()
        let otherLocal = TimeStore(directory: otherRoot)
        try otherLocal.save(entry(in: otherLocal.ledger, note: "另一台设备的旧数据"))
        let newDevice = TimeStore(directory: otherRoot, scope: alice, clientProvider: { server })
        await newDevice.synchronize()
        XCTAssertEqual(newDevice.ledger, account.ledger)
        XCTAssertThrowsError(try newDevice.importLocalLedger())
        XCTAssertEqual(newDevice.ledger.entries, [record])
        XCTAssertEqual(server.uploads, [0])
    }

    func testUnexpectedAuthenticatedAccountCannotReadOrReplaceLocalChanges() async throws {
        let server = LedgerServerStub()
        let store = TimeStore(directory: try directory(), scope: alice, clientProvider: { server })
        await store.synchronize()
        try store.save(entry(in: store.ledger, note: "仅属于 Alice"))
        let before = store.ledger
        server.state = RemoteLedger(accountID: "user_bob", revision: 1, ledger: TimeLedger())

        await store.synchronize()
        XCTAssertEqual(store.ledger, before)
        XCTAssertTrue(store.hasPendingChanges)
        XCTAssertNotNil(store.syncError)
        XCTAssertNil(store.conflict)
        XCTAssertTrue(server.uploads.isEmpty)
    }

    func testOfflineEditsAndBaseRevisionSurviveRestart() async throws {
        let root = try directory()
        let server = LedgerServerStub(ledger: TimeLedger())
        let store = TimeStore(directory: root, scope: alice, clientProvider: { server })
        await store.synchronize()
        server.offline = true
        try store.save(entry(in: store.ledger, note: "离线记录"))
        await store.synchronize()
        XCTAssertTrue(store.hasPendingChanges)
        XCTAssertNotNil(store.syncError)
        let restored = TimeStore(directory: root, scope: alice, clientProvider: { server })
        XCTAssertEqual(restored.ledger, store.ledger)
        XCTAssertTrue(restored.hasPendingChanges)

        server.offline = false
        await restored.synchronize()
        XCTAssertEqual(server.uploads, [1])
        XCTAssertEqual(server.state.ledger, store.ledger)
        XCTAssertFalse(restored.hasPendingChanges)
        XCTAssertNil(restored.syncError)
        let afterSync = TimeStore(directory: root, scope: alice, clientProvider: { server })
        await afterSync.synchronize()
        XCTAssertFalse(afterSync.hasPendingChanges)
        XCTAssertEqual(server.uploads, [1])
    }

    func testConflictingEditsWaitForExplicitChoiceAndUseLatestRevision() async throws {
        for useRemote in [true, false] {
            let original = TimeLedger()
            let server = LedgerServerStub(ledger: original)
            let store = TimeStore(directory: try directory(), scope: alice, clientProvider: { server })
            await store.synchronize()
            try store.save(entry(in: original, note: "这台设备"))
            let local = store.ledger
            var remote = original
            try remote.saveEntry(entry(in: original, note: "另一台设备"))
            server.state = RemoteLedger(accountID: alice.accountID, revision: 2, ledger: remote)

            await store.synchronize()
            XCTAssertEqual(store.conflict, server.state)
            XCTAssertEqual(store.ledger, local)
            XCTAssertTrue(server.uploads.isEmpty)

            try store.resolveConflict(useRemote: useRemote)
            await store.synchronize()
            XCTAssertNil(store.conflict)
            XCTAssertFalse(store.hasPendingChanges)
            XCTAssertEqual(store.ledger, useRemote ? remote : local)
            XCTAssertEqual(server.state.ledger, store.ledger)
            XCTAssertEqual(server.uploads, useRemote ? [] : [2])
        }
    }

    func testCategoryDeletionAndRecordMigrationReachAnotherDeviceTogether() async throws {
        var existing = TimeLedger()
        let record = entry(in: existing, note: "迁移时保留")
        try existing.saveEntry(record)
        let target = existing.categories[1].id
        let server = LedgerServerStub(ledger: existing)
        let first = TimeStore(directory: try directory(), scope: alice, clientProvider: { server })
        let second = TimeStore(directory: try directory(), scope: alice, clientProvider: { server })
        await first.synchronize()
        await second.synchronize()
        try first.deleteCategory(record.categoryID, replacement: target)
        await first.synchronize()
        await second.synchronize()

        XCTAssertEqual(server.uploads, [1])
        XCTAssertEqual(first.ledger, second.ledger)
        XCTAssertFalse(second.ledger.categories.contains { $0.id == record.categoryID })
        var migrated = record
        migrated.categoryID = target
        XCTAssertEqual(second.ledger.entries, [migrated])
    }

    func testRemoteDownloadPreservesOnlyThisDevicesRunningTimer() async throws {
        let root = try directory()
        let server = LedgerServerStub(ledger: TimeLedger())
        let store = TimeStore(directory: root, scope: alice, clientProvider: { server })
        await store.synchronize()
        let timerStart = start.addingTimeInterval(7200)
        try store.startTimer(at: timerStart)
        XCTAssertFalse(store.hasPendingChanges)
        var remote = try XCTUnwrap(server.state.ledger)
        try remote.saveEntry(entry(in: remote, note: "早先的记录"))
        server.state = RemoteLedger(accountID: alice.accountID, revision: 2, ledger: remote)
        await store.synchronize()

        XCTAssertEqual(store.ledger.entries, remote.entries)
        XCTAssertEqual(store.ledger.activeTimerStart, timerStart)
        XCTAssertEqual(TimeStore(directory: root, scope: alice, clientProvider: { server }).ledger.activeTimerStart, timerStart)
        let second = TimeStore(directory: try directory(), scope: alice, clientProvider: { server })
        await second.synchronize()
        XCTAssertNil(second.ledger.activeTimerStart)
        XCTAssertTrue(server.uploads.isEmpty)
    }

    func testOldUploadCannotOverwriteNewLoginForSameAccount() async throws {
        let root = try directory()
        let server = LedgerServerStub(ledger: TimeLedger())
        var current = true
        let old = TimeStore(directory: root, scope: alice, sessionIsCurrent: { current }, clientProvider: { server })
        await old.synchronize()
        let draft = entry(in: old.ledger, note: "上一次登录")
        try old.save(draft)
        server.duringUpload = {
            current = false
            let reopened = TimeStore(directory: root, scope: self.alice, clientProvider: { server })
            var edited = draft
            edited.note = "新会话的修改"
            try reopened.save(edited)
        }
        await old.synchronize()
        let latest = TimeStore(directory: root, scope: alice, clientProvider: { server })
        XCTAssertEqual(latest.ledger.entries.first?.note, "新会话的修改")
        XCTAssertTrue(latest.hasPendingChanges)
    }

    func testOpenEditorsCannotReplaceRemoteUpdatesOrReviveDeletedRecords() async throws {
        var data = TimeLedger()
        let original = entry(in: data, note: "原内容")
        let category = data.categories[0]
        try data.saveEntry(original)
        let server = LedgerServerStub(ledger: data)
        let store = TimeStore(directory: try directory(), scope: alice, clientProvider: { server })
        await store.synchronize()
        XCTAssertNoThrow(try store.requireUnchanged(original))
        XCTAssertNoThrow(try store.requireUnchanged(category))
        data.deleteEntry(original.id)
        data.categories[0].name = "其他设备改名"
        server.state = RemoteLedger(accountID: alice.accountID, revision: 2, ledger: data)
        await store.synchronize()
        XCTAssertThrowsError(try store.requireUnchanged(original))
        XCTAssertThrowsError(try store.requireUnchanged(category))
    }

    func testStoredLedgerAcknowledgesLostUploadResponseWithoutDuplicatingWrites() async throws {
        let server = LedgerServerStub()
        let store = TimeStore(directory: try directory(), scope: alice, clientProvider: { server })
        try store.save(entry(in: store.ledger, note: "已上传"))
        server.state = RemoteLedger(accountID: alice.accountID, revision: 1, ledger: store.ledger)
        await store.synchronize()
        XCTAssertFalse(store.hasPendingChanges)
        XCTAssertNil(store.conflict)
        XCTAssertTrue(server.uploads.isEmpty)
    }

    func testEditDuringUploadSurvivesEarlierAcknowledgement() async throws {
        let server = LedgerServerStub(ledger: TimeLedger())
        let store = TimeStore(directory: try directory(), scope: alice, clientProvider: { server })
        await store.synchronize()
        var record = entry(in: store.ledger, note: "初稿")
        try store.save(record)
        record.note = "发送时修改"
        server.duringUpload = { try store.save(record) }

        await store.synchronize()
        await store.synchronize()
        XCTAssertEqual(store.ledger.entries, [record])
        XCTAssertEqual(server.state.ledger?.entries, [record])
        XCTAssertEqual(server.uploads, [1, 2])
        XCTAssertFalse(store.hasPendingChanges)
    }
}

@MainActor
private final class LedgerServerStub: LedgerServing {
    var state: RemoteLedger
    var offline = false
    var duringUpload: (@MainActor () throws -> Void)?
    private(set) var uploads: [Int] = []

    init(ledger: TimeLedger? = nil) {
        state = RemoteLedger(accountID: "user_alice", revision: ledger == nil ? 0 : 1, ledger: ledger)
    }

    func fetchLedger() async throws -> RemoteLedger {
        if offline { throw AgentClientError.transport(.notConnectedToInternet) }
        return state
    }

    func uploadLedger(_ ledger: TimeLedger, accountID: String, baseRevision: Int) async throws -> Int {
        if offline { throw AgentClientError.transport(.notConnectedToInternet) }
        uploads.append(baseRevision)
        guard accountID == state.accountID, baseRevision == state.revision else {
            throw AgentClientError.server(code: "ledger_conflict", message: "版本冲突", retryable: false, runID: nil)
        }
        let callback = duringUpload
        duringUpload = nil
        try callback?()
        state = RemoteLedger(accountID: accountID, revision: baseRevision + 1, ledger: ledger)
        return state.revision
    }
}
