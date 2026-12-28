import Foundation
import BackgroundTasks
import UserNotifications

/// 7 天个人证书自动续期调度器
final class RenewalScheduler {
    static let shared = RenewalScheduler()
    private init() {}

    func registerBackgroundTasks(handler: @escaping () async -> Bool) {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: AppConstants.renewalTaskID,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let workTask = Task {
                let success = await handler()
                processingTask.setTaskCompleted(success: success)
                self.scheduleNextRenewal(afterHours: 12)
            }
            processingTask.expirationHandler = {
                workTask.cancel()
            }
        }
    }

    func scheduleNextRenewal(afterHours hours: Int = 12) {
        let request = BGProcessingTaskRequest(identifier: AppConstants.renewalTaskID)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: TimeInterval(hours * 3600))
        try? BGTaskScheduler.shared.submit(request)
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func scheduleExpirationAlert(for app: ManagedApp) {
        guard let expiresAt = app.expiresAt else { return }
        let triggerDate = expiresAt.addingTimeInterval(-24 * 3600)
        guard triggerDate > Date() else { return }

        let content = UNMutableNotificationContent()
        content.title = "签名即将到期"
        content.body = "\(app.displayName) 将在 24 小时内过期，请打开 SideKite Lite 点击全部续签。"
        content.sound = .default

        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: triggerDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let req = UNNotificationRequest(identifier: "expire-\(app.id.uuidString)", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req)
    }

    private let batchProgressNotificationID = "sidekite_batch_renew_progress"

    func updateRenewalProgressNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = nil
        content.interruptionLevel = .active
        let req = UNNotificationRequest(identifier: batchProgressNotificationID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func clearRenewalProgressNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [batchProgressNotificationID])
        center.removeDeliveredNotifications(withIdentifiers: [batchProgressNotificationID])
    }
}
