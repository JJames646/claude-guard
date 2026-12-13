import Foundation
import Network

// 仅显式运行，要求已授权的 ProxyBridge。规则目标限定为两个临时客户端。
@main struct SystemCheck {
    enum Failure: Error { case timeout(String) }

    static func wait(_ label: String, seconds: Double = 8, until done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard done() else { throw Failure.timeout(label) }
        print("PASS", label)
    }

    static func main() {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--probe",
           let port = UInt16(CommandLine.arguments[2]) {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            var endpoint = sockaddr_in()
            endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            endpoint.sin_family = sa_family_t(AF_INET)
            endpoint.sin_addr.s_addr = inet_addr("127.0.0.1")
            endpoint.sin_port = port.bigEndian
            alarm(4)
            let result = withUnsafePointer(to: &endpoint) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            var bytes = [UInt8](repeating: 0, count: 3)
            let read = result == 0 ? recv(fd, &bytes, 3, MSG_WAITALL) : -1
            let ok = read == 3 && bytes == Array("ok\n".utf8)
            close(fd)
            exit(ok ? 0 : 1)
        }
        guard CommandLine.arguments.last == "--local-system-test" else { return }
        do { try exercise() } catch { print("FAIL", error); exit(1) }
    }

    static func exercise() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let programs = try ["GuardProbeA", "GuardProbeB"].map { name in
            let isApp = name == "GuardProbeA"
            let target = directory.appendingPathComponent(name + (isApp ? ".app" : ""))
            let file = isApp ? target.appendingPathComponent("Contents/MacOS/\(name)") : target
            if isApp {
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let info = ["CFBundleIdentifier": "local.test.guardprobe", "CFBundleExecutable": name, "CFBundlePackageType": "APPL"]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: target.appendingPathComponent("Contents/Info.plist"))
            }
            try fm.copyItem(at: Bundle.main.executableURL!, to: file)
            guard var item = GuardTarget.candidate(target) else { throw Failure.timeout("临时程序路径") }
            item.enabled = true
            return item
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let echo = try NWListener(using: params)
        var received = 0
        echo.newConnectionHandler = { connection in
            received += 1
            connection.start(queue: .main)
            connection.send(content: Data("ok\n".utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
        var ready = false
        echo.stateUpdateHandler = { state in if case .ready = state { ready = true } }
        echo.start(queue: .main)
        let bridge = ProxyBridge()
        defer {
            bridge.stop("结束")
            echo.cancel()
            try? wait("测试规则完全退出") { bridge.canStart }
        }
        bridge.changed = { [weak bridge] in print(bridge?.message ?? "") }
        try wait("本机测试服务已启动") { ready && echo.port != nil }
        let local = echo.port!.rawValue
        bridge.gate.requestProbe = { [weak bridge] in bridge?.gate.verified(port: local) }
        func run(_ selected: [GuardTarget], port: UInt16) throws -> [Int32] {
            let clients = try selected.map { item in
                let client = Process()
                client.executableURL = item.isApp ? Bundle(url: item.url)?.executableURL : item.url
                client.arguments = ["--probe", String(port)]
                try client.run()
                return client
            }
            defer { for client in clients where client.isRunning { client.terminate() } }
            try wait("本机测试客户端退出") {
                bridge.authorize(local)
                return clients.allSatisfy { !$0.isRunning }
            }
            return clients.map(\.terminationStatus)
        }
        let baseline = try run(programs, port: local)
        try wait("未接管时两个测试客户端均可访问本机") { baseline == [0, 0] && received == 2 }
        received = 0
        bridge.configure(programs)
        bridge.refresh()
        bridge.start()
        try wait("双程序系统规则已载入", seconds: 18) { bridge.filtering }
        bridge.authorize(local)
        let allowed = try run(programs, port: bridge.port!)
        try wait("两个进程分别到达受管入口") { allowed == [0, 0] && bridge.gate.counts.admitted == 2 && received == 2 }
        let blocked = try run(programs, port: local)
        try wait("其他本机端口被实际拦截两次") { blocked == [1, 1] && received == 2 && bridge.gate.counts.systemBlocks == 2 }
        bridge.configure([programs[0]])
        try wait("退出旧规则后单独启用首个程序", seconds: 18) { bridge.filtering && bridge.targets.count == 1 }
        let mixed = try run(programs, port: local)
        try wait("停用第二个程序后仅首个仍受限制") { mixed == [1, 0] && received == 3 && bridge.gate.counts.systemBlocks == 3 }
        print("系统实测：放行 \(bridge.gate.counts.admitted)，拦截 \(bridge.gate.counts.systemBlocks)，回传 \(bridge.gate.downloaded) 字节")
    }
}
