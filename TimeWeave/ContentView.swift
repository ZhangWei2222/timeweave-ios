import SwiftUI

struct ContentView: View {
    @StateObject private var service = AnalysisServiceSettings()
    @State private var tab = 0

    var body: some View {
        LedgerTabs(service: service, tab: $tab)
            // Reset navigation, editors and the ledger together when the account changes.
            .id(service.accountID == nil ? nil : service.revision)
            .environmentObject(service)
            .tint(Palette.accent)
            .environment(\.locale, Locale(identifier: "zh_CN"))
    }
}

private struct LedgerTabs: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject var service: AnalysisServiceSettings
    @Binding var tab: Int
    @EnvironmentObject private var notifications: ReviewNotifications
    @StateObject private var reviews: DailyReviewCenter
    @StateObject private var store: TimeStore
    @State private var signOutError: String?

    init(service: AnalysisServiceSettings, tab: Binding<Int>) {
        self.service = service
        _tab = tab
        _reviews = StateObject(wrappedValue: DailyReviewCenter(service: service))
        _store = StateObject(wrappedValue: TimeStore(service: service))
    }

    var body: some View {
        Group {
            if let error = store.loadError {
                VStack(spacing: 24) {
                    EmptyState(icon: "externaldrive.badge.exclamationmark", title: "暂时无法读取记录", detail: error)
                    Button("重试读取") { store.reload() }.buttonStyle(.borderedProminent)
                    if service.accountID != nil {
                        Button("退出当前设备") {
                            do { try service.signOutLocally() }
                            catch { signOutError = error.localizedDescription }
                        }
                        if let signOutError { Text(signOutError).foregroundStyle(.red) }
                    }
                }.padding()
            } else {
                TabView(selection: $tab) {
                    NavigationStack { DayView() }
                        .tabItem { Label("记录", systemImage: "clock") }.tag(0)
                    NavigationStack { StatisticsView() }
                        .tabItem { Label("统计", systemImage: "chart.xyaxis.line") }.tag(1)
                    NavigationStack { CategoriesView() }
                        .tabItem { Label("分类", systemImage: "tag") }.tag(2)
                    NavigationStack { AccountView() }
                        .tabItem { Label("账号", systemImage: "person.crop.circle") }.tag(3)
                        .badge(store.conflict != nil || store.syncError != nil || store.canImportLocal ? 1 : 0)
                }
                .sheet(item: $notifications.target) { target in
                    NavigationStack {
                        DailyReviewNoticeView(target: target)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("完成") { notifications.target = nil }
                                }
                            }
                    }
                }
                .environmentObject(store)
                .environmentObject(reviews)
                .task(id: reviews.wantsReminder ? reviews.settings : nil) {
                    await ReviewNotifications.update(for: reviews)
                }
                .task(id: phase) {
                    if phase == .active, tab != 1, reviews.wantsReminder { await reviews.refresh() }
                }
                .task(id: service.revision) { await store.synchronize() }
                .onChange(of: phase) { value in
                    if value == .active { Task { await store.synchronize() } }
                }
            }
        }
        .onDisappear {
            if let scope = reviews.scope, scope != service.ledgerScope {
                ReviewNotifications.cancel(scope)
            }
        }
    }
}
