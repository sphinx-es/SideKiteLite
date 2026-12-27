import SwiftUI

@main
struct SideKiteLiteApp: App {
    @StateObject private var store = AppStoreState()

    init() {
        RenewalScheduler.shared.requestNotificationPermission()
        RenewalScheduler.shared.registerBackgroundTasks {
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
                    AppsLibraryView(containerManager: store.containerManager)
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
