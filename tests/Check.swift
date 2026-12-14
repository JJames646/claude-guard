import Foundation
import Network

@main struct Check {
    static func check(_ ok: Bool, _ name: String) {
        guard ok else { print("FAIL \(name)"); exit(1) }
        print("PASS \(name)")
    }

    static func checkDisconnect() throws {
        var policy = DisconnectProtection()
        func update(active: Bool = true, ready: Bool = false, lost: Bool = false) -> Bool {
            policy.shouldProtect(active: active, ready: ready, disconnected: lost)
        }
        check(!update(lost: true), "冷启动无代理不冻结应用")
        check(!update(ready: true) && !update(), "正常就绪及临时核对失败不冻结")
        check(update(lost: true) && !update(lost: true), "断开只触发一次保护")
        check(!update(ready: true) && update(lost: true), "重新就绪后再次断开可触发")
        check(!update(ready: true) && !update(active: false, lost: true) && !update(lost: true),
              "手动暂停、休眠或停止后清除保护条件")
        check(DisconnectProtection.action(mode: .proxy, managed: false, online: false) == .ignore &&
              DisconnectProtection.action(mode: .proxy, managed: false, online: true) == .ignore,
              "代理模式不干预从桌面独立启动的 Claude")
        for mode in GuardMode.allCases {
            check(DisconnectProtection.action(mode: mode, managed: true, online: true) == .suspend &&
                  DisconnectProtection.action(mode: mode, managed: true, online: false) == .requestExit,
                  "\(mode.title)上游丢失暂停，入口失效请求正常退出")
        }
        check(DisconnectProtection.targets(identifier: GuardID.claude, path: Route.claude), "仅匹配指定 Claude 主程序")
        check(!DisconnectProtection.targets(identifier: "com.openai.codex", path: Route.claude)
              && !DisconnectProtection.targets(identifier: GuardID.claude + ".helper", path: Route.claude)
              && !DisconnectProtection.targets(identifier: GuardID.claude, path: "/tmp/Claude.app"),
              "其他应用、辅助进程和不同路径不受干预")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["10"]
        try child.run()
        let pid = child.processIdentifier
        let held = DisconnectProtection.Suspension(pid)
        func stopped() -> Bool {
            Route.output("/bin/ps", ["-p", String(pid), "-o", "state="])?.hasPrefix("T") == true
        }
        let paused = stopped()
        let untouched = DisconnectProtection.Suspension(pid) == nil
        let resumed = held?.resume() == true && !stopped()
        if child.isRunning {
            if !resumed { Darwin.kill(pid, SIGCONT) }
            child.terminate()
        }
        child.waitUntilExit()
        check(paused && untouched, "真正冻结测试子进程，不接管已经暂停的进程")
        check(resumed && held?.resume() == false, "恢复原进程，退出后不再发送恢复信号")
    }

    static func checkApplications() throws {
        let suite = "Guard.Test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        check(GuardTarget.load(defaults) == [.claude], "首次扫描前的默认应用为 Claude")
        var first = GuardTarget(path: "/usr/bin/curl", enabled: true)
        var second = GuardTarget(path: "/usr/bin/nc", enabled: true, pinned: true)
        let disabled = GuardTarget(path: "/bin/sleep")
        try GuardTarget.save([first, second, disabled], to: defaults)
        check(GuardTarget.load(defaults) == [first, second, disabled], "多选、停用和置顶可跨实例恢复")
        let data = try ProxyBridge.profile(port: 49152, selection: [first, second, disabled])
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let rules = json["proxyRules"] as! [[String: Any]]
        check(rules.count == 2 && rules.allSatisfy { $0["processNames"] as? String == "/usr/bin/curl;/usr/bin/nc" },
              "两条真实规则只包含勾选的可执行文件")
        let bridge = ProxyBridge()
        bridge.configure([first, second, disabled])
        check(bridge.targets.count == 2 && !bridge.online, "选择应用不等于规则已生效")
        first.enabled = false
        bridge.configure([first, second])
        check(bridge.targets == [second], "停用其中一个不移除另一个")
        second.enabled = false
        bridge.configure([second])
        check(bridge.targets.isEmpty && (try? ProxyBridge.profile(port: 4567, selection: [second])) == nil,
              "停用全部应用不产生空范围规则")
        try GuardTarget.save([], to: defaults)
        check(GuardTarget.load(defaults).isEmpty, "清空列表后不默认重新接管")
        for path in ["/bin/sh", "/tmp/Bad;*.app", "/tmp/*", "/tmp/../bin/sleep", "/bin"] {
            check(!GuardTarget(path: path).valid, "拒绝无效或不受管目标 \(path)")
        }
        let installed = GuardTarget.scan()
        check(Set(installed.map(\.id)).count == installed.count && installed.allSatisfy(\.valid),
              "真实应用扫描去重且候选项均有效")
        try checkDiscovery()
        check(!installed.drop(while: \.isAI).contains(where: \.isAI), "AI 应用排列优先")
        check(AppReading.resolveCLI("/bin/sleep")?.name == "sleep" && AppReading.resolveCLI("sleep 10") == nil,
              "仅接受程序，不接受含参数的命令")
        let owners = AppReading.owners([.claude, disabled], paths: [
            31: Route.claude + "/Contents/MacOS/Claude", 32: Route.claude + "/Contents/Frameworks/Helper",
            33: Route.claude + ".other/Contents/MacOS/Claude", 34: "/bin/sleep"
        ])
        let samples = AppReading.parse(",bytes_in,bytes_out,\nClaude.31,11,7,\nX.Y.32,3,8,\nX.Y.32,3,8,\nOther.33,100,100,", owners: owners)
        check(owners.count == 2 && samples[Route.claude]?.bytesIn == 14 && samples[Route.claude]?.bytesOut == 15,
              "辅助进程合并、去重、排除相似路径和停用目标")
        check(AppReading.parse("", owners: owners)[Route.claude]?.bytesIn == nil, "无采样不伪造零流量")
        for tag in ["v3.0.9", "3.1", "v3.1.0", "v3.2-beta", "3..2", "v999.invalid"] {
            check(!Release(tag_name: tag, prerelease: false, draft: false, body: nil).newer(than: "3.1.0"), "不误判更新 \(tag)")
        }
        check(Release(tag_name: "v3.10.0", prerelease: false, draft: false, body: nil).newer(than: "3.9.1"),
              "多位版本号按数值比较")
        check(!Release(tag_name: "v4.0", prerelease: true, draft: false, body: nil).newer(than: "3.1.0"),
              "排除预发布")
        let asset = "ClaudeGuard-v3.2.0-macOS-arm64.zip"
        var release = Release(tag_name: "v3.2.0", prerelease: false, draft: false, body: nil)
        check(release.downloadPath == nil, "未上传 ZIP 时不构造失效下载地址")
        release.assets = [.init(name: asset)]
        check(release.newer(than: "3.1.0") && release.downloadPath == "/releases/download/v3.2.0/\(asset)",
              "识别更新并直接下载对应版本应用包")
        try checkConcurrentClients()
    }

    static func checkDiscovery() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Guard.Discovery.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: dir)
        }
        func install(_ name: String, _ id: String) throws {
            let bundle = dir.appendingPathComponent(name + ".app/Contents")
            try fm.createDirectory(at: bundle.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": id, "CFBundleExecutable": name, "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: bundle.appendingPathComponent("Info.plist"))
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bundle.appendingPathComponent("MacOS/" + name))
        }
        try install("ChatGPT", "com.openai.codex")
        try install("Codex", "test.codex")
        try install("Other", "test.other")
        let model = GuardModel(defaults: defaults)
        let initial = GuardTarget.scan(in: [dir, dir])
        model.acceptScan(initial)
        check(initial.count == 3 && Set(model.enabledTargets.map(\.name)) == ["Claude", "ChatGPT", "Codex"],
              "公版自动加入 ChatGPT 和 Codex，非 AI 应用仅供手动选择")
        let gpt = model.targets.first { $0.name == "ChatGPT" }!
        var disabled = model.targets.first { $0.name == "Codex" }!
        disabled.enabled = false
        check(model.saveTargets([.claude, disabled]) == nil, "移除和停用应用")
        let restored = GuardModel(defaults: defaults)
        restored.acceptScan(initial)
        check(restored.targets == [.claude, disabled], "恢复偏好后不会重新添加或启用")
        check(restored.saveTargets(restored.targets + [gpt]) == nil && !restored.ignoredAI.contains("chatgpt"),
              "允许手动恢复本机排除项")
        try install("Cursor", "test.cursor")
        let next = GuardTarget.scan(in: [dir])
        restored.setDiscovery(scan: false, add: true)
        restored.acceptScan(next)
        check(restored.targets.count == 3 && !GuardModel(defaults: defaults).autoScanAI, "关闭扫描后手动刷新不自动添加")
        defaults.set(true, forKey: "autoScanAI")
        defaults.set(false, forKey: "autoAddAI")
        let manual = GuardModel(defaults: defaults)
        manual.acceptScan(next)
        check(manual.installedApps.count == 4 && manual.targets.count == 3, "关闭自动添加仍能扫描")
        defaults.set(true, forKey: "autoAddAI")
        let live = GuardModel(defaults: defaults)
        live.targetDraft = []
        live.acceptScan(next)
        check(live.targets.count == 3 && live.targetDraft == [], "后台扫描不覆盖未保存的编辑")
        live.targetDraft = nil
        live.acceptScan(next)
        live.acceptScan(next)
        check(live.targets.count == 4 && live.enabledTargets.contains { $0.name == "Cursor" } &&
              !live.enabledTargets.contains { $0.name == "Codex" }, "发现新安装应用只加入一次，不影响其他开关")
        let userApps = dir.appendingPathComponent("Applications")
        try fm.createDirectory(at: userApps, withIntermediateDirectories: false)
        try fm.moveItem(at: disabled.url, to: userApps.appendingPathComponent("Codex.app"))
        live.acceptScan(GuardTarget.scan(in: [dir, userApps]))
        check(live.targets.contains { $0.name == "Codex" && $0.path != disabled.path && !$0.enabled },
              "应用迁移目录后更新路径并保留停用状态")
        try fm.removeItem(at: gpt.url)
        live.acceptScan(GuardTarget.scan(in: [dir, userApps]))
        check(!live.targets.contains(gpt) && !live.ignoredAI.contains("chatgpt"), "卸载不等于手动排除")
        try install("ChatGPT", "com.openai.codex")
        live.acceptScan(GuardTarget.scan(in: [dir, userApps]))
        check(live.enabledTargets.contains(gpt), "重新安装后自动恢复")
    }

    static func checkConcurrentClients() throws {
        let clients = [Process(), Process()]
        let stdin = Pipe()
        let gate = LocalGate()
        gate.mode = .proxy
        gate.requestProbe = {}
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: params)
        var accepted = 0
        server.newConnectionHandler = { client in
            accepted += 1
            client.start(queue: .main)
            client.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                client.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: 1024\r\n\r\nping".utf8),
                            completion: .contentProcessed { _ in })
                client.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in client.cancel() }
            }
        }
        server.start(queue: .main)
        defer {
            gate.stop()
            server.cancel()
            for client in clients where client.isRunning { client.terminate(); client.waitUntilExit() }
        }
        var entrance: UInt16?
        try gate.start(ready: { entrance = $0 }, failed: { check(false, "多应用测试入口") })
        func wait(_ label: String, _ condition: () -> Bool) {
            let until = Date().addingTimeInterval(5)
            while !condition() && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            check(condition(), label)
        }
        wait("双进程测试服务启动") { entrance != nil && server.port != nil }
        let port = server.port!.rawValue
        gate.authorize(port)
        clients[0].executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        clients[0].arguments = ["-q", "--noproxy", "*", "--max-time", "18", "http://127.0.0.1:\(entrance!)/"]
        clients[1].executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        clients[1].arguments = ["-w", "18", "127.0.0.1", String(entrance!)]
        clients[1].standardInput = stdin
        for client in clients {
            client.standardError = FileHandle.nullDevice
            client.standardOutput = FileHandle.nullDevice
            try client.run()
        }
        try stdin.fileHandleForWriting.write(contentsOf: Data("ping".utf8))
        wait("两个程序同时等待核验") { gate.waiting == 2 && accepted == 0 }
        gate.verified(port: port)
        wait("双程序真实收发，逐连接统计") {
            accepted == 2 && gate.counts.admitted == 2 && gate.active.values.allSatisfy { $0.uploaded > 0 && $0.downloaded > 0 }
        }
        let targets = clients.map { GuardTarget(path: $0.executableURL!.path, enabled: true) }
        let results = AppReading.collect(targets)
        check(clients.allSatisfy { results[$0.executableURL!.path]?.pids.contains($0.processIdentifier) == true },
              "两个真实进程分别归属所选程序")
        check(targets.allSatisfy { (results[$0.id]?.bytesIn ?? 0) > 0 && (results[$0.id]?.bytesOut ?? 0) > 0 },
              "系统按两个客户端分别返回真实双向字节数")
        check(gate.active.count == 2 && gate.active.values.reduce(0) { $0 + $1.downloaded } == gate.downloaded,
              "通道累计不重复计算应用采样")
        gate.authorize(0)
        wait("撤销后两个端点均断开") { gate.counts.revoked == 2 && gate.connections == 0 }
    }

    static func checkBridge() throws {
        let data = try ProxyBridge.profile(port: 53821)
        let profile = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let rules = profile["proxyRules"] as! [[String: Any]]
        check(profile["dnsEnabled"] as? Bool == false && (profile["proxyConfigs"] as? [Any])?.isEmpty == true,
              "无需 DNS 代理或订阅")
        check(rules.count == 2 && rules.allSatisfy {
            $0["processNames"] as? String == "com.anthropic.claudefordesktop;com.anthropic.claudefordesktop.*;/Applications/Claude.app/*"
            && $0["enabled"] as? Bool == true && $0["includeLocalhost"] as? Bool == true
        }, "两条规则仅针对 Claude 及辅助程序")
        check(rules[0]["action"] as? String == "DIRECT" && rules[0]["protocol"] as? String == "TCP"
              && rules[0]["targetHosts"] as? String == "127.0.0.1" && rules[0]["targetPorts"] as? String == "53821",
              "唯一例外为本机入口 TCP")
        check(rules[1]["action"] as? String == "BLOCK" && rules[1]["protocol"] as? String == "BOTH"
              && rules[1]["targetHosts"] as? String == "*" && rules[1]["targetPorts"] as? String == "*",
              "其余 TCP 和 UDP 请求阻止")
        check(ProxyBridge.rulesConfirmed("Profile \"ClaudeGuard\": 0 proxies, 2 rules applied")
              && !ProxyBridge.rulesConfirmed("Profile \"ClaudeGuard\": 0 proxies, 1 rules applied")
              && !ProxyBridge.rulesConfirmed("Extension: active"), "单独授权或规则不全不可放行")

        let gate = LocalGate()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let echo = try NWListener(using: params)
        var accepted = 0
        echo.newConnectionHandler = { connection in
            accepted += 1
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { bytes, _, _, _ in
                connection.send(content: bytes, completion: .contentProcessed { _ in })
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in connection.cancel() }
            }
        }
        echo.start(queue: .main)
        defer { echo.cancel(); gate.stop() }
        func wait(_ label: String, _ condition: () -> Bool) {
            let limit = Date().addingTimeInterval(4)
            while !condition() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            check(condition(), label)
        }
        var port: UInt16?
        try gate.start(ready: { port = $0 }, failed: { check(false, "建立本机入口") })
        wait("回环测试服务启动") { port != nil && echo.port != nil }
        func connect() -> NWConnection {
            let client = NWConnection(host: "127.0.0.1", port: .init(rawValue: port!)!, using: .tcp)
            client.start(queue: .main)
            client.send(content: Data("ping".utf8), completion: .contentProcessed { _ in })
            return client
        }
        func closed(_ client: NWConnection, _ label: String) {
            var disconnected = false
            client.receive(minimumIncompleteLength: 1, maximumLength: 4) { data, _, end, error in
                disconnected = data == nil && (end || error != nil)
            }
            wait(label) { disconnected }
            client.cancel()
        }
        closed(connect(), "未授权时拒绝转发")
        var probes = 0
        gate.requestProbe = { probes += 1 }
        gate.authorize(echo.port!.rawValue)
        let client = connect()
        wait("新连接先发起核验") { gate.verifying && probes == 1 }
        gate.authorize(echo.port!.rawValue)
        gate.verified(port: 0)
        check(accepted == 0 && gate.verifying && gate.connections == 0, "续期和错误核验均不能放行")
        gate.verified(port: echo.port!.rawValue)
        var received: Data?
        client.receive(minimumIncompleteLength: 4, maximumLength: 4) { data, _, _, _ in received = data }
        wait("核验后本机双向转发") { received == Data("ping".utf8) }
        wait("按方向统计成功转发的字节") { gate.uploaded == 4 && gate.downloaded == 4 }
        check(gate.active.values.first?.uploaded == 4 && gate.active.values.first?.downloaded == 4 &&
              gate.counts.admitted == 1 && gate.history.isEmpty, "活动会话按流记录字节")
        let next = connect()
        wait("第二条连接不复用上一次的结果") { gate.verifying && probes == 2 }
        check(accepted == 1 && gate.connections == 1, "核验期间没有新连接到达上游")
        gate.authorize(0)
        gate.verified(port: echo.port!.rawValue)
        closed(next, "撤销后在途核验不能放行")
        closed(client, "撤销后切断现有连接")
        closed(connect(), "撤销后拒绝新连接")
        check(accepted == 1, "未授权请求未到达上游")
        check(gate.waiting == 0 && gate.active.isEmpty && gate.history.count == 1 &&
              gate.history.first?.revoked == true && gate.history.first?.ended != nil &&
              gate.history.first?.uploaded == 4, "撤销归档且不重复记录")
        check(gate.counts.rejected == 3 && gate.counts.revoked == 1, "待核验拒绝和已放行撤销分别计数")
        gate.countSystemBlock("[10:50:20] TCP Claude -> 127.0.0.1:1234 via Direct")
        gate.countSystemBlock("[10:50:21] TCP Other -> example.org:443 via BLOCK")
        gate.countSystemBlock("ERROR: via BLOCK")
        check(gate.counts.blocked == 3, "不重计入口放行，也不计其他进程或非连接事件")
        let block = "[10:50:22] TCP Claude Helper (Renderer) -> example.org:443 via BLOCK"
        gate.countSystemBlock(block)
        gate.countSystemBlock("[10:50:23] UDP \(GuardID.claude) -> unknown:unknown via BLOCK")
        check(gate.counts.systemBlocks == 2 && gate.counts.blocked == 5, "系统拦截和入口拒绝分开累计")
        gate.mode = .proxy
        gate.countSystemBlock(block)
        closed(connect(), "代理模式拒绝未授权连接")
        check(gate.counts.blocked == 1 && gate.counts.systemBlocks == 0 && gate.counts.admitted == 0,
              "代理模式不计入系统事件")
        gate.mode = .system
        check(gate.counts.blocked == 5 && gate.counts.admitted == 1 && gate.counts.revoked == 1,
              "切回后恢复本次运行的系统过滤计数")

        let bridge = ProxyBridge()
        check(bridge.mode == .system && !bridge.online, "默认系统过滤，不自动降级")
        bridge.select(.proxy)
        check(!bridge.online && !bridge.filtering, "切换为代理后等待启动")
        bridge.start()
        wait("不启动系统扩展也能建立本机代理入口") { bridge.online && bridge.port != nil }
        check(!bridge.filtering && bridge.upstream == 0, "代理运行不冒充系统拦截，默认不转发")
        bridge.authorize(echo.port!.rawValue)
        check(bridge.upstream == echo.port!.rawValue, "代理模式绑定同一个受管入口")
        bridge.select(.system)
        check(bridge.port == nil && bridge.upstream == 0 && !bridge.online && !bridge.filtering,
              "切回系统模式先撤销入口，不能沿用旧的放行状态")
    }

    static func checkMonitor() {
        var log = TrafficLog(defaults: nil)
        let today = Calendar.current.startOfDay(for: Date())
        log.record(up: 6, down: 8, seconds: 2, at: today)
        check(log.recent.last?.up == 3 && log.recent.last?.down == 4, "按实际采样间隔折算速率")
        log.record(up: 4, down: 5, seconds: 1, at: today.addingTimeInterval(1))
        check(log.daily.count == 1 && log.daily[0].up == 10 && log.daily[0].down == 13, "同日流量累计")
        log.record(up: 0, down: 0, seconds: 1, at: today.addingTimeInterval(61))
        check(log.recent.count == 1 && log.daily.count == 1, "秒级图只保留最近一分钟")
        log.record(up: 1, down: 2, seconds: 1, at: Calendar.current.date(byAdding: .day, value: 1, to: today)!)
        check(log.daily.count == 2 && log.daily.last?.up == 1, "跨日重新累计")
        for drill in Drill.allCases {
            let system = drill.run(mode: .system), proxy = drill.run(mode: .proxy)
            check(system[0] == "撤销转发许可" && proxy[0] == system[0] &&
                  system[1] == (drill == .pause ? "保持进程运行" : "测试进程已冻结并恢复") && proxy[1] == system[1],
                  "独立演练：\(drill.rawValue)")
            check(system[2] != proxy[2] && proxy[2] == "代理模式不拦截直连", "演练区分能力边界")
        }
    }

    static func main() async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        check(plist["CFBundleIdentifier"] as? String == GuardID.host, "独立应用标识")
        check(Release.numbers(plist["CFBundleShortVersionString"] as? String ?? "") != nil &&
              plist["CFBundleExecutable"] as? String == "ClaudeGuard3", "版本和应用入口")
        check(plist["GuardRepository"] as? String == "JJames646/claude-guard", "仅从本项目获取安装版本")
        check(plist["LSUIElement"] as? Bool != true, "应用程序列表不隐藏主程序")
        check(plist["ExitMask"] == nil && plist["ExitDigest"] == nil, "包内无私人出口")
        check(NetworkPolicy.targets(GuardID.claude, team: GuardID.publisher), "目标应用")
        check(NetworkPolicy.targets(GuardID.claude + ".helper", team: GuardID.publisher), "辅助进程")
        check(!NetworkPolicy.targets(GuardID.claude + "2", team: GuardID.publisher), "近似标识不匹配")
        check(!NetworkPolicy.targets(GuardID.claude, team: "OTHER"), "其他签名不匹配")
        check(!NetworkPolicy.targets("com.openai.codex", team: GuardID.publisher), "其他应用不匹配")
        var policy = NetworkPolicy()
        let t = ContinuousClock.now
        func allow(_ host: String = "127.0.0.1", _ port: UInt16 = 3810, tcp: Bool = true, after: Int = 0) -> Bool {
            policy.permits(host: host, destination: port, tcp: tcp, at: t.advanced(by: .seconds(after)))
        }
        check(!allow(), "冷启动拒绝")
        policy.renew(3810, at: t)
        check(allow(), "当前本机代理")
        check(!allow("192.0.2.1", 443), "IPv4 直连拒绝")
        check(!allow("2001:db8::1", 443), "IPv6 直连拒绝")
        check(!allow("192.0.2.1"), "端口相同的外网地址拒绝")
        check(!allow("::1") && !allow("127.0.0.2"), "非授权回环地址拒绝")
        check(!allow("127.0.0.1", 8080), "其他代理端口拒绝")
        check(!allow(tcp: false), "UDP 拒绝")
        check(!policy.renew(3810, at: t.advanced(by: .seconds(2))) && allow(after: 5), "正常续期不切断")
        check(!allow(after: 6), "后台失联时到期拒绝")
        check(policy.renew(3810, at: t.advanced(by: .seconds(7))), "过期再授权撤销旧连接")
        check(policy.renew(3990, at: t.advanced(by: .seconds(8))) && !allow(after: 8), "换端口撤销旧连接")
        check(policy.renew(0) && !allow("127.0.0.1", 3990), "暂停撤销许可")
        policy.renew(70000)
        check(policy.current() == 0, "无效端口不放行")
        var settings: [String: Any] = [:]
        check(Route.configuredPort(settings) == nil, "系统代理关闭")
        for scheme in ["HTTP", "HTTPS"] {
            settings[scheme + "Enable"] = 1
            settings[scheme + "Proxy"] = "127.0.0.1"
            settings[scheme + "Port"] = 3810
        }
        check(Route.configuredPort(settings) == 3810, "自动识别非固定端口")
        settings["HTTPSPort"] = 3990
        check(Route.configuredPort(settings) == nil, "不同端口不放行")
        settings["HTTPSPort"] = 3810
        settings["ProxyAutoConfigEnable"] = 1
        check(Route.configuredPort(settings) == nil, "不猜测自动配置脚本")
        let proxy = LocalProxy(port: 3810, executable: "/Applications/Test.app/Contents/MacOS/Helper", pid: "1")
        let expected = "192.0.2.1", digest = Route.fingerprint(expected)
        check(proxy.name == "Test", "设置页与主界面使用同一工具名称")
        check(proxy.appPath == "/Applications/Test.app" &&
              LocalProxy(port: 7897, executable: "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo", pid: "2").name == "Clash Verge",
              "图标使用实际应用包，保留 Clash 客户端名称")
        check(LocalProxy.displayName("/bin/mihomo") == "Clash" &&
              LocalProxy.displayName("/bin/verge-mihomo") == "Clash Verge" &&
              LocalProxy.displayName("/bin/MacPacket") == "Shadowrocket", "识别独立代理内核")
        check(proxy.mismatch(pinned: nil, digest: nil, ip: expected) != nil, "首次出口未确认")
        check(proxy.mismatch(pinned: proxy.executable, digest: digest, ip: expected) == nil, "工具与出口一致")
        check(proxy.mismatch(pinned: "/Other", digest: digest, ip: expected) != nil, "仅工具变更仍拒绝")
        check(proxy.mismatch(pinned: proxy.executable, digest: digest, ip: "192.0.2.2") != nil, "仅出口变更仍拒绝")
        let launch = GuardModel.launchConfig(proxy)
        let guarded = GuardModel.launchConfig(proxy, via: 53821)
        check(guarded.arguments == ["--proxy-server=http://127.0.0.1:53821"]
              && guarded.environment["HTTPS_PROXY"] == "http://127.0.0.1:53821", "从 Guard 启动使用受控入口")
        let address = "http://127.0.0.1:3810"
        check(launch.arguments == ["--proxy-server=\(address)"], "Claude 使用当前代理端口")
        check(["HTTP_PROXY","HTTPS_PROXY","http_proxy","https_proxy"].allSatisfy { launch.environment[$0] == address },
              "辅助进程的代理设置")
        check(launch.environment["NO_PROXY"] == "" && launch.environment["no_proxy"] == "", "不继承代理例外")
        let geo = #"{"ip":"192.0.2.1","success":true,"city":"洛杉矶","connection":{"isp":"Example","asn":64500},"timezone":{"id":"America/Los_Angeles"}}"#
        let report = #"{"ip":"192.0.2.1","city":"Los Angeles","isResidential":true,"fraudScore":0}"#
        let info = IPInfo(geo: geo, reputation: report, matching: expected)
        check(info?.location == "洛杉矶" && info?.provider == "Example" && info?.timezone == "America/Los_Angeles", "地区和时区")
        check(info?.asn == 64500 && IPInfo(geo: nil, reputation: report, matching: expected)?.asn == nil, "仅显示实测运营商 ASN")
        let cloud = geo.replacingOccurrences(of: "Example", with: "Example Hosting LLC")
        let hint = IPInfo(geo: cloud, reputation: nil, matching: expected)
        check(hint?.hostingHint == true && hint?.usage == nil && hint?.risk == nil, "机房线索不冒充属性或风险票")
        let isp = geo.replacingOccurrences(of: "Example", with: "Colorado Telecom")
        let neutral = IPInfo(geo: isp, reputation: nil, matching: expected)
        check(neutral?.hostingHint == false && neutral?.usage == nil, "不按片段误判机房，不把未命中判为住宅")
        check(ByteFormatter.speed(1024) == "1.0 KB/s" && ByteFormatter.total(1_048_576) == "1.0 MB", "实时速率及累计流量单位")
        check([0, 301, 1024, 1_572_864, 128 * 1_048_576, 1_073_741_824].map(ByteFormatter.compactSpeed) ==
              ["0B", "301B", "1K", "1.5M", "128M", "1.0G"],
              "菜单栏上下行单位")
        check(info?.usage == .home && info?.risk == nil, "采用唯一住宅标记，缺失风险不补零")
        check(IPInfo(geo: geo, reputation: report, matching: "192.0.2.2") == nil, "两来源均不匹配时丢弃")
        let other = report.replacingOccurrences(of: expected, with: "192.0.2.2")
        let partial = IPInfo(geo: geo, reputation: other, matching: expected)
        check(partial?.provider == "Example" && partial?.risk == nil && partial?.usage == nil, "不同出口不拼接")
        check(IPInfo(geo: "<html>", reputation: report, matching: expected)?.location == "Los Angeles", "单来源可用")
        check(IPInfo(geo: nil, reputation: nil, matching: expected) == nil, "两来源均不可用")
        for state in ["none", "stale"] {
            let sample = #"{"ip":"192.0.2.1","network":{"usage_type":"IDC"},"evidence_state":"\#(state)","risk":{"score":0,"level":"none"}}"#
            let single = IPInfo(geo: geo, reputation: nil, classification: sample, matching: expected)
            check(single?.risk == nil, "无当前记录的零分不作低风险：\(state)")
            check(single?.usage == .hosting, "单来源属性不受风险缺失影响")
        }
        let pure = #"{"ip":"192.0.2.1","isResidential":true,"isBroadcast":false,"fraudScore":0}"#
        let ip99 = #"{"ip":"192.0.2.1","network":{"usage_type":"IDC"},"evidence_state":"active","risk":{"score":86,"level":"high"}}"#
        let you = #"{"ip":"192.0.2.1","usage_inferred":{"label":"数据中心","source":"datacenter-list"},"geo":{"source":"ip2region"},"native_ip":{"native":true},"ip_score":{"score":55,"level":"high"},"intel_summary":{"sources_available":1}}"#
        let ok = #"{"geo":{"ip":"192.0.2.1"},"ipType":"hosting","nativeType":"native","risk":77,"riskAssessment":{"status":"current","scoreAvailable":true,"safeConclusion":false,"currentSources":["ip-api","ipapi.is"],"staleSources":[],"undatedSources":[],"invalidSources":[]}}"#
        func sample(_ a: String?, _ b: String?, _ c: String?, _ d: String?) -> IPInfo? {
            let decoded = d.flatMap { try? JSONDecoder().decode(IPInfo.IPOK.self, from: Data($0.utf8)) }
            return IPInfo(geo: nil, reputation: a, classification: b, ipyou: c, ipok: decoded, matching: expected)
        }
        let hosting = sample(pure, ip99, you, ok)
        check(hosting?.usage == .hosting && hosting?.quality == .native, "三票机房胜过一票住宅，原生与机房可并存")
        check(hosting?.risk == .high, "三个不同分值按各自高风险等级计票")
        let single = sample(nil, nil, you, nil)
        check(single?.usage == .hosting && single?.quality == .native && single?.risk == .high, "单个有效来源直接显示")
        let two = sample(pure, ip99, you, nil)
        check(two?.usage == .hosting && two?.quality == .native && two?.risk == .high, "两票对一票取多数，两票一致直接显示")
        let split = sample(pure, ip99, nil, nil)
        check(split?.usage == nil && split?.quality == .native && split?.risk == .high, "属性平票不影响另外两项单来源结果")
        let nonHome = pure.replacingOccurrences(of: "true", with: "false")
        check(sample(nonHome, nil, nil, nil)?.usage == nil, "非住宅不是机房票")
        let dyn = ip99.replacingOccurrences(of: "IDC", with: "DYN")
        let home = you.replacingOccurrences(of: "数据中心", with: "家庭宽带")
        check(sample(pure, dyn, you, ok)?.usage == nil, "两票对两票不决")
        let broadcast = sample(pure.replacingOccurrences(of: "false", with: "true"), dyn,
                               home.replacingOccurrences(of: "true", with: "false"),
                               ok.replacingOccurrences(of: #""native""#, with: #""broadcast""#))
        check(broadcast?.usage == .home && broadcast?.quality == .broadcast, "住宅与广播独立表决")
        check(sample(pure, dyn, home, nil)?.usage == .home, "缺一路仍有三个一致来源")
        for (code, label, type, usage) in [("GTW", "企业专线", "business", IPInfo.Usage.business),
                                           ("MOB", "移动网络", "mobile", .mobile)] {
            let result = sample(nonHome, ip99.replacingOccurrences(of: "IDC", with: code),
                                you.replacingOccurrences(of: "数据中心", with: label),
                                ok.replacingOccurrences(of: "hosting", with: type))
            check(result?.usage == usage, "\(label)按明确分类计票")
        }
        let moderate = you.replacingOccurrences(of: "high", with: "medium")
        check(sample(nil, dyn, you.replacingOccurrences(of: "datacenter-list", with: "ipapi.is"), ok)?.usage == nil,
              "聚合站与其上游不重复投票")
        check(sample(pure.replacingOccurrences(of: "false", with: "true"), ip99,
                     you.replacingOccurrences(of: "ip2region", with: "ip-api"), ok)?.quality == nil,
              "质量共用定位源不重复投票")
        check(sample(pure, ip99, moderate, ok.replacingOccurrences(of: "ipapi.is", with: "IP99"))?.risk == nil,
              "聚合风险包含同一评分源时不重复计票")
        check(sample(nil, nil, you.replacingOccurrences(of: ":1}", with: ":0}"), nil)?.risk == nil,
              "没有可用情报的类型推断不能单独作为风险票")
        check(IPInfo.majority([("a",1),("b",1),("c",1),("d",2),("e",2),("f",3)]) == nil, "三票未过半不确认")
        check(IPInfo.majority([("a",1),("c",2),("C",3)]) == 1, "同源矛盾弃票后采用唯一有效结果")
        for source in [ip99, you, ok] {
            let changed = [ip99, you, ok].map { $0 == source ? $0.replacingOccurrences(of: expected, with: "192.0.2.2") : nil }
            let result = sample(pure, changed[0], changed[1], changed[2])
            check(result?.usage == .home && result?.risk == nil, "异出口不参与属性和风险表决")
        }
        check(sample(pure, ip99, "<html>", nil)?.quality == .native, "无效响应不影响唯一有效质量结果")
        check(sample(pure, ip99.replacingOccurrences(of: "active", with: "stale"), nil, nil)?.risk == nil, "过期证据不投票")
        for score in [-1, 0, 101] {
            check(sample(pure, ip99.replacingOccurrences(of: "86", with: String(score)), nil, nil)?.risk == nil, "无效分数 \(score) 不计票")
        }
        check(sample(pure, nil, nil, ok.replacingOccurrences(of: "true", with: "false"))?.risk == nil, "兼容分数不可用不计票")
        let medium = ip99.replacingOccurrences(of: "86", with: "48").replacingOccurrences(of: "high", with: "medium")
        check(sample(pure, medium, moderate, ok.replacingOccurrences(of: "77", with: "50"))?.risk == .medium, "中风险按等级确认")
        check(sample(pure, medium, you, ok)?.risk == .high, "风险两票对一票取多数")
        let low = ip99.replacingOccurrences(of: "86", with: "12").replacingOccurrences(of: "high", with: "low")
        let clean = you.replacingOccurrences(of: "55", with: "18").replacingOccurrences(of: "high", with: "low")
        let safe = ok.replacingOccurrences(of: "77", with: "11").replacingOccurrences(of: "false", with: "true")
        check(sample(pure, low, clean, safe)?.risk == .low, "三个有依据的低风险等级")
        check(sample(pure, nil, nil, safe.replacingOccurrences(of: "current\"", with: "limited\""))?.risk == nil, "有限证据不判低风险")
        check(sample(pure, nil, clean.replacingOccurrences(of: ":1}", with: ":0}"), nil)?.risk == nil, "情报缺失不判低风险")
        let winter = Date(timeIntervalSince1970: 1767225600), summer = Date(timeIntervalSince1970: 1782864000)
        let pacific = TimeZone(secondsFromGMT: -8 * 3600)!
        check(info?.clockMatches(pacific, at: winter) == true && info?.clockMatches(pacific, at: summer) == false, "时区比较考虑夏令时")
        check(info?.clockMatches(TimeZone(identifier: "Asia/Shanghai")!, at: winter) == false, "上海与洛杉矶时差")
        check(hosting?.clockMatches(pacific, at: winter) == nil, "缺少时区不报异常")
        let model = GuardModel()
        check(model.channelChecks.reduce(0) { $0 + $1.points } == 100 && model.channelScore == 0,
              "未检测时向导体检不得报通过")
        model.tool = proxy
        check(model.channelScore == 15 && !model.exitMatched && model.exitVerification == "未核实", "仅识别工具不代表出口和通道已就绪")
        model.tool = nil
        check(model.target == "尚未确认" && model.pinned == nil, "独立测试用户不继承个人出口和工具")
        check(!model.ready && !model.protection.online, "未收到扩展确认不显示已保护")
        check(model.menuLabel == "过滤 · 未开启", "未加载时菜单栏不显示转发中")
        checkMonitor()
        try checkDisconnect()
        try checkApplications()
        try checkBridge()
        if CommandLine.arguments.contains("--live") {
            check(Route.verifyClaude(), "官方应用签名")
            guard let tool = Route.discover() else { check(false, "当前系统代理"); return }
            check(tool.port > 0, "本机代理监听归属")
            guard let ip = Route.probe(via: tool.port) else { check(false, "实际出口探测"); return }
            guard let live = await Route.info(via: tool.port, matching: ip) else { check(false, "查询出口一致性"); return }
            check(live.location != "未知" && live.provider != nil && live.timezone != nil, "地区与出口探测一致")
            check(Route.probe(via: tool.port) == ip, "并行检测前后出口一致")
            let sync = live.clockMatches(.autoupdatingCurrent, at: .now)
            check(sync != nil, "出口时区可比较")
            print("\(live.location) 属性 \(live.usage?.rawValue ?? "待确认") 质量 \(live.quality?.rawValue ?? "待确认")",
                  "风险 \(live.risk?.rawValue ?? "待确认") 时区\(sync == true ? "一致" : "不一致")")
        }
    }
}
