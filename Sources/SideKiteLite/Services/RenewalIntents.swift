import AppIntents
import Foundation

/// 快捷指令动作：后台免 VPN 全部续签（无需打开 App）
struct RenewAllAppsIntent: LiveActivityIntent, ProgressReportingIntent {
    static var title: LocalizedStringResource = "全部续签"
    static var description = IntentDescription("免 VPN 自动续签所有已安装应用及 SideKite Lite 自身。")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = AppStoreState.shared
        let res = await store.renewAllApps(
            onProgress: { completed, total in
                progress.totalUnitCount = Int64(max(total, 1))
                progress.completedUnitCount = Int64(min(completed, max(total, 1)))
            },
            onTwoFactorRequested: {}
        )
        return .result(value: res.message)
    }
}

/// 快捷指令动作：打开 SideKite Lite 并执行全部续签
struct OpenAndRenewAllIntent: AppIntent, ProgressReportingIntent {
    static var title: LocalizedStringResource = "打开并全部续签"
    static var description = IntentDescription("打开 SideKite Lite 并立即对所有已签名应用及自身执行续签。")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = AppStoreState.shared
        store.selectedTab = .apps
        let res = await store.renewAllApps(
            onProgress: { completed, total in
                progress.totalUnitCount = Int64(max(total, 1))
                progress.completedUnitCount = Int64(min(completed, max(total, 1)))
            },
            onTwoFactorRequested: {}
        )
        return .result(value: res.message)
    }
}

struct SideKiteShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RenewAllAppsIntent(),
            phrases: [
                "用\(.applicationName)全部续签",
                "使用\(.applicationName)续签应用"
            ],
            shortTitle: "全部续签",
            systemImageName: "arrow.clockwise.circle.fill"
        )
        AppShortcut(
            intent: OpenAndRenewAllIntent(),
            phrases: [
                "打开\(.applicationName)并续签"
            ],
            shortTitle: "打开并全部续签",
            systemImageName: "bolt.circle.fill"
        )
    }
}
