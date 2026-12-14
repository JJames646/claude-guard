import AppKit

// 扫描范围、常用应用排序和 nettop 字段参考 AI NetGuard v1.3.14。
struct GuardTarget: Codable, Equatable, Identifiable {
    let path: String
    var enabled = false
    var pinned = false
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var isApp: Bool { url.pathExtension.lowercased() == "app" }
    var name: String { (isApp ? url.deletingPathExtension() : url).lastPathComponent }
    static let claude = GuardTarget(path: Route.claude, enabled: true, pinned: true)
    static let ai = ["claude", "antigravity", "chatgpt", "codex", "cursor", "windsurf", "muse",
                     "grok bot", "perplexity", "poe", "zed", "gemini", "opencode", "ollama", "lm studio"]
    var isAI: Bool { isApp && Self.ai.contains(name.lowercased()) }
    // 同一款应用移到个人目录后仍遵循用户的移除决定。命令行程序只手动添加。
    var discoveryKey: String { isAI ? name.lowercased() : path }

    // 过滤器将分号和通配符解释为规则。仅接受单一的、用户选中的实际路径。
    var valid: Bool {
        guard path.hasPrefix("/"), !path.contains("//"), Self.realPath(url) == path || path == Route.claude,
              path.rangeOfCharacter(from: CharacterSet(charactersIn: ";*?,").union(.controlCharacters)) == nil,
              path == path.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.contains(".app/"),
              !["claude guard", "claude guard 3", "proxybridge", "ainetguard"].contains(name.lowercased())
        else { return false }
        if path == Route.claude { return true }
        if isApp {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier?.lowercased(),
                  bundle.executableURL != nil else { return false }
            return ![GuardID.host, GuardID.claude, "com.interceptsuite.proxybridge"].contains(id)
        }
        return !["sh", "zsh", "bash", "node", "python", "python3", "env", "java", "ruby"].contains(name.lowercased()) &&
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true &&
            FileManager.default.isExecutableFile(atPath: path)
    }

    // proc_pidpath 保留 /private 前缀，Foundation 标准化会把它去掉。
    static func realPath(_ url: URL) -> String? {
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(url.path, &path) != nil else { return nil }
        return String(cString: path)
    }

    static func candidate(_ url: URL) -> Self? {
        guard let path = realPath(url) else { return nil }
        let item = Self(path: path)
        return item.valid ? item : nil
    }

    static func scan(in directories: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        URL(fileURLWithPath: "/Applications/Setapp"), URL(fileURLWithPath: "/System/Applications")
    ]) -> [Self] {
        var seen = Set<String>()
        var list: [Self] = []
        for dir in directories {
            let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                     options: [.skipsHiddenFiles])
            for url in files ?? [] where url.pathExtension.lowercased() == "app" {
                guard let path = realPath(url) else { continue }
                let target = Self(path: path)
                if target.isApp, target.valid, seen.insert(target.id).inserted { list.append(target) }
            }
        }
        return list.sorted {
            if $0.isAI != $1.isAI { return $0.isAI }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func discovered(_ installed: [Self], current: [Self], excluding ignored: Set<String>) -> [Self] {
        var seen = ignored.union(current.map(\.discoveryKey))
        var selection = current.compactMap { item -> Self? in
            guard item.isAI, !item.valid else { return item }
            guard let moved = installed.first(where: { $0.discoveryKey == item.discoveryKey }) else { return nil }
            return Self(path: moved.path, enabled: item.enabled, pinned: item.pinned)
        }
        for item in installed where item.isAI && seen.insert(item.discoveryKey).inserted {
            selection.append(Self(path: item.path, enabled: true))
        }
        return selection
    }

    static func load(_ defaults: UserDefaults) -> [Self] {
        guard let data = defaults.data(forKey: "managedApplications"),
              let list = try? PropertyListDecoder().decode([Self].self, from: data) else { return [.claude] }
        var seen = Set<String>()
        return list.filter { $0.valid && seen.insert($0.id).inserted }
    }

    static func save(_ list: [Self], to defaults: UserDefaults) throws {
        defaults.set(try PropertyListEncoder().encode(list), forKey: "managedApplications")
    }

    var rule: String {
        if path == Route.claude { return "\(GuardID.claude);\(GuardID.claude).*;\(Route.claude)/*" }
        return isApp ? path + "/*" : path
    }

    func owns(_ executable: String) -> Bool {
        isApp ? executable.hasPrefix(path + "/Contents/") : executable == path
    }
}

struct AppReading: Equatable {
    var pids = Set<pid_t>()
    var bytesIn: UInt64?
    var bytesOut: UInt64?

    static func executables() -> [pid_t: String] {
        let capacity = Int(proc_listallpids(nil, 0)) + 128
        var ids = [pid_t](repeating: 0, count: capacity)
        let count = ids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        var paths: [pid_t: String] = [:]
        var buffer = [CChar](repeating: 0, count: 4096)
        for pid in ids.prefix(max(0, Int(count))) where pid > 1 && pid != getpid() {
            let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress!, UInt32($0.count)) }
            if length > 0 { paths[pid] = String(cString: buffer) }
        }
        return paths
    }

    static func resolveCLI(_ text: String) -> GuardTarget? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        if input.hasPrefix("/") {
            guard let item = GuardTarget.candidate(URL(fileURLWithPath: input)), !item.isApp else { return nil }
            return item
        }
        guard !input.contains("/") else { return nil }
        let running = Set(executables().values.filter { URL(fileURLWithPath: $0).lastPathComponent == input })
        let paths = running.isEmpty ? ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].map { $0 + "/" + input } : Array(running)
        let found = Set(paths.compactMap { GuardTarget.candidate(URL(fileURLWithPath: $0))?.path })
        guard found.count == 1, let path = found.first else { return nil }
        return GuardTarget(path: path)
    }

    static func owners(_ targets: [GuardTarget], paths: [pid_t: String]) -> [pid_t: String] {
        var result: [pid_t: String] = [:]
        for (pid, path) in paths {
            if let item = targets.first(where: { $0.enabled && $0.owns(path) }) { result[pid] = item.id }
        }
        return result
    }

    static func parse(_ text: String, owners: [pid_t: String]) -> [String: Self] {
        var readings: [String: Self] = [:]
        for (pid, id) in owners { readings[id, default: Self()].pids.insert(pid) }
        var seen = Set<pid_t>()
        for row in text.split(separator: "\n") {
            let fields = row.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3, let dot = fields[0].lastIndex(of: "."),
                  let pid = pid_t(fields[0][fields[0].index(after: dot)...]), let id = owners[pid],
                  let down = UInt64(fields[1]), let up = UInt64(fields[2]), seen.insert(pid).inserted else { continue }
            var sample = readings[id] ?? Self()
            sample.bytesIn = (sample.bytesIn ?? 0) &+ down
            sample.bytesOut = (sample.bytesOut ?? 0) &+ up
            readings[id] = sample
        }
        return readings
    }

    static func collect(_ targets: [GuardTarget]) -> [String: Self] {
        let mapping = owners(targets, paths: executables())
        guard !mapping.isEmpty else { return [:] }
        let args = ["-P", "-n", "-L", "1", "-x", "-J", "bytes_in,bytes_out"] +
            mapping.keys.flatMap { ["-p", String($0)] }
        let text = Route.output("/usr/bin/nettop", args) ?? ""
        let now = owners(targets, paths: executables())
        return parse(text, owners: mapping.filter { now[$0.key] == $0.value })
    }
}
