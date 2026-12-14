import AppKit
import Network
import ServiceManagement

struct DisconnectProtection {
    private var armed = false

    // 正常就绪后才监测断开；出口查询暂时失败时只停止转发。
    mutating func shouldProtect(active: Bool, ready: Bool, disconnected: Bool) -> Bool {
        guard active else { armed = false; return false }
        if disconnected {
            let wasArmed = armed
            armed = false
            return wasArmed
        }
        if ready { armed = true }
        return false
    }

    static func targets(identifier: String?, path: String?) -> Bool {
        identifier == Route.identifier && path == Route.claude
    }

    // 入口已丢失时，旧进程仍指向失效端口，且重建入口要求 Claude 先退出。
    enum Action { case ignore, suspend, requestExit }
    static func action(mode: GuardMode, managed: Bool, online: Bool) -> Action {
        guard mode == .system || managed else { return .ignore }
        return online ? .suspend : .requestExit
    }

    // 只恢复本次暂停的进程，避免 PID 被重用或接管已由用户暂停的进程。
    struct Suspension {
        let pid: pid_t
        private let started: (UInt64, UInt64)

        private static func status(_ pid: pid_t) -> proc_bsdinfo? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
        }

        init?(_ pid: pid_t) {
            guard pid > 1, pid != getpid(), let info = Self.status(pid),
                  info.pbi_status != SSTOP, Darwin.kill(pid, SIGSTOP) == 0 else { return nil }
            self.pid = pid
            started = (info.pbi_start_tvsec, info.pbi_start_tvusec)
        }

        var current: Bool {
            guard let info = Self.status(pid) else { return false }
            return started == (info.pbi_start_tvsec, info.pbi_start_tvusec)
        }

        func resume() -> Bool { current && Darwin.kill(pid, SIGCONT) == 0 }
    }
}

final class GuardModel: ObservableObject {
    let protection = Protection()
    private var disconnectProtection = DisconnectProtection()
    private let defaults: UserDefaults
    private let path = NWPathMonitor()
    private var timer: Timer?
    private var revision = 0
    private var sleeping = false
    private var inspecting = false
    @Published private(set) var probing = false
    @Published private(set) var latency: Int?
    @Published private(set) var tunnels: [String] = []
    @Published private(set) var primaryTunnel: String?
    @Published private(set) var warnings: [String] = []
    @Published private(set) var targets: [GuardTarget]
    @Published var targetDraft: [GuardTarget]?
    @Published private(set) var installedApps: [GuardTarget] = []
    @Published private(set) var scanningApps = false
    @Published private(set) var discoveryNote = ""
    @Published private(set) var autoScanAI: Bool
    @Published private(set) var autoAddAI: Bool
    private(set) var ignoredAI: Set<String>
    private var nextScan = ContinuousClock.now
    @Published private(set) var readings: [String: AppReading] = [:]
    @Published private(set) var watching = false
    private var sampling = false
    private var nextReading = ContinuousClock.now
    private var launches: [String: NSRunningApplication] = [:]
    private var launching = Set<String>()
    var enabledTargets: [GuardTarget] { targets.filter(\.enabled).sorted { $0.pinned && !$1.pinned } }
    var claudeEnabled: Bool { targets.contains { $0.path == Route.claude && $0.enabled } }
    var managedLaunch: Bool { launches[Route.claude]?.isTerminated == false }
    var anyRunning: Bool { running || !readings.isEmpty || !launching.isEmpty || launches.values.contains { !$0.isTerminated } }
    func launched(_ item: GuardTarget) -> Bool { launches[item.id]?.isTerminated == false }
    func isRunning(_ item: GuardTarget) -> Bool {
        readings[item.id] != nil || launched(item) || launching.contains(item.id) || (item.path == Route.claude && running)
    }
    var mode: GuardMode { protection.bridge?.mode ?? .system }
    var filtering: Bool { mode == .system && protection.online }
    var canSelectMode: Bool {
        guard let bridge = protection.bridge else { return false }
        return !anyRunning && (bridge.canStart || bridge.online)
    }
    private var nextProbe = ContinuousClock.now
    private var deadline = ContinuousClock.now
    private var nextInfo = ContinuousClock.now
    private var infoRevision = 0
    private var samples: [Bool] = []
    private var sampledAt = ContinuousClock.now
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private(set) var traffic = TrafficLog()
    @Published private(set) var rates = (up: 0.0, down: 0.0)
    @Published private(set) var frozen: DisconnectProtection.Suspension?
    private var ip: String?
    private var digest: String?
    @Published var tool: LocalProxy?
    @Published private(set) var proxyApp: URL?
    @Published var pinned: String?
    @Published var target = "尚未确认"
    @Published var info: IPInfo?
    @Published var loadingInfo = false
    @Published var actual = "等待检测"
    @Published var checked: Date?
    @Published var issue: String?
    @Published var running = false
    @Published var paused: Bool
    @Published var automatic: Bool
    @Published var login = SMAppService.mainApp.status == .enabled
    @Published var loginNote = ""
    @Published var alerts = !UserDefaults.standard.bool(forKey: "mute")
    @Published var events = UserDefaults.standard.stringArray(forKey: "events") ?? []
    var refreshIcon: (() -> Void)?
    var notify: (() -> Void)?
    var visible: () -> Bool = { false }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        autoScanAI = defaults.object(forKey: "autoScanAI") as? Bool ?? true
        autoAddAI = defaults.object(forKey: "autoAddAI") as? Bool ?? true
        ignoredAI = Set(defaults.stringArray(forKey: "ignoredAI") ?? [])
        targets = protection.bridge == nil ? [.claude] : GuardTarget.load(defaults)
        let auto = defaults.object(forKey: "automatic") as? Bool ?? true
        automatic = auto
        paused = !auto || defaults.bool(forKey: "manualPause")
        pinned = defaults.string(forKey: "tool")
        digest = defaults.string(forKey: "digest")
        target = defaults.string(forKey: "mask") ?? "尚未确认"
        if defaults.string(forKey: "guardMode") == GuardMode.proxy.rawValue {
            protection.bridge?.select(.proxy)
        }
        protection.bridge?.configure(targets)
        protection.bridge?.gate.requestProbe = { [weak self] in
            guard let self else { return }
            guard self.ready, let tool = self.tool else { self.protection.send(0); return }
            self.probe(tool)
        }
        protection.changed = { [weak self] in
            self?.checkDisconnect()
            self?.objectWillChange.send()
            self?.refreshIcon?()
        }
    }

    func setDiscovery(scan: Bool, add: Bool) {
        autoScanAI = scan
        autoAddAI = add
        defaults.set(scan, forKey: "autoScanAI")
        defaults.set(add, forKey: "autoAddAI")
        discoveryNote = ""
        if scan { scanApps() }
    }

    func scanApps(manual: Bool = false) {
        guard protection.bridge != nil, !scanningApps, manual || autoScanAI else { return }
        nextScan = .now.advanced(by: .seconds(30))
        scanningApps = true
        DispatchQueue.global(qos: .utility).async {
            let apps = GuardTarget.scan()
            DispatchQueue.main.async {
                self.scanningApps = false
                if manual || self.autoScanAI { self.acceptScan(apps) }
            }
        }
    }

    func acceptScan(_ apps: [GuardTarget]) {
        if installedApps != apps { installedApps = apps }
        guard autoScanAI, autoAddAI else { return }
        let selection = GuardTarget.discovered(apps, current: targets, excluding: ignoredAI)
        guard selection != targets else { discoveryNote = ""; return }
        // 避免用后台结果覆盖草稿；有运行中的受管进程时不卸载正在生效的规则。
        if targetDraft != nil {
            discoveryNote = "保存或撤销更改后再更新应用列表"
            return
        }
        if let issue = saveTargets(selection, discovered: true) {
            discoveryNote = "待更新：\(issue)"
            return
        }
        discoveryNote = ""
        log("已自动更新 AI 应用列表")
    }

    func saveTargets(_ selection: [GuardTarget], discovered: Bool = false) -> String? {
        guard let bridge = protection.bridge, bridge.online || bridge.canStart else { return "请等待通道切换完成" }
        guard Set(selection.map(\.id)).count == selection.count, selection.allSatisfy(\.valid) else {
            return "存在无效或重复的路径，请重新选择"
        }
        let active = selection.filter(\.enabled)
        if active.contains(where: { target in
            target.path == tool?.appPath || tool.map { target.owns($0.executable) } == true
        }) { return "不能接管当前代理工具" }
        let changed = Set(active.map(\.id)) != Set(enabledTargets.map(\.id))
        if changed && bridge.online {
            if mode == .system {
                if anyRunning || !AppReading.owners(enabledTargets + active, paths: AppReading.executables()).isEmpty {
                    return "请先退出受管应用，再应用系统规则"
                }
            } else if enabledTargets.contains(where: { old in
                !active.contains(where: { $0.id == old.id }) && (launched(old) || launching.contains(old.id))
            }) { return "请先退出要移除的受管应用" }
        }
        do { try GuardTarget.save(selection, to: defaults) } catch { return "无法保存应用列表" }
        if !discovered { ignoredAI.formUnion(targets.filter(\.isAI).map(\.discoveryKey)) }
        ignoredAI.formUnion(selection.filter { $0.isAI && !$0.enabled }.map(\.discoveryKey))
        ignoredAI.subtract(active.map(\.discoveryKey))
        defaults.set(ignoredAI.sorted(), forKey: "ignoredAI")
        targets = selection
        if changed {
            readings = [:]
            nextReading = .now
            if !claudeEnabled { running = false }
            bridge.configure(selection)
        }
        return nil
    }

    func refreshReadings() {
        guard !sampling else { return }
        sampling = true
        let selection = targets
        DispatchQueue.global(qos: .utility).async {
            let result = AppReading.collect(selection)
            DispatchQueue.main.async {
                self.sampling = false
                guard selection == self.targets else { return }
                if self.readings != result { self.readings = result }
            }
        }
    }

    var ready: Bool {
        guard let tool, !paused, !sleeping, .now < deadline, issue == nil else { return false }
        return protection.online && protection.authorizedPort == tool.port
    }
    var title: String {
        if frozen != nil { return "Claude 已冻结" }
        if mode == .proxy { return paused ? "代理已暂停" : ready ? "仅代理转发" : "代理未就绪" }
        if !protection.online { return "未保护" }
        if paused { return "通道已暂停" }
        if protection.bridge != nil { return ready ? "代理通道已就绪" : "转发已关闭" }
        return ready ? "代理通道已授权" : "暂未放行"
    }
    var detail: String {
        if !protection.online { return protection.message }
        if mode == .proxy {
            return running && !managedLaunch ? "Claude 非本次 Guard 启动，接入未确认" : "仅管理经本机入口的连接，不能阻止直连"
        }
        if paused { return "正在拒绝受管的新连接" }
        if let issue { return issue }
        if protection.bridge != nil && ready { return "ProxyBridge 已载入规则 · \(enabledTargets.count) 个应用" }
        return ready ? "已识别的 Claude 连接仅允许本机代理" : "等待出口核对和系统过滤确认"
    }
    var symbol: String { mode == .proxy ? "network" : ready ? "checkmark.shield.fill" : "exclamationmark.shield" }
    var menuLabel: String {
        let name = mode == .system ? "过滤" : "代理"
        if frozen != nil { return "\(name) · 已冻结" }
        if !protection.online { return "\(name) · 未开启" }
        if paused { return "\(name) · 已暂停" }
        if !ready { return probing ? "\(name) · 核验中" : "\(name) · 未放行" }
        return "\(name)中 ↑\(ByteFormatter.compactSpeed(rates.up)) ↓\(ByteFormatter.compactSpeed(rates.down))"
    }
    var score: String {
        guard !samples.isEmpty else { return "待测" }
        return "\(samples.filter { $0 }.count * 100 / samples.count)% · \(samples.count) 次"
    }
    var canPin: Bool { tool != nil && ip != nil && ContinuousClock.now < deadline }
    var exitVerification: String {
        guard canPin, let ip else { return "未核实" }
        guard let digest else { return "待确认" }
        return Route.fingerprint(ip) == digest ? "一致" : "不匹配"
    }

    // 三步向导和体检共用实测项；分值只表示桌面通道配置，不是 IP 或账号风险。
    var exitMatched: Bool { canPin && issue == nil && pinned == tool?.executable }
    var channelChecks: [(label: String, passed: Bool, points: Int)] {
        [
            ("本机代理监听", tool != nil, 15),
            ("TUN 为主网络接口", primaryTunnel != nil, 15),
            ("出口实时核验", canPin, 15),
            ("工具与已确认出口匹配", exitMatched, 15),
            (mode == .system ? "系统过滤规则已载入" : "本机代理入口已启动", protection.online, 20),
            ("通道允许转发", ready, 20)
        ]
    }
    var channelScore: Int { channelChecks.reduce(0) { $0 + ($1.passed ? $1.points : 0) } }

    func log(_ text: String, warning: Bool = false) {
        if warning {
            let time = Date.now.formatted(date: .numeric, time: .standard)
            warnings = Array((["\(time)   \(text)"] + warnings).prefix(50))
        }
        events = Array((["\(Date.now.formatted(date: .omitted, time: .standard))   \(text)"] + events).prefix(50))
        defaults.set(events, forKey: "events")
    }

    func clearWarnings() { warnings.removeAll() }

    func recheck() {
        primaryTunnel = Route.primaryTunnel()
        nextProbe = .now
        nextInfo = .now
        tick()
    }

    func selectMode(_ next: GuardMode) {
        guard next != mode, canSelectMode, let bridge = protection.bridge,
              AppReading.owners(enabledTargets, paths: AppReading.executables()).isEmpty else { return }
        setPaused(true)
        bridge.select(next)
        defaults.set(mode.rawValue, forKey: "guardMode")
        log("已选择\(mode.title)，通道已暂停")
        refreshIcon?()
    }

    func enableChannel() {
        if let bridge = protection.bridge, !bridge.online {
            bridge.refresh()
            guard (!anyRunning && bridge.installed) || mode == .proxy else { return }
            bridge.start()
        } else if protection.canActivate && !running {
            protection.activate()
        }
        setPaused(false)
    }

    private func syncLogin() {
        let state = SMAppService.mainApp.status
        if login != (state == .enabled) { login = state == .enabled }
        if state == .requiresApproval { loginNote = "前往系统设置允许登录项" }
        else if login { loginNote = "" }
    }

    func setLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        loginNote = ""
        do {
            if enabled && service.status != .enabled && service.status != .requiresApproval { try service.register() }
            if !enabled && service.status != .notRegistered { try service.unregister() }
        } catch { loginNote = "无法更改登录项，请检查系统设置" }
        syncLogin()
    }

    func setAutomatic(_ value: Bool) {
        automatic = value
        defaults.set(value, forKey: "automatic")
        if value { protection.bridge?.restore() }
        setPaused(!value)
    }

    func setPaused(_ value: Bool) {
        paused = value
        defaults.set(value, forKey: "manualPause")
        reset(value ? "手动暂停" : nil)
        tick()
    }

    // 确认框停留期间若出口或代理变动，不把新的出口当作用户刚确认的目标。
    var pinSnapshot: String? {
        guard canPin, let tool, let ip else { return nil }
        return "\(mode.rawValue):\(tool.executable):\(tool.port):\(tool.pid):\(Route.fingerprint(ip))"
    }

    func pinCurrent(snapshot: String, enable: Bool) {
        guard snapshot == pinSnapshot else {
            log("确认期间通道变化，请重新核对", warning: true)
            recheck()
            return
        }
        guard canPin, let tool, let ip else { return }
        pinned = tool.executable
        digest = Route.fingerprint(ip)
        target = Route.mask(ip)
        defaults.set(pinned, forKey: "tool")
        defaults.set(digest, forKey: "digest")
        defaults.set(target, forKey: "mask")
        log("已确认当前工具和出口")
        reset(nil)
        if enable { enableChannel() } else { tick() }
    }

    func start() {
        watching = true
        protection.start(automatic: automatic)
        path.pathUpdateHandler = { [weak self] network in
            self?.tunnels = Set(network.availableInterfaces.map(\.name).filter { $0.hasPrefix("utun") }).sorted()
            self?.primaryTunnel = Route.primaryTunnel()
            self?.reset(nil, disconnected: network.status == .unsatisfied)
            self?.tick()
        }
        path.start(queue: .main)
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    @objc private func sleep() { sleeping = true; reset(nil) }
    @objc private func wake() { sleeping = false; reset(nil); tick() }

    private func checkDisconnect(disconnected: Bool = false) {
        if let frozen, !frozen.current { self.frozen = nil }
        if ready && !disconnected { resumeClaude() }
        guard disconnectProtection.shouldProtect(active: !paused && !sleeping, ready: ready,
                disconnected: disconnected || !protection.online), frozen == nil else { return }
        protection.send(0)
        guard claudeEnabled, let app = NSRunningApplication.runningApplications(withBundleIdentifier: Route.identifier).first(where: {
            DisconnectProtection.targets(identifier: $0.bundleIdentifier, path: $0.bundleURL?.standardizedFileURL.path)
        }) else { return }
        let action = DisconnectProtection.action(mode: mode, managed: managedLaunch && launches[Route.claude] == app,
                                                 online: protection.online)
        guard action != .ignore else { return }
        guard Route.verifyClaude(), !app.isTerminated,
              NSRunningApplication(processIdentifier: app.processIdentifier) == app else {
            log("通道断开，未能核实 Claude 实例", warning: true)
            return
        }
        if action == .requestExit {
            let reason = mode == .system ? "过滤规则失效" : "本机入口失效"
            log(reason + (app.terminate() ? "，已请求 Claude 正常退出" : "，Claude 退出请求失败"), warning: true)
        } else {
            frozen = DisconnectProtection.Suspension(app.processIdentifier)
            log(frozen == nil ? "已停止转发，未能冻结 Claude" : "已停止转发并冻结 Claude 主进程", warning: true)
        }
    }

    private func resumeClaude() {
        guard let frozen, frozen.resume() else { return }
        self.frozen = nil
        log("已恢复 Claude 主进程")
    }

    private func reset(_ reason: String?, disconnected: Bool = false) {
        let wasOpen = ready
        revision += 1
        deadline = .now
        nextProbe = .now
        nextInfo = .now
        ip = nil
        info = nil
        loadingInfo = false
        checked = nil
        latency = nil
        actual = "未核实"
        protection.send(0)
        checkDisconnect(disconnected: disconnected)
        if let reason, issue != reason { log(reason, warning: !paused && (disconnected || wasOpen || reason == "无法核实出口")) }
        issue = reason
        if wasOpen && alerts && reason != nil { notify?() }
        refreshIcon?()
    }

    func stop() {
        watching = false
        timer?.invalidate()
        sleeping = true
        path.cancel()
        reset(nil)
        resumeClaude()
        protection.disconnect()
    }

    func openClaude() {
        openTarget(.claude)
    }

    func openTarget(_ item: GuardTarget) {
        guard ready, item.isApp, item.valid, enabledTargets.contains(where: { $0.id == item.id }),
              !isRunning(item), let tool, Route.discover() == tool, ready,
              item.path != Route.claude || Route.verifyClaude(),
              let identifier = Bundle(url: item.url)?.bundleIdentifier,
              NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty else {
            log("应用未就绪或已经在运行，未重复启动", warning: true)
            return
        }
        let gate = protection.bridge?.port
        guard protection.bridge == nil || gate != nil else { return }
        let config = Self.launchConfig(tool, via: gate)
        if item.path != Route.claude && !FileManager.default.fileExists(atPath: item.path + "/Contents/Frameworks/Electron Framework.framework") {
            config.arguments = []
        }
        launching.insert(item.id)
        NSWorkspace.shared.openApplication(at: item.url, configuration: config) {
            [weak self] application, error in
            DispatchQueue.main.async {
                self?.launching.remove(item.id)
                if let error { self?.log(error.localizedDescription, warning: true) }
                else if application?.bundleURL.flatMap(GuardTarget.realPath) == item.path {
                    self?.launches[item.id] = application
                    self?.refreshReadings()
                }
            }
        }
    }

    static func launchConfig(_ tool: LocalProxy, via gate: UInt16? = nil) -> NSWorkspace.OpenConfiguration {
        let config = NSWorkspace.OpenConfiguration()
        let address = "http://127.0.0.1:\(gate ?? tool.port)"
        // 仅设置此次启动的进程环境，不能据此认定应用使用了代理。
        config.arguments = ["--proxy-server=\(address)"]
        config.environment = ["HTTP_PROXY": address, "HTTPS_PROXY": address,
                              "http_proxy": address, "https_proxy": address,
                              "NO_PROXY": "", "no_proxy": ""]
        return config
    }

    func tick() {
        protection.expireIfNeeded()
        checkDisconnect()
        if let gate = protection.bridge?.gate {
            let now = ContinuousClock.now
            let seconds = sampledAt.duration(to: now) / .seconds(1)
            if seconds >= 0.5 {
                let up = gate.uploaded - sent, down = gate.downloaded - received
                traffic.record(up: up, down: down, seconds: seconds)
                rates = (Double(up) / seconds, Double(down) / seconds)
                (sampledAt, sent, received) = (now, gate.uploaded, gate.downloaded)
                refreshIcon?()
            }
        }
        syncLogin()
        let live = claudeEnabled && !NSRunningApplication.runningApplications(withBundleIdentifier: Route.identifier).isEmpty
        if live != running { running = live }
        if !sleeping && autoScanAI && ContinuousClock.now >= nextScan { scanApps() }
        if !sleeping && ContinuousClock.now >= nextReading {
            nextReading = .now.advanced(by: .seconds(3))
            refreshReadings()
        }
        guard !sleeping, !inspecting else { return }
        if paused && !visible() { protection.send(0); return }
        inspecting = true
        let stamp = revision
        DispatchQueue.global(qos: .utility).async {
            let found = Route.discover()
            DispatchQueue.main.async {
                self.inspecting = false
                guard stamp == self.revision else { return }
                self.inspect(found)
            }
        }
    }

    private func inspect(_ found: LocalProxy?) {
        // 进程提示仅用于展示。多个候选或没有端口归属时，绝不据此授权。
        var app = found?.appPath.map { URL(fileURLWithPath: $0) }
        if app == nil {
            let clients = NSWorkspace.shared.runningApplications.compactMap(\.bundleURL).filter { url in
                let name = url.deletingPathExtension().lastPathComponent.lowercased()
                let clash = name.contains("clash") || name == "mihomo party"
                if let found {
                    return found.name == "Clash" ? clash : name == found.name.lowercased()
                }
                return clash || name == "shadowrocket"
            }
            if clients.count == 1 { app = clients[0] }
        }
        if app != proxyApp { proxyApp = app }
        if found != tool {
            reset("代理发生变化，重新检测")
            tool = found
            samples.removeAll()
        }
        guard let found else {
            if issue != "未检测到可用的本机 HTTP 代理" { reset("未检测到可用的本机 HTTP 代理", disconnected: true) }
            else { protection.send(0) }
            return
        }
        if ip != nil && ContinuousClock.now >= deadline { reset("出口核对已过期") }
        protection.send(!paused && issue == nil && ip != nil ? found.port : 0)
        if ContinuousClock.now >= nextProbe { probe(found) }
    }

    func prepareSetup(_ completion: @escaping (String?) -> Void) {
        guard let tool, !probing, !anyRunning, !enabledTargets.isEmpty else { completion(nil); return }
        primaryTunnel = Route.primaryTunnel()
        nextInfo = .now
        probe(tool, setup: completion)
    }

    private func probe(_ found: LocalProxy, setup: ((String?) -> Void)? = nil) {
        guard !probing else { return }
        probing = true
        let stamp = revision
        let modeAtStart = mode
        let gate = protection.bridge?.gate
        let preflight = gate?.verifying == true
        if preflight { objectWillChange.send() }
        DispatchQueue.global(qos: .utility).async {
            let start = ContinuousClock.now
            let value = Route.probe(via: found.port)
            let elapsed = Int(start.duration(to: .now) / .milliseconds(1))
            let current = Route.discover()
            DispatchQueue.main.async {
                self.probing = false
                defer {
                    if let setup {
                        let valid = stamp == self.revision && self.mode == modeAtStart && !self.anyRunning
                        setup(valid ? self.pinSnapshot : nil)
                    }
                }
                guard stamp == self.revision else { return }
                guard current == found else {
                    self.reset("代理发生变化，重新检测", disconnected: current == nil)
                    return
                }
                self.latency = elapsed
                self.record(value, via: found)
                guard self.ready, let gate, gate.verifying else { return }
                // 定时探测中途到达的新连接必须另起一次核验。
                if preflight { gate.verified(port: found.port) }
                else { self.probe(found) }
            }
        }
    }

    private func record(_ value: String?, via found: LocalProxy) {
        samples = Array((samples + [value != nil]).suffix(20))
        guard let value else {
            reset("无法核实出口")
            nextProbe = .now.advanced(by: .seconds(5))
            return
        }
        if ip != value { info = nil; nextInfo = .now }
        checked = .now
        ip = value
        actual = Route.mask(value)
        nextProbe = .now.advanced(by: .seconds(15))
        deadline = .now.advanced(by: .seconds(22))
        let previous = issue
        issue = found.mismatch(pinned: pinned, digest: digest, ip: value)
        protection.send(issue == nil && !paused ? found.port : 0)
        checkDisconnect(disconnected: issue != nil)
        if previous != issue {
            log(issue ?? "出口核对通过", warning: issue != nil && digest != nil)
            if issue != nil && alerts && !paused { notify?() }
        }
        refreshIcon?()
        guard ContinuousClock.now >= nextInfo else { return }
        nextInfo = .now.advanced(by: .seconds(600))
        infoRevision += 1
        let stamp = infoRevision
        loadingInfo = true
        Task { @MainActor in
            let details = await Route.info(via: found.port, matching: value)
            guard self.infoRevision == stamp, self.ip == value else { return }
            self.info = details
            self.loadingInfo = false
        }
    }
}
