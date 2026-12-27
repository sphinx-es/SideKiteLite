import UIKit
import UniformTypeIdentifiers

/// 分享面板导入扩展：接收外部传入的 .ipa / .p12 / .mobileprovision 并通过 App Group 传递给主程序
final class ShareViewController: UIViewController {
    private let appGroupID = "group.com.zhosix.sidekite.lite"

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        handleSharedFiles()
    }

    private func handleSharedFiles() {
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let provider = item.attachments?.first else {
            finish()
            return
        }

        let supportedTypes = [
            UTType(filenameExtension: "ipa")?.identifier ?? "public.data",
            UTType.data.identifier
        ]

        guard let matchType = supportedTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) else {
            finish()
            return
        }

        provider.loadFileRepresentation(forTypeIdentifier: matchType) { [weak self] url, _ in
            guard let self, let url else {
                self?.finish()
                return
            }

            if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: self.appGroupID) {
                let inbox = groupURL.appendingPathComponent("SharedInbox", isDirectory: true)
                try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
                let dest = inbox.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.copyItem(at: url, to: dest)

                let encoded = url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url.lastPathComponent
                if let appURL = URL(string: "sidekitelite://import?file=\(encoded)") {
                    DispatchQueue.main.async {
                        self.extensionContext?.open(appURL, completionHandler: nil)
                    }
                }
            }
            self.finish()
        }
    }

    private func finish() {
        DispatchQueue.main.async {
            self.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
    }
}
