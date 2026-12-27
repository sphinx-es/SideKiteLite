import AppIntents
import Foundation

/// 快捷指令扩展：支持通过 iOS 快捷指令自动化触发续期
struct RenewAllAppsIntent: AppIntent {
    static var title: LocalizedStringResource = "续期全部本地应用"
    static var description = IntentDescription("触发 SideKite Lite 对所有已签名的本地应用执行续期检查。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        return .result(dialog: "已打开 SideKite Lite 执行应用续期。")
    }
}

struct SideKiteLiteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RenewAllAppsIntent(),
            phrases: [
                "使用 \(.applicationName) 续期应用",
                "刷新 \(.applicationName) 签名"
            ],
            shortTitle: "续期全部应用",
            systemImageName: "arrow.clockwise.circle"
        )
    }
}
