import SwiftUI

@main
struct SideKiteLiteApp: App {
    @StateObject private var store = AppStoreState()

    init() {
        RenewalScheduler.shared.requestNotificationPermission()
        RenewalScheduler.shared.registerBackgroundTasks {
            // 后台自动续期检查占位调度
            return true
        }
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(store)
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            if ext == "ipa" || ext == "tipa" {
                try? store.importIPA(from: url)
            } else if ext == "mobileprovision" {
                try? store.importProfile(from: url)
            }
            return
        }

        // 处理来自 ShareImport 扩展的 sidekitelite://import?file=...
        if url.scheme == AppConstants.urlScheme,
           url.host == "import",
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let fileParam = comps.queryItems?.first(where: { $0.name == "file" })?.value {
            let sharedURL = store.documentsDir.appendingPathComponent("SharedInbox").appendingPathComponent(fileParam)
            if FileManager.default.fileExists(atPath: sharedURL.path) {
                try? store.importIPA(from: sharedURL)
            }
        }
    }
}

struct MainTabView: View {
    var body: some View {
        TabView {
            AppsLibraryView()
                .tabItem {
                    Label("应用", systemImage: "square.stack.3d.up.fill")
                }

            ContainerView()
                .tabItem {
                    Label("容器", systemImage: "shippingbox.fill")
                }

            SigningView()
                .tabItem {
                    Label("签名", systemImage: "signature")
                }

            ToolsView()
                .tabItem {
                    Label("工具", systemImage: "wrench.and.screwdriver.fill")
                }

            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
        }
    }
}
