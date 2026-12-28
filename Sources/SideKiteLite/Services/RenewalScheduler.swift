import ActivityKit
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
    private var currentRenewalActivity: Activity<RenewalActivityAttributes>?
    private var lastUpdateTask: Task<Void, Never>?
    private var useFallbackNotification = false
    private var highestPercentage = 0

    private func sendFallbackProgressNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = nil
        content.interruptionLevel = .active
        let req = UNNotificationRequest(identifier: batchProgressNotificationID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    @discardableResult
    func startRenewalLiveActivity(totalCount: Int) -> Bool {
        useFallbackNotification = false
        highestPercentage = 0
        for existing in Activity<RenewalActivityAttributes>.activities {
            Task {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
        }
        currentRenewalActivity = nil

        if ActivityAuthorizationInfo().areActivitiesEnabled {
            let attributes = RenewalActivityAttributes(title: "ID 签续签")
            let state = RenewalActivityAttributes.ContentState(
                statusText: "准备中 · 已完成 0/\(totalCount)",
                completedCount: 0,
                totalCount: totalCount,
                percentage: 0,
                isFinished: false,
                isSuccess: true
            )
            do {
                let content = ActivityContent(state: state, staleDate: nil)
                currentRenewalActivity = try Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
                return true
            } catch {
                // Live Activity 后台创建受限时自动启用同 ID 通知进度播报
                useFallbackNotification = true
            }
        } else {
            useFallbackNotification = true
        }

        if useFallbackNotification {
            sendFallbackProgressNotification(
                title: "ID 签续签 (0%)",
                body: "正在准备续签（共 \(totalCount) 个应用）..."
            )
        }
        return false
    }

    func updateRenewalLiveActivity(currentIndex: Int, totalCount: Int, currentName: String) {
        let safeTotal = max(totalCount, 1)
        let completed = max(currentIndex - 1, 0)
        let rawPct = min(max(Int(((Double(currentIndex) - 0.5) / Double(safeTotal)) * 100.0), 10), 95)
        let pct = max(highestPercentage, rawPct)
        highestPercentage = pct

        if let activity = currentRenewalActivity {
            let state = RenewalActivityAttributes.ContentState(
                statusText: "正在续签第 \(currentIndex)/\(totalCount) 个：\(currentName)",
                completedCount: completed,
                totalCount: totalCount,
                percentage: pct,
                isFinished: false,
                isSuccess: true
            )
            let prevTask = lastUpdateTask
            lastUpdateTask = Task {
                await prevTask?.value
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        } else if useFallbackNotification {
            sendFallbackProgressNotification(
                title: "ID 签续签 (\(pct)%)",
                body: "正在续签第 \(currentIndex)/\(totalCount) 个：\(currentName)"
            )
        }
    }

    func finishRenewalLiveActivity(totalCount: Int, success: Bool, statusText: String) async {
        await lastUpdateTask?.value
        lastUpdateTask = nil

        if let activity = currentRenewalActivity {
            let state = RenewalActivityAttributes.ContentState(
                statusText: statusText,
                completedCount: success ? totalCount : 0,
                totalCount: totalCount,
                percentage: success ? 100 : 0,
                isFinished: true,
                isSuccess: success
            )
            currentRenewalActivity = nil
            let finalContent = ActivityContent(state: state, staleDate: nil)
            await activity.update(finalContent)
            try? await Task.sleep(nanoseconds: 800_000_000)
            await activity.end(finalContent, dismissalPolicy: .immediate)
        }

        // 无论 iPadOS/iOS 顶部实时活动卡片是否已到时自动收起，结束时统一弹出 1 条系统完成横幅提示“全部完成”
        let doneContent = UNMutableNotificationContent()
        doneContent.title = success ? "ID 签续签 · 全部完成" : "ID 签续签失败"
        doneContent.body = statusText
        doneContent.sound = nil
        doneContent.interruptionLevel = .active
        let doneReq = UNNotificationRequest(
            identifier: "sidekite_batch_renew_done",
            content: doneContent,
            trigger: nil
        )
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["sidekite_batch_renew_done"])
        try? await UNUserNotificationCenter.current().add(doneReq)

        useFallbackNotification = false
    }
}
