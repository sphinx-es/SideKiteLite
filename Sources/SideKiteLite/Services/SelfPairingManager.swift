import Foundation
import Network
import UserNotifications

/// iOS 27+ 本机自我配对管理器：广播 _remotepairing-pairable-host._tcp 并引导系统开发者模式完成配对
@MainActor
final class SelfPairingManager: ObservableObject {
    @Published var isPairing = false
    @Published var pairingCode: String = ""
    @Published var statusText: String = "未开始配对"
    @Published var peerConnected = false

    private var listener: NWListener?

    func startSelfPairing(saveDestination: URL, onSaved: @escaping (String) -> Void) {
        stopSelfPairing()

        let code = String(format: "%06d", Int.random(in: 0...999999))
        pairingCode = code
        isPairing = true
        peerConnected = false
        statusText = "正在广播 _remotepairing-pairable-host._tcp..."

        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let newListener = try NWListener(using: params)
            newListener.service = NWListener.Service(
                name: "SideKiteLite-\(String(code.prefix(3)))",
                type: "_remotepairing-pairable-host._tcp"
            )

            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.statusText = "广播已就绪：验证码已通过通知弹出，请前往「设置 → 隐私与安全性 → 开发者模式」完成配对"
                        self.sendPairingCodeNotification(code: code)
                    case .failed(let err):
                        self.statusText = "广播失败（请确认已允许本地网络权限）：\(err.localizedDescription)"
                        self.isPairing = false
                    case .cancelled:
                        if self.isPairing {
                            self.isPairing = false
                        }
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in
                    self?.handleIncomingPairingConnection(conn, saveDestination: saveDestination, onSaved: onSaved)
                }
            }

            newListener.start(queue: .global(qos: .userInitiated))
            listener = newListener
        } catch {
            statusText = "启动配对监听失败：\(error.localizedDescription)"
            isPairing = false
        }
    }

    func stopSelfPairing() {
        listener?.cancel()
        listener = nil
        isPairing = false
        if !peerConnected {
            statusText = "已停止配对"
        }
    }

    private func sendPairingCodeNotification(code: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "配对验证码：\(code)"
            content.body = "请直接在「设置 → 隐私与安全性 → 开发者模式」中输入此 6 位验证码。"
            content.sound = .default
            if #available(iOS 15.0, *) {
                content.interruptionLevel = .timeSensitive
            }
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1.0, repeats: false)
            let req = UNNotificationRequest(
                identifier: "sidekite-pairing-code",
                content: content,
                trigger: trigger
            )
            center.add(req)
        }
    }

    private func handleIncomingPairingConnection(
        _ connection: NWConnection,
        saveDestination: URL,
        onSaved: @escaping (String) -> Void
    ) {
        peerConnected = true
        statusText = "已收到系统配对连接，正在接收配对凭据..."
        connection.start(queue: .global(qos: .userInitiated))

        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.statusText = "配对接收失败：\(error.localizedDescription)"
                    connection.cancel()
                    return
                }
                if let data, !data.isEmpty {
                    do {
                        try data.write(to: saveDestination, options: .atomic)
                        self.statusText = "配对凭据已保存"
                        onSaved(saveDestination.lastPathComponent)
                        self.stopSelfPairing()
                    } catch {
                        self.statusText = "保存配对文件失败：\(error.localizedDescription)"
                    }
                }
                connection.cancel()
            }
        }
    }
}
