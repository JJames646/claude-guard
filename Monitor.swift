import Foundation

// 按 AI NetGuard 的统计周期汇总。只落盘日总量，连接明细和秒级采样均留在内存。
struct TrafficLog {
    struct Sample: Identifiable {
        let id: Date
        let up, down: Double
    }

    struct Day: Codable, Identifiable {
        let id: Date
        var up: UInt64 = 0
        var down: UInt64 = 0
    }

    private let defaults: UserDefaults?
    private(set) var recent: [Sample] = []
    private(set) var daily: [Day] = []

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: "dailyTraffic"),
           let records = try? PropertyListDecoder().decode([Day].self, from: data) {
            daily = records
        }
    }

    mutating func record(up: UInt64, down: UInt64, seconds: Double, at now: Date = .now) {
        recent.removeAll { now.timeIntervalSince($0.id) >= 60 }
        recent.append(Sample(id: now, up: Double(up) / seconds, down: Double(down) / seconds))
        guard up > 0 || down > 0 else { return }
        let date = Calendar.current.startOfDay(for: now)
        if daily.last?.id != date {
            daily.append(Day(id: date))
            daily = Array(daily.suffix(90))
        }
        daily[daily.count - 1].up += up
        daily[daily.count - 1].down += down
        defaults?.set(try? PropertyListEncoder().encode(daily), forKey: "dailyTraffic")
    }
}

enum Drill: String, CaseIterable {
    case disconnect = "代理断开"
    case mismatch = "出口变化"
    case pause = "手动暂停"

    // 与 AI NetGuard 的演练一样，只操作这次创建的临时进程。
    private func testSuspension() -> Bool {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        do { try child.run() } catch { return false }
        let pid = child.processIdentifier
        defer {
            if child.isRunning {
                Darwin.kill(pid, SIGCONT)
                child.terminate()
            }
            child.waitUntilExit()
        }
        func stopped() -> Bool? {
            Route.output("/bin/ps", ["-p", String(pid), "-o", "state="])?.hasPrefix("T")
        }
        guard let held = DisconnectProtection.Suspension(pid), stopped() == true else { return false }
        return held.resume() && stopped() == false
    }

    func run(mode: GuardMode) -> [String] {
        var policy = NetworkPolicy()
        var protection = DisconnectProtection()
        policy.renew(3810)
        _ = protection.shouldProtect(active: true, ready: true, disconnected: false)
        let mismatch = LocalProxy(port: 3810, executable: "/example", pid: "0")
            .mismatch(pinned: "/example", digest: Route.fingerprint("192.0.2.1"), ip: "192.0.2.2")
        let lost = self == .disconnect || (self == .mismatch && mismatch != nil)
        let freeze = protection.shouldProtect(active: self != .pause, ready: false, disconnected: lost)
        let revoked = (lost || self == .pause) && policy.renew(0)
        let blocked = !policy.permits(host: "127.0.0.1", destination: 3810, tcp: true)
        return [revoked && blocked ? "撤销转发许可" : "转发许可未撤销",
                freeze ? (testSuspension() ? "测试进程已冻结并恢复" : "测试进程冻结或恢复失败") : "保持进程运行",
                mode == .system ? "系统规则有效时拦截直连" : "代理模式不拦截直连"]
    }
}
