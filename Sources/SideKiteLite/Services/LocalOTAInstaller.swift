import Foundation
import Network
import UIKit

/// 本地 HTTP/OTA 安装服务：通过 itms-services:// 协议将签名后的 IPA 推送给系统 installd
@MainActor
final class LocalOTAInstaller: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var activePort: UInt16 = AppConstants.defaultOTAPort

    private var listener: NWListener?
    private var currentIPAURL: URL?
    private var currentManifestData: Data?

    func startAndInstall(
        ipaURL: URL,
        bundleID: String,
        version: String,
        title: String
    ) throws {
        stop()

        let port = NWEndpoint.Port(rawValue: activePort) ?? 8089
        let params = NWParameters.tcp
        let newListener = try NWListener(using: params, on: port)

        currentIPAURL = ipaURL
        currentManifestData = buildManifestPlist(
            ipaURLString: "http://127.0.0.1:\(activePort)/app.ipa",
            bundleID: bundleID,
            version: version,
            title: title
        )

        newListener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                self?.handleConnection(connection)
            }
        }
        newListener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                if case .ready = state {
                    self?.isRunning = true
                    self?.openSystemInstallPrompt()
                }
            }
        }
        newListener.start(queue: .global(qos: .userInitiated))
        listener = newListener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    private func openSystemInstallPrompt() {
        let manifestURL = "http://127.0.0.1:\(activePort)/manifest.plist"
        guard let encoded = manifestURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let itmsURL = URL(string: "itms-services://?action=download-manifest&url=\(encoded)") else {
            return
        }
        UIApplication.shared.open(itmsURL)
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            Task { @MainActor in
                if request.contains("GET /manifest.plist") {
                    let body = self.currentManifestData ?? Data()
                    self.sendHTTPResponse(connection: connection, contentType: "application/xml", body: body)
                } else if request.contains("GET /app.ipa"), let ipaURL = self.currentIPAURL,
                          let ipaData = try? Data(contentsOf: ipaURL, options: .mappedIfSafe) {
                    self.sendHTTPResponse(connection: connection, contentType: "application/octet-stream", body: ipaData)
                } else {
                    self.sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
                }
            }
        }
    }

    private func sendHTTPResponse(
        connection: NWConnection,
        status: String = "200 OK",
        contentType: String,
        body: Data
    ) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func buildManifestPlist(
        ipaURLString: String,
        bundleID: String,
        version: String,
        title: String
    ) -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>items</key>
            <array>
                <dict>
                    <key>assets</key>
                    <array>
                        <dict>
                            <key>kind</key>
                            <string>software-package</string>
                            <key>url</key>
                            <string>\(ipaURLString)</string>
                        </dict>
                    </array>
                    <key>metadata</key>
                    <dict>
                        <key>bundle-identifier</key>
                        <string>\(bundleID)</string>
                        <key>bundle-version</key>
                        <string>\(version)</string>
                        <key>kind</key>
                        <string>software</string>
                        <key>title</key>
                        <string>\(title)</string>
                    </dict>
                </dict>
            </array>
        </dict>
        </plist>
        """
        return Data(xml.utf8)
    }
}
