import SwiftUI
import UserNotifications

@main
struct TimeWeaveApp: App {
    @UIApplicationDelegateAdaptor(ReviewNotifications.self) private var notifications

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(notifications)
        }
    }
}

final class ReviewNotifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    @Published var target: DailyReviewNotice?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             didReceive response: UNNotificationResponse) async {
        let notification = response.notification
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let info = notification.request.content.userInfo as? [String: String],
              let notice = DailyReviewNotice(payload: info, deliveredAt: notification.date) else { return }
        await MainActor.run { self.target = notice }
    }

    private static func identifier(_ scope: LedgerScope) -> String { "daily-review." + scope.cacheName }

    static func cancel(_ scope: LedgerScope) {
        let identifiers = [identifier(scope)]
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    static func requestPermission(for reviews: DailyReviewCenter) async {
        guard reviews.isCurrent else { return }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            guard reviews.isCurrent else { return }
            reviews.reminderError = granted ? nil : "请在系统设置中允许时序发送通知。"
            reviews.wantsReminder = granted
        } catch { reviews.reminderError = error.localizedDescription }
    }

    static func update(for reviews: DailyReviewCenter) async {
        guard let scope = reviews.scope, reviews.isCurrent else { return }
        guard reviews.wantsReminder else { cancel(scope); return }
        // Keep the existing request when the app launches offline.
        guard let schedule = reviews.settings else { return }
        guard let components = schedule.trigger else { cancel(scope); return }
        let center = UNUserNotificationCenter.current()
        let permission = await center.notificationSettings().authorizationStatus
        guard reviews.isCurrent, !Task.isCancelled else { return }
        guard permission == .authorized || permission == .provisional else {
            reviews.wantsReminder = false
            reviews.reminderError = "请在系统设置中允许时序发送通知。"
            cancel(scope)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "每日时间复盘"
        content.body = "到复盘时间了，打开时序查看。"
        content.sound = .default
        content.userInfo = schedule.reminderPayload(scope: scope)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        do {
            try await center.add(UNNotificationRequest(identifier: identifier(scope), content: content, trigger: trigger))
            if !reviews.isCurrent { cancel(scope) }
            else { reviews.reminderError = nil }
        } catch {
            reviews.reminderError = "未能设置本机提醒，请重试。"
            reviews.wantsReminder = false
        }
    }
}
