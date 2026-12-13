import Foundation
import Security
import NetworkExtension

private func isClaude(_ token: Data?) -> Bool {
    guard let token else { return false }
    var code: SecCode?
    let attributes = [kSecGuestAttributeAudit as String: token] as CFDictionary
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
          let code else { return false }
    var staticCode: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
          SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let fields = info as? [String: Any],
          let id = fields[kSecCodeInfoIdentifier as String] as? String,
          let team = fields[kSecCodeInfoTeamIdentifier as String] as? String else { return false }
    return NetworkPolicy.targets(id, team: team)
}

@objc(GuardFilter) final class GuardFilter: NEFilterDataProvider, NSXPCListenerDelegate, GuardControl {
    private let queue = DispatchQueue(label: "GuardFilter.authorization")
    private var policy = NetworkPolicy()
    private var flows: [UUID: NEFilterSocketFlow] = [:]
    private var controller: NSXPCConnection?
    private var listener: NSXPCListener?
    private var watchdog: DispatchSourceTimer?

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        // 系统的默认过滤动作不覆盖回环地址，必须显式列出。
        let rules = [("127.0.0.1", 8), ("::1", 128)].map { host, prefix in
            let endpoint = NWHostEndpoint(hostname: host, port: "0")
            let rule = NENetworkRule(destinationNetwork: endpoint, prefix: prefix, protocol: .any)
            return NEFilterRule(networkRule: rule, action: .filterData)
        }
        apply(NEFilterSettings(rules: rules, defaultAction: .filterData)) { error in
            if let error { completionHandler(error); return }
            let listener = NSXPCListener(machServiceName: GuardID.service)
            listener.setConnectionCodeSigningRequirement(GuardID.requirement(GuardID.host))
            listener.delegate = self
            self.listener = listener
            listener.resume()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(500))
            timer.setEventHandler { [weak self] in
                guard let self, self.policy.current() == 0 else { return }
                self.setPort(0)
            }
            self.watchdog = timer
            timer.resume()
            completionHandler(nil)
        }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let uid = filterConfiguration.vendorConfiguration?["owner"] as? NSNumber,
              connection.effectiveUserIdentifier == uid.uint32Value else { return false }
        connection.exportedInterface = NSXPCInterface(with: GuardControl.self)
        connection.exportedObject = self
        connection.invalidationHandler = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.queue.async {
                if self.controller === connection { self.setPort(0); self.controller = nil }
            }
        }
        queue.sync {
            controller?.invalidate()
            setPort(0)
            controller = connection
        }
        connection.resume()
        return true
    }

    func authorize(_ port: Int, reply: @escaping (Int) -> Void) {
        let caller = NSXPCConnection.current()
        queue.async {
            guard caller != nil, self.controller === caller else { reply(-1); return }
            self.setPort(port)
            reply(Int(self.policy.current()))
        }
    }

    private func setPort(_ port: Int) {
        guard policy.renew(port) else { return }
        let previous = Array(flows.values)
        flows.removeAll()
        for flow in previous { update(flow, using: .drop(), for: .any) }
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard flow.direction == .outbound,
              isClaude(flow.sourceAppAuditToken) ||
              (flow.sourceProcessAuditToken != flow.sourceAppAuditToken && isClaude(flow.sourceProcessAuditToken))
        else { return .allow() }
        guard let socket = flow as? NEFilterSocketFlow,
              let endpoint = socket.remoteEndpoint as? NWHostEndpoint,
              let port = UInt16(endpoint.port) else { return .drop() }
        return queue.sync {
            guard policy.permits(host: endpoint.hostname, destination: port,
                                 tcp: socket.socketProtocol == IPPROTO_TCP) else { return .drop() }
            flows[flow.identifier] = socket
            // 保留可撤销的裁决，不解析、记录或复制流量内容。
            let verdict = NEFilterNewFlowVerdict.filterDataVerdict(withFilterInbound: true,
                peekInboundBytes: 1, filterOutbound: true, peekOutboundBytes: 1)
            verdict.shouldReport = true
            return verdict
        }
    }

    private func next(_ flow: NEFilterFlow, count: Int?) -> NEFilterDataVerdict {
        queue.sync {
            guard policy.current() != 0, flows[flow.identifier] != nil else { return .drop() }
            guard let count else { return .allow() }
            return NEFilterDataVerdict(passBytes: count, peekBytes: 1)
        }
    }

    override func handleInboundData(from flow: NEFilterFlow, readBytesStartOffset: Int, readBytes: Data) -> NEFilterDataVerdict {
        next(flow, count: readBytes.count)
    }

    override func handleOutboundData(from flow: NEFilterFlow, readBytesStartOffset: Int, readBytes: Data) -> NEFilterDataVerdict {
        next(flow, count: readBytes.count)
    }

    override func handleInboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict {
        next(flow, count: nil)
    }

    override func handleOutboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict {
        next(flow, count: nil)
    }

    override func handle(_ report: NEFilterReport) {
        if report.event == .flowClosed, let id = report.flow?.identifier {
            queue.async { self.flows[id] = nil }
        }
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        listener?.invalidate()
        watchdog?.cancel()
        queue.sync { setPort(0); controller?.invalidate(); controller = nil }
        completionHandler()
    }
}

NEProvider.startSystemExtensionMode()
dispatchMain()
