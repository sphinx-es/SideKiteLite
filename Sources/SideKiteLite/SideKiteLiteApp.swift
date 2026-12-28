import SwiftUI

@main
struct SideKiteLiteApp: App {
    @StateObject private var store = AppStoreState()

    init() {
        RenewalScheduler.shared.requestNotificationPermission()
        RenewalScheduler.shared.scheduleNextRenewal(afterHours: 12)
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(store)
                .onAppear {
                    RenewalScheduler.shared.registerBackgroundTasks {
                        await store.renewAllApps(onTwoFactorRequested: {})
                        return true
                    }
                }
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == "sidekitelite" {
            let action = (url.host ?? url.path).lowercased()
            if action.contains("renew") {
                Task {
                    await store.renewAllApps(onTwoFactorRequested: {})
                }
            }
            return
        }
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            if ext == "ipa" || ext == "tipa" {
                try? store.importIPA(from: url)
            } else if ext == "mobileprovision" {
                try? store.importProfile(from: url)
            }
        }
    }
}

struct MainTabView: View {
    @EnvironmentObject var store: AppStoreState
    @State private var selectedTab: MainTab = .apps

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch selectedTab {
                case .apps:
                    AppsLibraryView()
                case .signing:
                    SigningView()
                case .tools:
                    ToolsView()
                case .settings:
                    SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: 76)
            }

            FloatingGlassTabBar(selectedTab: $selectedTab)
        }
        .ignoresSafeArea(.keyboard)
    }
}
