import Foundation

enum GuardID {
    static let host = "local.james.claudeguard2"
    static let filter = host + ".filter"
    static let claude = "com.anthropic.claudefordesktop"
    static let publisher = "Q6L2SF6YDW"
    static var team: String { Bundle.main.object(forInfoDictionaryKey: "GuardTeam") as? String ?? "" }
    static var service: String { team + "." + filter + ".control" }

    static func requirement(_ id: String) -> String {
        "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
    }
}

@objc(GuardControl) protocol GuardControl {
    func authorize(_ port: Int, reply: @escaping (Int) -> Void)
}

// 仅为本机代理入口签发短期许可。暂停、进程中断、睡眠及超时均撤销旧连接。
struct NetworkPolicy {
    private(set) var port: UInt16 = 0
    private var expires = ContinuousClock.now

    static func targets(_ id: String, team: String) -> Bool {
        team == GuardID.publisher && (id == GuardID.claude || id.hasPrefix(GuardID.claude + "."))
    }

    func current(at now: ContinuousClock.Instant = .now) -> UInt16 {
        now < expires ? port : 0
    }

    @discardableResult
    mutating func renew(_ requested: Int, at now: ContinuousClock.Instant = .now) -> Bool {
        let next = UInt16(exactly: requested) ?? 0
        let revoke = port != 0 && (port != next || now >= expires)
        port = next
        expires = now.advanced(by: .seconds(4))
        return revoke
    }

    func permits(host: String, destination: UInt16, tcp: Bool, at now: ContinuousClock.Instant = .now) -> Bool {
        tcp && host == "127.0.0.1" && destination > 0 && current(at: now) == destination
    }
}
