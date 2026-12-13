import AppKit
import CryptoKit
import Network

// Denszh/ai-net-guard Models.swift，许可见 AI-NetGuard-LICENSE.txt。
enum ByteFormatter {
    static func speed(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 {
            return "\(Int(bytesPerSec)) B/s"
        } else if bytesPerSec < 1024 * 1024 {
            return String(format: "%.1f KB/s", bytesPerSec / 1024.0)
        } else {
            return String(format: "%.2f MB/s", bytesPerSec / (1024.0 * 1024.0))
        }
    }

    static func compactSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 { return "\(Int(bytesPerSec))B" }
        if bytesPerSec < 1_048_576 { return "\(Int((bytesPerSec / 1024).rounded()))K" }
        let mb = bytesPerSec / 1_048_576
        if mb >= 1024 { return String(format: "%.1fG", mb / 1024) }
        return String(format: mb >= 99.95 ? "%.0fM" : "%.1fM", mb)
    }

    static func total(_ bytes: UInt64) -> String {
        let val = Double(bytes)
        if val < 1024 {
            return "\(bytes) B"
        } else if val < 1024 * 1024 {
            return String(format: "%.1f KB", val / 1024.0)
        } else if val < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", val / (1024.0 * 1024.0))
        } else {
            return String(format: "%.2f GB", val / (1024.0 * 1024.0 * 1024.0))
        }
    }
}

enum GuardMode: String, CaseIterable {
    case system, proxy
    var title: String { self == .system ? "系统级过滤" : "安全阀门代理" }
}

// 只记本机通道的时间、端口和字节数，不解析请求内容。
struct GateSession: Identifiable {
    let id: Int
    let port: UInt16
    let mode: GuardMode
    let started = Date()
    var ended: Date?
    var uploaded: UInt64 = 0
    var downloaded: UInt64 = 0
    var revoked = false
}

struct GateCounts {
    var admitted = 0
    var rejected = 0
    var revoked = 0
    var systemBlocks = 0
    var blocked: Int { rejected + systemBlocks }
}

final class LocalGate {
    private var listener: NWListener?
    private var streams: [ObjectIdentifier: (NWConnection, NWConnection)] = [:]
    private var pending: [NWConnection] = []
    private var policy = NetworkPolicy()
    var mode: GuardMode = .system
    private(set) var active: [ObjectIdentifier: GateSession] = [:]
    private(set) var history: [GateSession] = []
    private var sequence = 0
    private var totals: [GuardMode: GateCounts] = [:]
    private(set) var counts: GateCounts {
        get { totals[mode] ?? GateCounts() }
        set { totals[mode] = newValue }
    }
    var waiting: Int { pending.count }
    var requestProbe: (() -> Void)?
    private(set) var uploaded: UInt64 = 0
    private(set) var downloaded: UInt64 = 0
    var verifying: Bool { !pending.isEmpty }
    var connections: Int { streams.count }
    var port: UInt16? { listener?.port?.rawValue }
    var upstream: UInt16 { policy.current() }

    // 只计当前规则的 BLOCK 事件；Direct 到达入口后再计，避免同一条连接算两次。
    func countSystemBlock(_ line: String, targets: [GuardTarget] = [.claude]) {
        guard mode == .system, line.hasSuffix(" via BLOCK"), line.first == "[",
              let stamp = line.firstIndex(of: "]") else { return }
        let event = line[line.index(after: stamp)...]
        guard event.hasPrefix(" TCP ") || event.hasPrefix(" UDP "),
              let split = event.range(of: " -> ") else { return }
        let name = String(event[..<split.lowerBound].dropFirst(5))
        guard targets.contains(where: { item in
            guard item.enabled else { return false }
            if item.path == Route.claude {
                return name == "Claude" || name.hasPrefix("Claude Helper") ||
                    name == GuardID.claude || name.hasPrefix(GuardID.claude + ".")
            }
            return name == item.name || item.owns(String(name)) ||
                (item.isApp && (name.hasPrefix(item.name + " Helper") || name == Bundle(url: item.url)?.bundleIdentifier))
        }) else { return }
        counts.systemBlocks += 1
    }

    func start(ready: @escaping (UInt16) -> Void, failed: @escaping () -> Void) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        listener = server
        server.stateUpdateHandler = { [weak self, weak server] state in
            guard let self, let server, self.listener === server else { return }
            switch state {
            case .ready:
                guard let port = self.port else { failed(); return }
                ready(port)
            case .failed, .waiting: failed()
            default: break
            }
        }
        server.newConnectionHandler = { [weak self, weak server] client in
            guard let self, let server, self.listener === server else { client.cancel(); return }
            self.accept(client)
        }
        server.start(queue: .main)
    }

    func authorize(_ port: UInt16) {
        guard policy.renew(port == self.port ? 0 : Int(port)) else { return }
        counts.rejected += pending.count
        for client in pending { client.cancel() }
        pending.removeAll()
        for id in Array(streams.keys) { close(id, revoked: true) }
    }

    func stop() {
        authorize(0)
        listener?.cancel()
        listener = nil
    }

    private func accept(_ client: NWConnection) {
        guard upstream > 0, let requestProbe else { counts.rejected += 1; client.cancel(); return }
        // 并发连接只共享进行中的核验。定时续期不能放行新连接。
        pending.append(client)
        if pending.count == 1 { requestProbe() }
    }

    func verified(port: UInt16) {
        guard port > 0, port == upstream, let destination = NWEndpoint.Port(rawValue: port) else { return }
        for client in pending { connect(client, to: destination) }
        pending.removeAll()
    }

    private func connect(_ client: NWConnection, to destination: NWEndpoint.Port) {
        let proxy = NWConnection(host: "127.0.0.1", port: destination, using: .tcp)
        let id = ObjectIdentifier(client)
        streams[id] = (client, proxy)
        counts.admitted += 1
        sequence += 1
        active[id] = GateSession(id: sequence, port: destination.rawValue, mode: mode)
        for connection in [client, proxy] {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .waiting, .failed, .cancelled: self?.close(id)
                default: break
                }
            }
            connection.start(queue: .main)
        }
        forward(client, proxy, id)
        forward(proxy, client, id)
    }

    private func close(_ id: ObjectIdentifier, revoked: Bool = false) {
        guard let (client, proxy) = streams.removeValue(forKey: id) else { return }
        if var record = active.removeValue(forKey: id) {
            record.ended = .now
            record.revoked = revoked
            if revoked { counts.revoked += 1 }
            history.insert(record, at: 0)
            if history.count > 100 { history.removeLast() }
        }
        client.forceCancel()
        proxy.forceCancel()
    }

    private func forward(_ source: NWConnection, _ target: NWConnection, _ id: ObjectIdentifier) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, end, error in
            guard let self, self.streams[id] != nil else { return }
            guard self.upstream > 0, error == nil, let data else { self.close(id); return }
            target.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let self, let stream = self.streams[id] else { return }
                if error == nil {
                    let count = UInt64(data.count)
                    if source === stream.0 {
                        self.uploaded += count
                        self.active[id]?.uploaded += count
                    } else {
                        self.downloaded += count
                        self.active[id]?.downloaded += count
                    }
                }
                if end || error != nil { self.close(id) }
                else { self.forward(source, target, id) }
            })
        }
    }
}

final class ProxyBridge {
    static let app = URL(fileURLWithPath: "/Applications/ProxyBridge.app")
    static let package = "ProxyBridge-v4.3.0-Universal-Installer"
    let gate = LocalGate()
    private var process: Process?
    private var starting = false
    private var rulesLoaded = false
    private(set) var targets: [GuardTarget] = [.claude]
    private var retiring: Process?
    private(set) var installed = false
    private(set) var message = "请在设置中安装并授权 ProxyBridge" { didSet { changed() } }
    var changed: () -> Void = {}
    var canStart: Bool { !starting && process == nil && retiring == nil }
    var mode: GuardMode { gate.mode }
    var filtering: Bool { mode == .system && rulesLoaded && process?.isRunning == true && gate.port != nil }
    var online: Bool { mode == .proxy ? !starting && gate.port != nil : filtering }
    var port: UInt16? { online ? gate.port : nil }
    var upstream: UInt16 { online ? gate.upstream : 0 }

    static func validInstallation(at url: URL) -> Bool {
        let requirement = "anchor apple generic and identifier \"com.interceptsuite.ProxyBridge\" and certificate leaf[subject.OU] = \"L4HJT32Z59\""
        return Route.output("/usr/bin/codesign", ["--verify", "--strict", "--deep", "-R=\(requirement)", url.path]) != nil &&
            Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == "4.3.0"
    }

    func refresh() {
        guard mode == .system, canStart else { return }
        let found = FileManager.default.fileExists(atPath: Self.app.path)
        guard found != installed else { return }
        installed = found
        message = found ? "已安装，尚未启动规则" : "请在设置中安装并授权 ProxyBridge"
    }

    func install() {
        guard let url = Bundle.main.url(forResource: Self.package, withExtension: "pkg") else {
            NSWorkspace.shared.open(URL(string: "https://github.com/InterceptSuite/ProxyBridge/releases/tag/v4.3.0_Macos")!)
            return
        }
        guard let bytes = try? Data(contentsOf: url),
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() ==
                "acc5c06c8a06ebe8d7ef99d3472bc0dbc2e15e7651c7a1191de81af668e457d2" else {
            message = "安装包校验失败，已取消安装"
            return
        }
        message = NSWorkspace.shared.open(url) ? "请完成系统安装，随后返回授权" : "无法打开安装程序"
    }

    func restore() {
        refresh()
        if mode == .proxy || (installed && UserDefaults.standard.bool(forKey: "bridgeApproved")) { start() }
    }

    func configure(_ selection: [GuardTarget]) {
        let next = selection.filter(\.enabled)
        guard next != targets else { return }
        let reload = online && (mode == .system || next.isEmpty)
        if reload { stop("正在卸载旧规则", restart: !next.isEmpty) }
        targets = next
        if next.isEmpty { message = "未启用任何应用"; return }
        if reload && retiring == nil { start() }
    }

    // 只有用户明确切换时才卸载已有规则。系统过滤失败不能自动降级为代理模式。
    func select(_ mode: GuardMode) {
        guard mode != self.mode, canStart || online else { return }
        stop("通道已关闭")
        gate.mode = mode
        message = mode == .proxy ? "代理未启动，不能阻止直连" :
            (installed ? "已安装，尚未启动规则" : "请在设置中安装并授权 ProxyBridge")
        refresh()
    }

    func start() {
        guard canStart, !online, installed || mode == .proxy else { return }
        guard !targets.isEmpty, targets.allSatisfy(\.valid) else { message = "请重新选择有效的受管应用"; return }
        guard mode == .proxy || AppReading.owners(targets, paths: AppReading.executables()).isEmpty else {
            message = "请先退出受管应用，再启动规则"
            return
        }
        starting = true
        if mode == .proxy {
            message = "正在启动本机代理入口"
            do {
                try gate.start(ready: { [weak self] _ in
                    self?.starting = false
                    self?.message = "代理入口已启动，不能阻止直连"
                }, failed: { [weak self] in self?.stop("代理入口不可用") })
            } catch { stop("无法建立本机通道") }
            return
        }
        message = "正在核对 ProxyBridge 签名"
        DispatchQueue.global(qos: .userInitiated).async {
            let valid = Self.validInstallation(at: Self.app)
            DispatchQueue.main.async {
                guard self.starting else { return }
                guard valid else { self.stop("需要官方签名的 ProxyBridge 4.3.0"); return }
                do {
                    try self.gate.start(ready: { [weak self] in self?.run(port: $0) },
                                        failed: { [weak self] in self?.stop("本机通道不可用") })
                } catch { self.stop("无法建立本机通道") }
            }
        }
    }

    static func profile(port: UInt16, selection: [GuardTarget] = [.claude]) throws -> Data {
        let enabled = selection.filter(\.enabled)
        guard port != 0, !enabled.isEmpty, enabled.allSatisfy(\.valid) else { throw CocoaError(.fileReadInvalidFileName) }
        let targets = enabled.map(\.rule).joined(separator: ";")
        let rules: [[String: Any]] = [
            ["processNames": targets, "targetHosts": "127.0.0.1", "targetPorts": String(port),
             "protocol": "TCP", "action": "DIRECT", "includeLocalhost": true, "enabled": true],
            ["processNames": targets, "targetHosts": "*", "targetPorts": "*",
             "protocol": "BOTH", "action": "BLOCK", "includeLocalhost": true, "enabled": true]
        ]
        return try JSONSerialization.data(withJSONObject: [
            "name": "ClaudeGuard", "dnsEnabled": false, "proxyConfigs": [], "proxyRules": rules
        ])
    }

    private func run(port: UInt16) {
        let task = Process(), input = Pipe(), output = Pipe()
        task.executableURL = Self.app.appendingPathComponent("Contents/MacOS/ProxyBridge")
        task.arguments = ["--cli", "--profile", "-", "--verbose", "2"]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = output
        do {
            let profile = try Self.profile(port: port, selection: targets)
            try task.run()
            try input.fileHandleForWriting.write(contentsOf: profile)
            try input.fileHandleForWriting.close()
        } catch {
            if task.isRunning { task.terminate() }
            stop("ProxyBridge 启动失败")
            return
        }
        starting = false
        process = task
        message = "正在请求网络扩展授权"
        Task { @MainActor in
            var confirmed = false
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard self.process === task else { return }
                    if self.rulesLoaded && line.first == "[" {
                        self.gate.countSystemBlock(line, targets: self.targets)
                        continue
                    }
                    if line.hasPrefix("Extension: waiting") { self.message = "请在系统设置中允许 ProxyBridge 网络扩展" }
                    if line == "Extension: active" { self.message = "扩展已启用，等待网络配置" }
                    if line.hasPrefix("Network configuration:") { self.message = "请在系统提示中允许网络配置" }
                    if line.hasPrefix("Profile ") { confirmed = Self.rulesConfirmed(line) }
                    if line.hasPrefix("Redirecting traffic.") {
                        guard confirmed else { self.stop("规则未全部载入"); return }
                        guard AppReading.owners(self.targets, paths: AppReading.executables()).isEmpty else {
                            self.stop("请先退出受管应用，再重新授权"); return
                        }
                        self.rulesLoaded = true
                        UserDefaults.standard.set(true, forKey: "bridgeApproved")
                        self.message = "扩展已启用，已载入 \(self.targets.count) 个应用的规则"
                    }
                    if line.hasPrefix("ERROR:") {
                        self.stop(line.contains("already running") || line.contains("app is running")
                                  ? "请退出独立运行的 ProxyBridge，再重试" : "扩展未就绪，请检查系统授权后重试")
                        return
                    }
                }
            } catch {
                if self.process === task { self.stop("无法读取 ProxyBridge 状态") }
                return
            }
            if self.process === task { self.stop("ProxyBridge 已停止，规则失效") }
        }
    }

    static func rulesConfirmed(_ line: String) -> Bool {
        line == "Profile \"ClaudeGuard\": 0 proxies, 2 rules applied"
    }

    func authorize(_ port: UInt16) {
        let previous = gate.upstream
        gate.authorize(online ? port : 0)
        if previous != gate.upstream { changed() }
    }

    func stop(_ reason: String, restart: Bool = false) {
        starting = false
        rulesLoaded = false
        gate.stop()
        if let process, process.isRunning {
            retiring = process
            process.terminationHandler = { [weak self] task in
                DispatchQueue.main.async {
                    guard let self, self.retiring === task else { return }
                    self.retiring = nil
                    if restart { self.start() }
                    self.changed()
                }
            }
            process.terminate()
        }
        process = nil
        message = reason
    }
}
