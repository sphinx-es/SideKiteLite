import SwiftUI

@main
struct SideKiteLiteApp: App {
    @StateObject private var store = AppStoreState.shared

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
                        await AppStoreState.shared.renewAllApps(onTwoFactorRequested: {})
                        return true
                    }
                }
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == "stikjit" {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let bid = comps?.queryItems?.first(where: { $0.name == "bundle-id" })?.value ?? ""
            let pidStr = comps?.queryItems?.first(where: { $0.name == "pid" })?.value ?? "0"
            let pid = UInt64(pidStr) ?? 0
            let pairingPath = store.documentsDir.appendingPathComponent("direct_pairing.mobiledevicepairing").path
            store.selectedTab = .settings
            Task { @MainActor in
                let ok = await store.jitManager.enableJIT(for: bid, pid: pid, pairingPath: pairingPath)
                if ok, bid.lowercased().contains("livecontainer") {
                    if let lcURL = URL(string: "livecontainer://"), UIApplication.shared.canOpenURL(lcURL) {
                        await UIApplication.shared.open(lcURL)
                    } else if let lc2URL = URL(string: "livecontainer2://"), UIApplication.shared.canOpenURL(lc2URL) {
                        await UIApplication.shared.open(lc2URL)
                    }
                }
            }
            return
        }
        if url.scheme?.lowercased() == "sidekitelite" {
            let action = (url.host ?? url.path).lowercased()
            if action.contains("renew") {
                store.selectedTab = .apps
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 300_000_000)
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

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch store.selectedTab {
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

            FloatingGlassTabBar(selectedTab: $store.selectedTab)
        }
        .ignoresSafeArea(.keyboard)
    }
}
