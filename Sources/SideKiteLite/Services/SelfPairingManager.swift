import AVFoundation
import Foundation
import Network
import UIKit
import UserNotifications

private final class PairingRelayPipe {
    private let inbound: NWConnection
    private let outbound: NWConnection
    private let queue = DispatchQueue(label: "com.zhosix.sidekite.lite.pairing.relay")

    init(inbound: NWConnection, outbound: NWConnection) {
        self.inbound = inbound
        self.outbound = outbound
    }

    func start() {
        inbound.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.cancel() }
            if case .cancelled = state { self?.cancel() }
        }
        outbound.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.pump(from: self.inbound, to: self.outbound)
                self.pump(from: self.outbound, to: self.inbound)
            case .failed, .cancelled:
                self.cancel()
            default:
                break
            }
        }
        inbound.start(queue: queue)
        outbound.start(queue: queue)
    }

    func cancel() {
        inbound.cancel()
        outbound.cancel()
    }

    private func pump(from: NWConnection, to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { sendErr in
                    if sendErr != nil {
                        self?.cancel()
                    } else if !isComplete && error == nil {
                        self?.pump(from: from, to: to)
                    } else {
                        self?.cancel()
                    }
                })
            } else if isComplete || error != nil {
                self?.cancel()
            }
        }
    }
}

private func rustPairingReadyCallback(
    _ ctx: UnsafeMutableRawPointer?,
    _ port: UInt16,
    _ serviceID: UnsafePointer<CChar>,
    _ txtJSON: UnsafePointer<CChar>
) {
    guard let ctx else { return }
    let manager = Unmanaged<SelfPairingManager>.fromOpaque(ctx).takeUnretainedValue()
    let sid = String(cString: serviceID)
    let txtStr = String(cString: txtJSON)
    Task { @MainActor in
        manager.publishBonjour(port: port, serviceID: sid, txtJSON: txtStr)
    }
}

private func rustPairingPinCallback(
    _ ctx: UnsafeMutableRawPointer?,
    _ pin: UnsafePointer<CChar>
) {
    guard let ctx else { return }
    let manager = Unmanaged<SelfPairingManager>.fromOpaque(ctx).takeUnretainedValue()
    let pinStr = String(cString: pin)
    Task { @MainActor in
        manager.handlePinReceived(pinStr)
    }
}

/// iOS 27+ 本机自我配对管理器（基于 idevice PairableHost + NWListener RelayPipe）
@MainActor
final class SelfPairingManager: ObservableObject {
    @Published var isPairing = false
    @Published var pairingCode: String = ""
    @Published var statusText: String = "未开始配对"
    @Published var peerConnected = false

    private var listener: NWListener?
    private var relay: PairingRelayPipe?
    private var rustPort: UInt16 = 0
    private var bgTaskID: UIBackgroundTaskIdentifier = .invalid
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?

    func startSelfPairing(saveDestination: URL, onSaved: @escaping (String) -> Void) {
        stopSelfPairing()

        isPairing = true
        peerConnected = false
        pairingCode = ""
        statusText = "正在启动 PairableHost 引擎..."

        startSilentAudioKeepAlive()
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "SelfPairingBonjour") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundTaskIfNeeded()
            }
        }

        let ctxPtr = Unmanaged.passUnretained(self).toOpaque()
        let outPath = saveDestination.path

        DispatchQueue.global(qos: .userInitiated).async {
            var errPtr: UnsafeMutablePointer<CChar>?
            let ok = "SideKiteLite".withCString { nameC in
                outPath.withCString { outC in
                    sidekite_start_self_pairing(
                        nameC,
                        outC,
                        rustPairingReadyCallback,
                        rustPairingPinCallback,
                        ctxPtr,
                        &errPtr
                    )
                }
            }

            let errMsg = errPtr.map { String(cString: $0) }
            if let errPtr { sidekite_free_cstr(errPtr) }

            Task { @MainActor [weak self] in
                guard let self else { return }
                if ok {
                    self.statusText = "本机配对成功，已保存配对文件"
                    onSaved(saveDestination.lastPathComponent)
                } else if self.isPairing {
                    self.statusText = errMsg ?? "配对失败"
                }
                self.stopBonjourOnly()
            }
        }
    }

    func publishBonjour(port: UInt16, serviceID: String, txtJSON: String) {
        rustPort = port
        var record = NWTXTRecord()
        if let data = txtJSON.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            for (k, v) in dict {
                record[k] = v
            }
        }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true

            let newListener = try NWListener(using: params)
            newListener.service = NWListener.Service(
                name: serviceID,
                type: "_remotepairing-pairable-host._tcp",
                txtRecord: record
            )
            self.listener = newListener

            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                Task { @MainActor in
                    guard let self, let newListener, self.listener === newListener else { return }
                    switch state {
                    case .ready:
                        self.statusText = "广播已就绪（\(serviceID.prefix(6))）：请打开「设置 → 隐私与安全性 → 开发者模式 → 其他设备」"
                    case .waiting(let err):
                        self.statusText = "广播等待中：\(err.localizedDescription)"
                    case .failed(let err):
                        self.statusText = "广播失败：\(err.localizedDescription)"
                        self.stopSelfPairing()
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self, weak newListener] inbound in
                Task { @MainActor in
                    guard let self, let newListener, self.listener === newListener else {
                        inbound.cancel()
                        return
                    }
                    self.relayInbound(inbound)
                }
            }

            newListener.start(queue: .global(qos: .userInitiated))
        } catch {
            statusText = "启动 Bonjour 失败：\(error.localizedDescription)"
            stopSelfPairing()
        }
    }

    func handlePinReceived(_ pin: String) {
        peerConnected = true
        pairingCode = pin
        statusText = "系统已连接！请直接在「开发者模式」中输入验证码：\(pin)"
        sendPairingCodeNotification(code: pin)
    }

    private func relayInbound(_ inbound: NWConnection) {
        relay?.cancel()
        guard rustPort > 0, let port = NWEndpoint.Port(rawValue: rustPort) else {
            inbound.cancel()
            return
        }
        let outbound = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        let pipe = PairingRelayPipe(inbound: inbound, outbound: outbound)
        relay = pipe
        pipe.start()
    }

    private func stopBonjourOnly() {
        relay?.cancel()
        relay = nil
        let old = listener
        listener = nil
        old?.cancel()
        rustPort = 0
        isPairing = false
        stopSilentAudioKeepAlive()
        endBackgroundTaskIfNeeded()
    }

    private func startSilentAudioKeepAlive() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)

            let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
            engine.connect(player, to: engine.mainMixerNode, format: format)

            if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100) {
                buffer.frameLength = 44100
                try engine.start()
                player.scheduleBuffer(buffer, at: nil, options: .loops)
                player.play()
                self.audioEngine = engine
                self.playerNode = player
            }
        } catch {}
    }

    private func stopSilentAudioKeepAlive() {
        playerNode?.stop()
        audioEngine?.stop()
        playerNode = nil
        audioEngine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func stopSelfPairing() {
        stopBonjourOnly()
        if !peerConnected {
            statusText = "已停止配对"
        }
    }

    private func endBackgroundTaskIfNeeded() {
        if bgTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskID)
            bgTaskID = .invalid
        }
    }

    private func sendPairingCodeNotification(code: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "配对验证码：\(code)"
            content.body = "请在当前「开发者模式」界面输入此 6 位验证码。"
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.2, repeats: false)
            let req = UNNotificationRequest(
                identifier: "sidekite-pairing-code",
                content: content,
                trigger: trigger
            )
            center.add(req)
        }
    }
}
