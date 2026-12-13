import Foundation
import Network
import CryptoKit
import SystemConfiguration

struct LocalProxy: Equatable {
    let port: UInt16
    let executable: String
    let pid: String
    var name: String {
        Self.displayName(executable)
    }
    var appPath: String? {
        guard let end = executable.range(of: ".app/") else { return nil }
        return String(executable[..<end.lowerBound]) + ".app"
    }
    static func displayName(_ executable: String) -> String {
        let path = executable.components(separatedBy: ".app/").first ?? executable
        let name = URL(fileURLWithPath: path).lastPathComponent
        if path != executable { return name }
        let lower = name.lowercased()
        if lower == "macpacket" || lower == "shadowrocket" { return "Shadowrocket" }
        if lower.hasPrefix("verge-mihomo") || lower == "clash-verge" { return "Clash Verge" }
        if lower.hasPrefix("mihomo") || lower == "clash" || lower.hasPrefix("clash-") { return "Clash" }
        return name
    }
    func mismatch(pinned: String?, digest: String?, ip: String) -> String? {
        if let pinned, pinned != executable { return "当前工具与设置不符" }
        guard let digest else { return "请在设置中确认当前工具和出口" }
        return Route.fingerprint(ip) == digest ? nil : "当前出口与已确认出口不符"
    }
}

struct IPInfo {
    enum Usage: String {
        case home = "住宅宽带", business = "企业专线", hosting = "数据中心", mobile = "移动网络"
    }
    enum Quality: String { case native = "原生 IP", broadcast = "广播 IP" }
    enum Risk: String { case low = "低风险", medium = "中风险", high = "高风险" }

    let country: String?
    let location: String
    let provider, timezone: String?
    let asn: Int?
    let hostingHint: Bool
    let usage: Usage?
    let quality: Quality?
    let risk: Risk?

    func clockMatches(_ local: TimeZone, at date: Date) -> Bool? {
        guard let timezone, let exit = TimeZone(identifier: timezone) else { return nil }
        return local.secondsFromGMT(for: date) == exit.secondsFromGMT(for: date)
    }

    // Denszh/ai-net-guard 的运营商关键词只用作线索；未命中不能反推为住宅。
    private static let datacenterKeywords: [String] = [
        "amazon", "aws", "google cloud", "microsoft", "azure", "digitalocean",
        "vultr", "linode", "akamai", "ovh", "hetzner", "choopa", "oracle",
        "alibaba", "aliyun", "tencent", "huawei", "cloudflare", "fastly",
        "leaseweb", "contabo", "datacamp", "m247", "hosting", "datacenter",
        "data center", "cloud", "vps", "colo", "server"
    ]

    private struct Geography: Decodable {
        struct Connection: Decodable {
            let isp, org: String?
            let asn: Int?
        }
        struct Zone: Decodable { let id: String? }
        let ip: String
        let success: Bool
        let country, region, city: String?
        let connection: Connection?
        let timezone: Zone?
    }

    private struct Reputation: Decodable {
        let ip: String
        let country, region, city, asOrganization, timezone: String?
        let isBroadcast, isResidential: Bool?
    }

    private struct Rating: Decodable {
        let score: Int?
        let level: String?
        var vote: Risk? {
            guard let score, (1...100).contains(score) else { return nil }
            switch level {
            case "low": return .low
            case "medium": return .medium
            case "high": return .high
            default: return nil
            }
        }
    }

    private struct Classification: Decodable {
        struct Network: Decodable { let usageType: String? }
        let ip: String
        let evidenceState: String?
        let network: Network?
        let risk: Rating?
    }

    private struct IPYou: Decodable {
        struct Inference: Decodable { let label, source: String? }
        struct Geo: Decodable { let source: String? }
        struct Native: Decodable { let native: Bool? }
        struct Intel: Decodable { let sourcesAvailable: Int? }
        let ip: String
        let usageInferred: Inference?
        let geo: Geo?
        let nativeIp: Native?
        let ipScore: Rating?
        let intelSummary: Intel?
    }

    struct IPOK: Decodable {
        struct Geo: Decodable { let ip: String }
        struct Assessment: Decodable {
            let status: String?
            let scoreAvailable, safeConclusion: Bool?
            let currentSources, staleSources, undatedSources, invalidSources: [String]?
        }
        let geo: Geo
        let ipType, nativeType: String?
        let risk: Int?
        let riskAssessment: Assessment?

        var riskVote: Risk? {
            guard let a = riskAssessment, a.scoreAvailable == true,
                  a.status == "current" || a.status == "limited",
                  a.currentSources?.isEmpty == false, a.staleSources?.isEmpty == true,
                  a.undatedSources?.isEmpty == true, a.invalidSources?.isEmpty == true,
                  let risk, (0...100).contains(risk) else { return nil }
            // 按 IPOK 的分档合并两个较低档，证据有限时不下低风险结论。
            if risk >= 70 { return .high }
            if risk >= 50 { return .medium }
            return a.status == "current" && a.safeConclusion == true ? .low : nil
        }
    }

    static func majority<T: Hashable>(_ votes: [(String, T?)]) -> T? {
        // 同一上游只算一次；同源结果互相矛盾时该来源弃票。
        var groups: [String: Set<T>] = [:]
        for (source, value) in votes {
            if let value { groups[source.lowercased(), default: []].insert(value) }
        }
        let valid = groups.values.compactMap { $0.count == 1 ? $0.first : nil }
        return Dictionary(grouping: valid, by: { $0 }).first {
            $0.value.count * 2 > valid.count
        }?.key
    }

    init?(geo: String?, reputation: String?, classification: String? = nil,
          ipyou: String? = nil, ipok: IPOK? = nil, matching ip: String) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // 分别校验每个来源，避免切换网络时把两个出口的数据拼在一起。
        var place = geo.flatMap { try? decoder.decode(Geography.self, from: Data($0.utf8)) }
        var report = reputation.flatMap { try? decoder.decode(Reputation.self, from: Data($0.utf8)) }
        var ip99 = classification.flatMap { try? decoder.decode(Classification.self, from: Data($0.utf8)) }
        var you = ipyou.flatMap { try? decoder.decode(IPYou.self, from: Data($0.utf8)) }
        let ok = ipok?.geo.ip == ip ? ipok : nil
        if place?.ip != ip || place?.success != true { place = nil }
        if report?.ip != ip { report = nil }
        if ip99?.ip != ip { ip99 = nil }
        if you?.ip != ip { you = nil }
        guard place != nil || report != nil || ip99 != nil || you != nil || ok != nil else { return nil }
        let types: [String: Usage] = ["DYN": .home, "GTW": .business, "IDC": .hosting, "MOB": .mobile]
        let labels: [String: Usage] = ["家庭宽带": .home, "企业专线": .business, "数据中心": .hosting, "移动网络": .mobile]
        let categories: [String: Usage] = ["residential": .home, "business": .business, "hosting": .hosting, "mobile": .mobile]
        // 聚合结果不拆票，已知与 IPOK 共用的上游按同一来源处理。
        let upstream = Set((ok?.riskAssessment?.currentSources ?? []).map { $0.lowercased() })
        func origin(_ source: String?) -> String {
            let name = source?.lowercased() ?? "ipyou"
            if upstream.contains(name) || ["ip-api", "ipapi.is", "ipinfo"].contains(name) { return "ipok" }
            return name
        }
        usage = Self.majority([
            (origin("ip99"), ip99?.network?.usageType.flatMap { types[$0] }),
            (origin("ippure"), report?.isResidential == true ? .home : nil),
            (origin(you?.usageInferred?.source), you?.usageInferred?.label.flatMap { labels[$0] }),
            ("ipok", ok?.ipType.flatMap { categories[$0] })
        ])
        let qualities: [String: Quality] = ["native": .native, "broadcast": .broadcast]
        quality = Self.majority([
            (origin("ippure"), report?.isBroadcast.map { $0 ? .broadcast : .native }),
            (origin(you?.geo?.source), you?.nativeIp?.native.map { $0 ? .native : .broadcast }),
            ("ipok", ok?.nativeType.flatMap { qualities[$0] })
        ])
        let hasIntel = (you?.intelSummary?.sourcesAvailable ?? 0) > 0
        risk = Self.majority([
            (origin("ip99"), ip99?.evidenceState == "active" ? ip99?.risk?.vote : nil),
            (origin("ipyou"), hasIntel ? you?.ipScore?.vote : nil),
            ("ipok", ok?.riskVote)
        ])
        country = place?.country ?? report?.country
        let parts = [country, place?.region ?? report?.region, place?.city ?? report?.city]
        let address = parts.compactMap { $0 }.filter { !$0.isEmpty }
        location = address.isEmpty ? "未知" : address.joined(separator: " · ")
        provider = place?.connection?.isp ?? report?.asOrganization
        asn = place?.connection?.asn
        let names = [provider, place?.connection?.org, report?.asOrganization].compactMap { $0 }
        hostingHint = names.contains { name in
            let words = name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }.joined(separator: " ")
            return Self.datacenterKeywords.contains { " \(words) ".contains(" \($0) ") }
        }
        timezone = place?.timezone?.id ?? report?.timezone
    }
}

enum Route {
    static let claude = "/Applications/Claude.app"
    static let identifier = GuardID.claude

    static func output(_ path: String, _ args: [String]) -> String? {
        let task = Process(), result = Pipe()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        task.standardOutput = result
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = result.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func configuredPort(_ settings: [String: Any]) -> UInt16? {
        guard let raw = settings["HTTPPort"] as? Int, let port = UInt16(exactly: raw), port > 0,
              settings["ProxyAutoConfigEnable"] as? Int != 1,
              settings["ProxyAutoDiscoveryEnable"] as? Int != 1 else { return nil }
        for scheme in ["HTTP", "HTTPS"] {
            guard settings[scheme + "Enable"] as? Int == 1,
                  settings[scheme + "Proxy"] as? String == "127.0.0.1",
                  settings[scheme + "Port"] as? Int == raw else { return nil }
        }
        return port
    }

    static func discover() -> LocalProxy? {
        guard let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any],
              let port = configuredPort(settings),
              let info = output("/usr/sbin/lsof", ["-nP", "-a", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpn"]) else { return nil }
        let lines = info.split(separator: "\n"), pids = lines.filter { $0.hasPrefix("p") }
        guard pids.count == 1, lines.contains("n127.0.0.1:\(port)"),
              let path = output("/bin/ps", ["-p", String(pids[0].dropFirst()), "-o", "comm="]),
              path.hasPrefix("/") else { return nil }
        return LocalProxy(port: port, executable: path, pid: String(pids[0].dropFirst()))
    }

    static func primaryTunnel() -> String? {
        let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        guard let name = state?["PrimaryInterface"] as? String, name.hasPrefix("utun") else { return nil }
        return name
    }

    static func fingerprint(_ ip: String) -> String {
        SHA256.hash(data: Data(ip.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func mask(_ ip: String) -> String {
        let parts = ip.split(separator: ".")
        return parts.count == 4 ? "\(parts[0]).•••.•••.\(parts[3])" : "未检测"
    }

    private static func request(_ url: String, via proxy: UInt16, json: Bool = false, limit: Int = 16384) -> String? {
        // 限制探测进程只能连接本机已发现的代理。
        let profile = """
        (version 1)
        (allow default)
        (deny network-outbound (remote ip "*:*"))
        (allow network-outbound (remote tcp "localhost:\(proxy)"))
        """
        let args = ["-p", profile, "/usr/bin/curl", "-q", "--silent", "--fail",
                    "--noproxy", "", "--proxy", "http://127.0.0.1:\(proxy)", "--connect-timeout", "3",
                    "--max-time", "6", "--max-filesize", String(limit)]
                    + ["-H", json ? "Accept: application/json" : "Cache-Control: no-cache, no-store"] + [url]
        return output("/usr/bin/sandbox-exec", args)
    }

    static func probe(via proxy: UInt16) -> String? {
        guard let ip = request("https://api.ipify.org", via: proxy), IPv4Address(ip) != nil else { return nil }
        return ip
    }

    private static func query(_ url: String, via port: UInt16, limit: Int = 16384) async -> String? {
        await withCheckedContinuation { result in
            DispatchQueue.global(qos: .utility).async {
                result.resume(returning: request(url, via: port, json: true, limit: limit))
            }
        }
    }

    // IPOK 自查每天额度较小，仅按实测出口在内存中复用，不缓存失败响应。
    private actor IPOKCache {
        var entries: [String: (until: ContinuousClock.Instant, report: IPInfo.IPOK)] = [:]

        func lookup(_ ip: String, via port: UInt16) async -> IPInfo.IPOK? {
            entries = entries.filter { $0.value.until > .now }
            if let cached = entries[ip] { return cached.report }
            guard let raw = await query("https://ipok.io/api/ip", via: port, limit: 65536),
                  let report = try? JSONDecoder().decode(IPInfo.IPOK.self, from: Data(raw.utf8)),
                  report.geo.ip == ip else { return nil }
            entries[ip] = (.now.advanced(by: .seconds(7200)), report)
            return report
        }
    }
    private static let ipokCache = IPOKCache()

    static func info(via port: UInt16, matching ip: String) async -> IPInfo? {
        async let geo = query("https://ipwho.is/?lang=zh-CN&fields=ip,success,country,region,city,timezone.id,connection.isp,connection.org,connection.asn", via: port)
        async let report = query("https://my.ippure.com/v1/info", via: port)
        async let classification = query("https://ip99.com/v1/ip/\(ip)", via: port)
        async let you = query("https://ipyou.net/", via: port)
        async let ok = ipokCache.lookup(ip, via: port)
        return await IPInfo(geo: geo, reputation: report, classification: classification,
                            ipyou: you, ipok: ok, matching: ip)
    }

    static func verifyClaude() -> Bool {
        let requirement = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(GuardID.publisher)\""
        return output("/usr/bin/codesign", ["--verify", "--strict", "-R=\(requirement)", claude]) != nil
    }
}
