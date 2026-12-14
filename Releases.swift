import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

enum Project {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
    static let title = "Claude Guard \(version)"
    static let repository = Bundle.main.object(forInfoDictionaryKey: "GuardRepository") as? String ?? ""
    static let reference = "Denszh/ai-net-guard"
    static let bridge = "InterceptSuite/ProxyBridge"
    static func page(_ repo: String, _ path: String = "") -> URL {
        URL(string: "https://github.com/")!.appendingPathComponent(repo + path)
    }
}

struct Release: Decodable, Equatable {
    struct Asset: Decodable, Equatable { let name: String }
    let tag_name: String
    let prerelease: Bool
    let draft: Bool
    let body: String?
    var assets: [Asset]? = nil

    var downloadPath: String? {
        guard !draft, !prerelease, Self.numbers(tag_name) != nil else { return nil }
        let file = "ClaudeGuard-\(tag_name)-macOS-arm64.zip"
        guard assets?.contains(where: { $0.name == file }) == true else { return nil }
        return "/releases/download/\(tag_name)/\(file)"
    }

    static func numbers(_ tag: String) -> [Int]? {
        let text = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        let values = parts.compactMap { Int($0) }
        guard values.count == parts.count else { return nil }
        return values.count == 2 ? values + [0] : values
    }

    func newer(than current: String) -> Bool {
        guard !prerelease, !draft, let left = Self.numbers(current), let right = Self.numbers(tag_name) else { return false }
        return left.lexicographicallyPrecedes(right)
    }

    static func fetch(_ repo: String) async throws -> Release? {
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=30")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode
        if code == 404 { return nil }
        guard code == 200 else { throw URLError(.badServerResponse) }
        let list = try JSONDecoder().decode([Release].self, from: data)
        return list.first { entry in
            !entry.prerelease && !entry.draft && (repo == Project.bridge ?
                entry.tag_name.lowercased().hasSuffix("_macos") : numbers(entry.tag_name) != nil)
        }
    }
}

@MainActor final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()
    @Published private(set) var available: Release?
    @Published private(set) var status = "尚未检查"
    @Published private(set) var upstream: [String: String] = [:]
    @Published private(set) var checking = false
    @Published var automatic = !UserDefaults.standard.bool(forKey: "disableUpdateChecks") {
        didSet {
            UserDefaults.standard.set(!automatic, forKey: "disableUpdateChecks")
            if automatic { start() }
            else { timer?.invalidate(); timer = nil }
        }
    }
    private var timer: Timer?
    #if canImport(Sparkle)
    private lazy var installer = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    func start() {
        guard automatic, timer == nil else { return }
        let job = Timer(fire: Date().addingTimeInterval(5), interval: 21600, repeats: true) { _ in
            Task { @MainActor in self.check() }
        }
        RunLoop.main.add(job, forMode: .common)
        timer = job
    }

    func check() {
        guard !checking, !Project.repository.isEmpty else { return }
        checking = true
        status = "正在检查…"
        Task {
            defer { checking = false }
            async let reference = try? Release.fetch(Project.reference)
            async let bridge = try? Release.fetch(Project.bridge)
            do {
                let release = try await Release.fetch(Project.repository)
                available = release.flatMap { $0.newer(than: Project.version) ? $0 : nil }
                status = available.map { "可更新至 \($0.tag_name)" } ??
                    (release == nil ? "尚未找到可下载的版本" : "已是最新版本")
            } catch { status = "检查失败，请重试" }
            upstream = [Project.reference: await reference?.tag_name ?? "未获取",
                        Project.bridge: await bridge?.tag_name ?? "未获取"]
        }
    }

    func install() {
        guard let available else { return }
        #if canImport(Sparkle)
        installer.checkForUpdates(nil)
        #else
        NSWorkspace.shared.open(Project.page(Project.repository, available.downloadPath ?? "/releases"))
        #endif
    }
}

struct ProjectMenu: View {
    @ObservedObject var updates: UpdateCenter
    let showUpdates: () -> Void

    var body: some View {
        Menu {
            Link("项目主页", destination: Project.page(Project.repository))
            Link("版本发布", destination: Project.page(Project.repository, "/releases"))
            Link("更新日志", destination: Project.page(Project.repository, "/releases/latest"))
            Link("问题反馈", destination: Project.page(Project.repository, "/issues"))
            Divider()
            Link("AI NetGuard  \(updates.upstream[Project.reference] ?? "")", destination: Project.page(Project.reference))
            Link("ProxyBridge  \(updates.upstream[Project.bridge] ?? "")", destination: Project.page(Project.bridge))
            Divider()
            Button("检查软件更新", action: showUpdates)
        } label: {
            Text(" ")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22, height: 24)
            .overlay {
                Image(nsImage: NSImage(named: "GitHub") ?? NSApplication.shared.applicationIconImage)
                    .renderingMode(.template).resizable().scaledToFit().foregroundStyle(.primary)
                    .frame(width: 16, height: 16).allowsHitTesting(false)
            }.accessibilityLabel("GitHub").help("GitHub 项目与更新")
    }
}

struct UpdateDetails: View {
    @ObservedObject var updates: UpdateCenter
    @ObservedObject var model: GuardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Project.title).font(.headline)
            Text(updates.status).foregroundStyle(.secondary)
            if let release = updates.available {
                ScrollView {
                    Text(verbatim: release.body ?? "此版本没有附加说明。")
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(height: 140)
                #if canImport(Sparkle)
                Button("检查签名更新并安装", action: updates.install)
                    .disabled(model.anyRunning || model.protection.online && !model.paused)
                if model.anyRunning || model.protection.online && !model.paused {
                    Text("请先退出受管应用并暂停通道。").font(.caption)
                }
                #else
                Button(release.downloadPath == nil ? "查看发布包" : "下载 macOS 安装包", action: updates.install)
                Text("下载后请退出 Guard，再替换应用。").font(.caption)
                #endif
            }
            Button("重新检查", action: updates.check).disabled(updates.checking)
        }.padding(16).frame(width: 315)
    }
}
