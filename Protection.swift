import Foundation
import NetworkExtension
import SystemExtensions

final class Protection: NSObject, OSSystemExtensionRequestDelegate {
    // 项目默认使用 ProxyBridge，签名不应改变用户选择的通道。
    let bridge: ProxyBridge? = (Bundle.main.object(forInfoDictionaryKey: "GuardBackend") as? String) == "native" ? nil : ProxyBridge()
    private var connection: NSXPCConnection?
    private var requested = 0
    private var lastReply = ContinuousClock.now
    private var enabled = false
    private var activating = false
    private var filterPort: UInt16 = 0
    var authorizedPort: UInt16 { bridge?.upstream ?? filterPort }
    private var acknowledged = false
    var online: Bool { bridge?.online ?? (acknowledged && lastReply.duration(to: .now) < .seconds(3)) }
    private var filterMessage = "尚未启用系统扩展"
    var message: String { bridge?.message ?? filterMessage }
    var changed: () -> Void = {}
    var signed: Bool { !GuardID.team.isEmpty }
    var canActivate: Bool { bridge == nil && signed && !activating && !enabled }

    func start(automatic: Bool) {
        if let bridge {
            bridge.changed = { [weak self] in self?.changed() }
            if automatic { bridge.restore() } else { bridge.refresh() }
            return
        }
        NotificationCenter.default.addObserver(self, selector: #selector(reload),
            name: .NEFilterConfigurationDidChange, object: nil)
        reload()
    }

    private func status(_ text: String) {
        if filterMessage != text { filterMessage = text; changed() }
    }

    @objc private func reload() {
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { [weak self] error in
            guard let self else { return }
            self.enabled = error == nil && manager.isEnabled &&
                manager.providerConfiguration?.filterDataProviderBundleIdentifier == GuardID.filter &&
                manager.providerConfiguration?.filterSockets == true
            self.disconnect()
            if self.enabled { self.status("等待扩展响应") }
            else if !self.activating { self.status(error?.localizedDescription ?? "系统过滤未启用") }
        }
    }

    func activate() {
        guard canActivate else { return }
        activating = true
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: GuardID.filter, queue: .main)
        request.delegate = self
        status("正在请求系统授权")
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        status("等待在系统设置中批准网络扩展")
    }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        activating = false
        status(error.localizedDescription)
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        guard result == .completed else { activating = false; status("等待重启后启用"); return }
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { error in
            if let error { self.activating = false; self.status(error.localizedDescription); return }
            let config = NEFilterProviderConfiguration()
            config.filterSockets = true
            config.filterDataProviderBundleIdentifier = GuardID.filter
            config.vendorConfiguration = ["owner": NSNumber(value: getuid())]
            manager.providerConfiguration = config
            manager.localizedDescription = "Claude Guard 3"
            manager.isEnabled = true
            manager.saveToPreferences { error in
                self.activating = false
                if let error { self.status(error.localizedDescription) }
                else { self.reload() }
            }
        }
    }

    func disconnect() {
        if let bridge { bridge.stop("ProxyBridge 已停止"); return }
        let previous = connection
        connection = nil
        previous?.invalidate()
        filterPort = 0
        acknowledged = false
        requested = 0
        changed()
    }

    func expireIfNeeded() {
        if let bridge {
            if bridge.upstream == 0 { bridge.authorize(0) }
            return
        }
        if lastReply.duration(to: .now) >= .seconds(3), connection != nil {
            disconnect()
            status("过滤扩展响应超时")
        }
    }

    func send(_ port: UInt16) {
        if let bridge { bridge.authorize(port); return }
        guard enabled else { return }
        expireIfNeeded()
        if connection == nil {
            let link = NSXPCConnection(machServiceName: GuardID.service, options: .privileged)
            link.setCodeSigningRequirement(GuardID.requirement(GuardID.filter))
            link.remoteObjectInterface = NSXPCInterface(with: GuardControl.self)
            link.invalidationHandler = { [weak self, weak link] in
                DispatchQueue.main.async {
                    guard let self, let link, self.connection === link else { return }
                    self.disconnect()
                    self.status("过滤扩展无法连接")
                }
            }
            link.interruptionHandler = link.invalidationHandler
            link.resume()
            connection = link
            lastReply = .now
        }
        guard let link = connection, let remote = link.remoteObjectProxy as? GuardControl else { return }
        if requested != Int(port) { filterPort = 0; requested = Int(port); changed() }
        remote.authorize(Int(port)) { [weak self, weak link] result in
            DispatchQueue.main.async {
                guard let self, let link, self.connection === link, self.requested == Int(port) else { return }
                guard result == Int(port) else { self.disconnect(); self.status("扩展未接受许可"); return }
                self.lastReply = .now
                self.acknowledged = true
                self.filterPort = port
                self.status(port == 0 ? "已连接，拒绝外连" : "已连接，仅允许当前代理")
            }
        }
    }
}
