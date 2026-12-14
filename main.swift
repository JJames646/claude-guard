import SwiftUI
import ServiceManagement
import Carbon
import WebKit

// 导航与快速面板来源见 AI-NetGuard-LICENSE.txt。
enum DashboardNavTab: String, CaseIterable, Identifiable {
    case overview = "看板"
    case stats = "统计"
    case connections = "会话"
    case tools = "工具"
    case alerts = "告警"
    case monitor = "应用监控"
    case setup = "新手三步"
    case history = "最近记录"
    case settings = "设置"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: return "shield.lefthalf.filled"
        case .stats: return "chart.bar"
        case .connections: return "arrow.left.arrow.right"
        case .tools: return "wrench.and.screwdriver"
        case .alerts: return "bell"
        case .monitor: return "macwindow"
        case .setup: return "checklist"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

private struct ExitIcon: View {
    let info: IPInfo
    private let flag: String

    init?(info: IPInfo?) {
        guard let info, let country = info.country, let flag = Self.flags[country.lowercased()] else { return nil }
        self.info = info
        self.flag = flag
    }

    // 仅用国家字段匹配系统旗帜，不能把缺少国家时的州名或城市名当成国家。
    private static let flags: [String: String] = {
        let locales = [Locale(identifier: "zh-Hans"), Locale(identifier: "en")]
        var result: [String: String] = [:]
        for region in Locale.Region.isoRegions {
            let code = region.identifier
            guard code.count == 2 else { continue }
            let flag = String(String.UnicodeScalarView(code.unicodeScalars.compactMap {
                UnicodeScalar(0x1F1E6 + $0.value - 65)
            }))
            result[code.lowercased()] = flag
            for locale in locales {
                if let name = locale.localizedString(forRegionCode: code) {
                    result[name.lowercased()] = flag
                }
            }
        }
        result["中国"] = result["cn"]
        result["china"] = result["cn"]
        return result
    }()

    private var badge: (symbol: String, tint: Color)? {
        switch info.usage {
        case .home: return ("house.fill", .green)
        case .hosting: return ("server.rack", .orange)
        case .business: return ("building.2.fill", .blue)
        case .mobile: return ("cellularbars", .purple)
        case nil: return nil
        }
    }

    private var outline: Color {
        switch info.quality {
        case .native: return .mint
        case .broadcast: return Color(red: 1, green: 0.74, blue: 0.18)
        case nil: return .secondary.opacity(0.5)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack(alignment: .bottomTrailing) {
            Text(verbatim: flag).font(.system(size: 23)).fixedSize()
                .frame(width: 28, height: 23)
                .background(outline.opacity(0.08), in: shape)
                .clipShape(shape)
                .overlay(shape.strokeBorder(outline, lineWidth: 1.25))
                .padding(.top, 2)
                .frame(width: 30, height: 30, alignment: .topLeading)

            if let badge {
                Image(systemName: badge.symbol).resizable().scaledToFit()
                    .fontWeight(.semibold).frame(width: 9, height: 9)
                    .foregroundStyle(badge.tint).frame(width: 14, height: 14)
                    .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                    .overlay(Circle().strokeBorder(badge.tint.opacity(0.65), lineWidth: 1))
            }
        }
    }
}

private struct GuideHelp: View {
    let reopen: () -> Void
    private let topics = [
        ("系统级过滤", "ProxyBridge 载入规则后，限制选中应用的匹配连接。退出 Guard 或扩展失效会解除限制。"),
        ("安全阀门代理", "只管理进入本机代理入口的连接。应用可能忽略代理设置，不能据此认定直连已被阻止。"),
        ("应用监控", "可在设置中分别关闭自动扫描与自动添加。手动停用或移除后不会自动恢复。系统规则重新载入前需退出受管应用。"),
        ("流量与会话", "应用行是系统按进程报告的字节数，可能含非代理流量。通道累计只统计本机入口转发的流量。"),
        ("系统代理与 TUN", "端口来自系统代理配置。发现虚拟网卡不代表每个应用都经由它转发。"),
        ("出口基准", "与本机上次确认的出口比较。未核实时只显示地球图标，IP 属性不代表账号安全。"),
        ("切网监测", "网络发生变化时撤销旧许可并复检。绿色表示正在监听变化，不代表所有应用均受保护。"),
        ("WebRTC", "点击底栏检查此设备的 WebKit 接口可用性，不访问外部网站，不检测其他应用的连接。")
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("新手引导与名词说明", systemImage: "questionmark.circle.fill").font(.headline)
                Spacer()
                Button("重开三步向导", action: reopen).controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(topics.indices, id: \.self) { i in
                        Text(topics[i].0).fontWeight(.semibold).foregroundStyle(.cyan)
                        Text(topics[i].1).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }.padding(16).frame(width: 350, height: 370)
    }
}

private struct HealthStrip: View {
    @ObservedObject var model: GuardModel
    @State private var rtc = "未检测"
    @State private var report = false

    private func item(_ title: String, _ ok: Bool?, _ detail: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: ok == true ? "checkmark.circle.fill" : ok == false ? "exclamationmark.circle" : "circle")
                .foregroundStyle(ok == true ? Color.green : ok == false ? .yellow : .secondary)
            Text(title)
        }.lineLimit(1).fixedSize().help(detail)
    }

    private func checkRTC() {
        rtc = "检测中"
        report = true
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.evaluateJavaScript("typeof RTCPeerConnection === 'function'") { [web] value, error in
            _ = web
            rtc = error != nil ? "检测失败" : (value as? Bool == true ? "接口可用" : "未开放接口")
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            item("断网防漏", model.mode == .system ? model.filtering : nil,
                 model.mode == .system ? model.protection.message : "代理模式不能拦截直连")
            Spacer(minLength: 0)
            item("出口基准", model.canPin && model.pinned != nil ? model.exitMatched : nil, model.exitVerification)
            Spacer(minLength: 0)
            Button(action: checkRTC) { item("WebRTC", nil, "本机 WebKit：\(rtc)") }
                .disabled(rtc == "检测中").popover(isPresented: $report) {
                    VStack(alignment: .leading) {
                        Text("WebKit · \(rtc)").font(.headline)
                        Text("仅检查本机接口，不代表其他应用通过了网络检测。")
                            .fixedSize(horizontal: false, vertical: true)
                    }.padding(12).frame(width: 240)
                }
            Spacer(minLength: 0)
            item("切网监测", model.watching, "网络变化时重新核验")
            Spacer(minLength: 0)
            Button(action: model.recheck) { Label("复检", systemImage: "arrow.clockwise").foregroundStyle(.cyan) }
                .disabled(model.probing)
        }.buttonStyle(.plain).font(.caption).frame(height: 32)
    }
}

struct Dashboard: View {
    @ObservedObject var model: GuardModel
    weak var controller: AppDelegate?
    let quick: Bool
    @State var selectedTab: DashboardNavTab? = .overview
    @State private var panelPinned = false
    @State private var confirmPin = false
    @State private var snapshot = ""
    @State private var setupAfterPin = false
    @State private var checkingSetup = false
    @State private var setupFeedback = ""
    @State private var confirmSwitch = false
    @State private var showHelp = false
    @State private var showUpdates = false
    @ObservedObject private var updates = UpdateCenter.shared
    @AppStorage("hideGuide") private var hideGuide = false
    private static let openTab = Notification.Name("ClaudeGuard.showTab")

    private let green = Color(red: 0.37, green: 0.86, blue: 0.53)
    private let yellow = Color(red: 1, green: 0.81, blue: 0.28)
    private var toolColor: Color {
        guard let tool = model.tool, model.canPin, model.pinned == nil || model.pinned == tool.executable else { return yellow }
        return green
    }
    private var exitColor: Color { model.canPin && model.issue == nil ? green : yellow }
    private var accent: Color {
        if model.mode == .proxy || !model.protection.online || model.issue != nil { return yellow }
        if model.paused { return .secondary }
        return model.ready ? green : .cyan
    }

    private func line(_ icon: String, _ label: String, _ value: String, _ color: Color? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 18).foregroundStyle(color ?? .secondary)
            Text(label).foregroundStyle(.secondary).fixedSize()
            Spacer()
            Text(value).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).help(value)
                .foregroundStyle(color ?? .primary).fontWeight(color == nil ? .regular : .medium)
        }.frame(height: 24)
    }

    private func node(_ icon: String, _ name: String, _ status: String, _ color: Color,
                      app: String? = nil, exitIcon: ExitIcon? = nil) -> some View {
        var hint = "\(name) · \(status)"
        if let exit = exitIcon?.info {
            let attributes = [exit.usage?.rawValue, exit.quality?.rawValue].compactMap { $0 }
            hint += "\n" + exit.location
            if !attributes.isEmpty { hint += "\n" + attributes.joined(separator: " · ") }
        }
        return VStack(spacing: 4) {
            if let exitIcon {
                exitIcon.accessibilityHidden(true)
            } else if let app, FileManager.default.fileExists(atPath: app) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app)).resizable().scaledToFit().frame(width: 30, height: 30)
            } else {
                Image(systemName: icon).font(.system(size: 20)).frame(height: 30).foregroundStyle(color)
            }
            Text(name).font(.callout.weight(.medium))
            Text(status).font(.caption).foregroundStyle(color).monospacedDigit()
        }.lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity).help(hint)
    }

    private func traffic(_ icon: String, _ label: String, _ speed: Double, _ total: UInt64, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).foregroundStyle(color)
            Text(label).foregroundStyle(.secondary)
            Text(ByteFormatter.speed(speed)).fontWeight(.semibold)
            if !quick { Text(ByteFormatter.total(total)).foregroundStyle(.secondary).font(.caption) }
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            .help("通道累计\(label) \(ByteFormatter.total(total))")
    }

    private var network: some View {
        let gate = model.protection.bridge?.gate
        let verifying = gate?.verifying == true
        let showExit = model.canPin && !verifying && !model.probing && !model.loadingInfo
        let proxyName = model.proxyApp?.deletingPathExtension().lastPathComponent ?? model.tool?.name
        let bridgeApp = model.mode == .proxy ? Bundle.main.bundlePath : gate == nil ? nil : ProxyBridge.app.path
        let active = model.ready && (gate?.connections ?? 0) > 0
        let arrow = Image(systemName: "arrow.right").font(.caption).foregroundColor(active ? green : .secondary)
        let primary = model.enabledTargets.first
        let state = primary.map { model.isRunning($0) ? "运行中" : "未启动" } ?? "未选择"
        return VStack(spacing: 8) {
            HStack(spacing: 3) {
                if model.enabledTargets.count > 1 {
                    node("square.stack.3d.up", "\(model.enabledTargets.count) 个应用",
                         "\(model.enabledTargets.filter(model.isRunning).count) 个运行中", .cyan, app: primary?.path)
                } else {
                    node("macwindow", primary?.name ?? "应用", model.frozen != nil ? "已冻结" : state,
                         model.frozen != nil ? yellow : model.anyRunning ? green : .secondary, app: primary?.path)
                }
                arrow
                node(model.mode == .proxy ? "point.3.connected.trianglepath.dotted" : "shield",
                     model.mode == .proxy ? "代理入口" : gate == nil ? "系统过滤" : "ProxyBridge",
                     model.protection.online ? "已载入" : "离线", model.protection.online ? green : yellow, app: bridgeApp)
                arrow
                node("network", proxyName ?? "本机代理",
                     model.tool.map { ":\($0.port)" } ?? (proxyName == nil ? "未检测到" : "端口未确认"),
                     toolColor, app: model.proxyApp?.path)
                arrow
                node("globe", "出口", verifying ? "核验中" : model.exitVerification,
                     exitColor, exitIcon: showExit ? ExitIcon(info: model.info) : nil)
            }
            if let gate {
                HStack {
                    traffic("arrow.up", "上传", model.rates.up, gate.uploaded, .cyan)
                    Spacer()
                    traffic("arrow.down", "下载", model.rates.down, gate.downloaded, green)
                }.font(.callout).frame(height: 26)
                RateChart(samples: model.traffic.recent).frame(height: quick ? 46 : 60)
                GateSummary(model: model)
            }
            if !quick { exits }
        }
    }

    @ViewBuilder private var exits: some View {
        line("scope", "已确认出口", model.target)
        line("globe", "实测出口", model.actual, exitColor)
        if let issue = model.issue, issue != model.detail {
            Text(issue).foregroundStyle(yellow).font(.callout).lineLimit(2)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if !quick {
                VStack(alignment: .leading, spacing: 14) {
                    Text(Project.title).font(.headline).padding(.horizontal, 12).lineLimit(1).minimumScaleFactor(0.9)
                    List(DashboardNavTab.allCases, id: \.self, selection: $selectedTab) { tab in
                        Label { Text(tab.rawValue) } icon: {
                            Image(systemName: tab.icon).foregroundStyle(selectedTab == tab ? Color.cyan : .secondary)
                        }.tag(tab)
                            .badge(tab == .alerts ? model.warnings.count : 0)
                    }.listStyle(.sidebar)
                    Button { controller?.togglePanel() } label: {
                        Label("快速查看", systemImage: "menubar.rectangle")
                    }.buttonStyle(.plain).padding(.horizontal, 15)
                }.padding(.vertical, 22).frame(width: 160)
                Divider()
            }
            content
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .dark)
        .onReceive(NotificationCenter.default.publisher(for: Self.openTab)) { note in
            if !quick, let tab = note.object as? DashboardNavTab { selectedTab = tab }
        }
        .alert("确认使用 \(model.tool?.name ?? "") 和 \(model.actual)？", isPresented: $confirmPin) {
            Button("取消", role: .cancel) {}
            Button("确认") {
                model.pinCurrent(snapshot: snapshot, enable: setupAfterPin)
                setupFeedback = ""
            }.disabled(model.pinSnapshot != snapshot || (setupAfterPin && model.anyRunning))
        } message: {
            Text(snapshot != model.pinSnapshot ? "检测结果已变化，请取消并重新核对。" :
                setupAfterPin ? "将更新已确认出口并启用\(model.mode.title)。" : "将替换当前固定的工具和出口。")
        }
        .alert("切换到安全阀门代理？", isPresented: $confirmSwitch) {
            Button("取消", role: .cancel) {}
            Button("切换", role: .destructive) { model.selectMode(.proxy) }
        } message: {
            Text("将停止 Guard 的系统过滤规则并暂停通道。代理模式只能管理经过本机入口的连接，不能阻止直连。")
        }
    }

    private func openConsole(_ tab: DashboardNavTab) {
        if quick {
            controller?.show()
            NotificationCenter.default.post(name: Self.openTab, object: tab)
        } else { selectedTab = tab }
    }

    private func requestPin() {
        guard let current = model.pinSnapshot else { return }
        snapshot = current
        setupAfterPin = false
        confirmPin = true
    }

    private var modePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.protection.bridge != nil {
                Picker("通道模式", selection: Binding(get: { model.mode }, set: { mode in
                    if mode == .proxy { confirmSwitch = true } else { model.selectMode(mode) }
                })) {
                    ForEach(GuardMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().disabled(!model.canSelectMode)
            }
            if model.mode == .proxy && model.running && !model.managedLaunch {
                Label("仅转发经 Guard 接入的连接，不能阻止直连", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(yellow)
            }
            if model.anyRunning { Text("退出受管应用后可切换模式").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var controls: some View {
        HStack {
            let active = !model.paused && model.protection.online
            let missing = model.mode == .system && model.protection.bridge?.installed == false
            let busy = !model.protection.online && model.protection.bridge?.canStart == false
            let needsExit = model.anyRunning && !model.protection.online && model.mode == .system
            Button {
                if model.enabledTargets.isEmpty { openConsole(.monitor) }
                else if active { model.setPaused(true) }
                else if missing || busy { openConsole(.settings) }
                else { model.enableChannel() }
            } label: {
                Label(model.enabledTargets.isEmpty ? "添加应用" : active ? "暂停通道" : needsExit ? "请先退出受管应用" : missing || busy ? "设置网络授权" : "启动通道",
                      systemImage: active ? "pause.fill" : missing || busy ? "lock" : "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 24)
            }.disabled(needsExit)
            Button {
                if model.claudeEnabled { model.openClaude() } else { openConsole(.monitor) }
            } label: {
                Label(model.claudeEnabled ? (model.running ? "已启动" : "打开 Claude") : "管理应用", systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity, minHeight: 24)
            }.buttonStyle(.borderedProminent).tint(.teal).disabled(model.claudeEnabled && (!model.ready || model.running))
        }
    }

    private func configureChannel() {
        checkingSetup = true
        setupFeedback = ""
        model.prepareSetup { current in
            checkingSetup = false
            guard let current else {
                setupFeedback = "本次复检未通过，未更改原配置。"
                return
            }
            snapshot = current
            setupAfterPin = true
            confirmPin = true
        }
    }

    private var proxyDetail: String {
        guard let tool = model.tool else {
            if let app = model.proxyApp {
                return "\(app.deletingPathExtension().lastPathComponent) 在运行，系统代理端口未确认"
            }
            return model.primaryTunnel == nil ? "请先打开代理软件与系统代理" : "仅检测到 TUN，尚未核实本机代理端口"
        }
        let route = model.primaryTunnel.map { "主接口 \($0)" } ?? "TUN 未接管主接口"
        return "系统代理 · \(tool.name) :\(tool.port) · \(route)"
    }

    // 采用 AI NetGuard v1.3.12 的三步流程，按桌面版实际接入状态判定。
    private var guide: some View {
        let matched = model.exitMatched
        let passed = model.ready && matched && model.channelScore >= 85 && !model.enabledTargets.isEmpty
        let steps = [model.tool != nil && model.primaryTunnel != nil, matched, passed]
        let missing = model.mode == .system && model.protection.bridge?.installed == false
        let busy = !model.protection.online && model.protection.bridge?.canStart == false
        let check = model.tool == nil
        let action = missing || busy ? "设置网络授权" : check ? "重新检测代理" : "一键配置通道"
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("新手三步向导", systemImage: "checklist").font(.headline)
                Spacer()
                Text("\(steps.filter { $0 }.count)/3 已就绪").foregroundStyle(steps.allSatisfy { $0 } ? green : yellow)
                if selectedTab == .overview {
                    Button { hideGuide = true } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help("收起向导")
                }
            }
            step("1. 代理与 TUN 隧道", proxyDetail, steps[0])
            step("2. 锁定工具与出口", matched ? "已锁定 \(model.target)" :
                 missing || busy ? model.protection.message : check ? "等待识别系统代理" :
                 model.pinned == nil && model.canPin && model.issue == nil ? "出口一致，待确认代理工具" :
                 "核对后点击「一键配置通道」", matched)
            step("3. 体检 \(model.channelScore)/100", passed ? "达标，可关闭窗口后台常驻" :
                 model.enabledTargets.isEmpty ? "请先添加应用" : model.title + " · 查看网络体检", passed)
            if selectedTab == .setup {
                Text(model.mode == .system ? "系统级过滤须先授权 ProxyBridge。确认工具和出口后，Guard 会启动通道并复检。" :
                    "安全阀门只管理经过本机入口的连接。通道就绪后，从 Guard 打开应用。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(checkingSetup ? "正在复检…" : action) {
                    if missing || busy { openConsole(.settings) }
                    else if check { model.recheck() }
                    else { configureChannel() }
                }.buttonStyle(.borderedProminent).tint(.teal)
                    .disabled(!missing && !busy && (checkingSetup || model.probing || model.anyRunning || passed || model.enabledTargets.isEmpty))
                Button("网络体检") { selectedTab = .tools }
                Button("复制给 Agent 代配") {
                    copyText("""
                    请检查 Claude Guard 3 桌面通道。\(proxyDetail)，模式：\(model.mode.title)。
                    未完成项：\(model.channelChecks.filter { !$0.passed }.map(\.label).joined(separator: "、"))。
                    请核对当前系统代理、TUN 和出口，在我确认后使用 Guard 的一键配置并复检。不要修改其他应用或系统设置。
                    """)
                    setupFeedback = "已复制配置说明和当前检测结果。"
                }
            }
            if model.anyRunning && !passed { Text("请先退出受管应用，再配置通道。").font(.caption) }
            if !setupFeedback.isEmpty { Text(setupFeedback).font(.caption).foregroundStyle(.secondary) }
        }.font(.callout).padding(12).background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private func step(_ label: String, _ detail: String, _ done: Bool) -> some View {
        HStack {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? green : yellow)
            Text(label)
            Spacer()
            Text(detail).font(.caption).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var page: some View {
        VStack(spacing: 12) {
            if selectedTab == .stats {
                StatsTabView(model: model)
            } else if selectedTab == .connections {
                ConnectionsTabView(model: model)
            } else if selectedTab == .tools {
                ToolsTabView(model: model)
            } else if selectedTab == .alerts {
                AlertsTabView(model: model)
            } else if selectedTab == .monitor {
                TargetSummary(model: model) { selectedTab = .monitor }
                if model.protection.bridge != nil { MonitorEditor(model: model, draft: $model.targetDraft) }
            } else if selectedTab == .setup {
                modePicker
                guide
                if model.ready { controls }
                Toggle("在看板显示向导", isOn: Binding(get: { !hideGuide }, set: { hideGuide = !$0 }))
                network
            } else if selectedTab == .settings {
                VStack(alignment: .leading, spacing: 12) {
                    Text("设置").font(.title2.bold())
                    modePicker
                    Toggle("登录 Mac 时启动 Guard", isOn: Binding(get: { model.login }, set: model.setLogin))
                    Button(model.loginNote.isEmpty ? "打开系统登录项设置" : model.loginNote) {
                        SMAppService.openSystemSettingsLoginItems()
                    }.buttonStyle(.link)
                    Toggle("后台自动检测并启动通道", isOn: Binding(get: { model.automatic }, set: model.setAutomatic))
                    if model.protection.bridge != nil {
                        Toggle("自动扫描 AI 应用", isOn: Binding(get: { model.autoScanAI }, set: {
                            model.setDiscovery(scan: $0, add: model.autoAddAI)
                        }))
                        Toggle("自动添加新发现的 AI 应用", isOn: Binding(get: { model.autoAddAI }, set: {
                            model.setDiscovery(scan: model.autoScanAI, add: $0)
                        })).disabled(!model.autoScanAI)
                    }
                    Toggle("自动检查 GitHub 更新", isOn: $updates.automatic)
                    Toggle("网络异常时声音提醒", isOn: $model.alerts).onChange(of: model.alerts) { _, value in
                        UserDefaults.standard.set(!value, forKey: "mute")
                    }
                    Divider()
                    Text("代理工具与出口").font(.headline)
                    line("network", "当前工具", model.tool?.name ?? "未检测到", toolColor)
                    line("pin", "固定工具", model.pinned.map(LocalProxy.displayName) ?? "自动识别")
                    line("globe", "当前出口", model.actual, exitColor)
                    Button("固定当前工具和出口") { requestPin() }
                        .disabled(!model.canPin)
                    Divider()
                    if model.mode == .proxy {
                        Text(model.protection.message).font(.callout)
                        controls
                    } else if let bridge = model.protection.bridge {
                        Text("网络扩展 · ProxyBridge").font(.headline)
                        Text(bridge.message).foregroundStyle(bridge.online ? green : yellow).font(.callout)
                        HStack {
                            if !bridge.installed {
                                Button("安装 ProxyBridge") { bridge.install() }
                            } else if !bridge.online {
                                Button("请求授权并启动") { bridge.start() }
                                    .disabled(!bridge.canStart || model.anyRunning || model.enabledTargets.isEmpty)
                            }
                            Button("系统扩展设置") { SMAppService.openSystemSettingsLoginItems() }
                                .buttonStyle(.link)
                        }
                        Text(model.anyRunning && !bridge.online ? "请先退出受管应用，再启动规则。" :
                             "退出 Guard 或扩展停止后，系统过滤规则将失效。")
                            .foregroundStyle(.secondary).font(.caption)
                    } else {
                        Text("网络过滤扩展").font(.headline)
                        Text(model.protection.message).foregroundStyle(.secondary)
                        Button("请求系统授权") { model.protection.activate() }
                            .disabled(!model.protection.canActivate || model.running)
                        if model.running && model.protection.canActivate { Text("请先退出 Claude，以免保留已建立的连接。") }
                    }
                    Link("部分检测数据来源：IPOK", destination: URL(string: "https://ipok.io")!).font(.caption)
                }.toggleStyle(.switch).controlSize(.small)
                    .onAppear { model.protection.bridge?.refresh() }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        model.protection.bridge?.refresh()
                    }
            } else if selectedTab == .history {
                Text("最近记录").font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if model.events.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.events.indices, id: \.self) { i in
                            Text(model.events[i]).font(.callout).monospacedDigit()
                            Divider()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                modePicker
                controls
                Divider()
                HStack {
                    Text("连接路径").font(.headline)
                    Spacer()
                    if let latency = model.latency {
                        Text("出口探测 \(latency) ms").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                network
                if !hideGuide { guide }
                if quick { exits }
                TargetSummary(model: model) { openConsole(.monitor) }
                Divider()
                HStack {
                    Text("出口 IP 审查").font(.headline)
                    Spacer()
                    if model.info?.hostingHint == true {
                        Label("疑似机房", systemImage: "server.rack").foregroundStyle(yellow)
                            .help("运营商或所属机构名称含机房关键词，不参与 IP 属性及风险表决")
                    }
                }
                let local = TimeZone.autoupdatingCurrent
                let matches = model.info?.clockMatches(local, at: .now)
                let suffix = matches.map { $0 ? "" : "（与出口地区不一致）" } ?? "（待检测）"
                let pending = model.loadingInfo ? "检测中" : "暂无结论"
                VStack(spacing: 3) {
                    line("mappin", "出口地区", model.info?.location ?? (model.loadingInfo ? "检测中" : "暂无数据"))
                    let asn = model.info?.asn.map { " · AS\($0)" } ?? ""
                    line("building.2", "运营商", (model.info?.provider ?? (model.loadingInfo ? "检测中" : "未知")) + asn)
                    line("house", "IP 属性", model.info?.usage?.rawValue ?? pending,
                         model.info?.usage.map { $0 == .home ? green : yellow } ?? .secondary)
                    line("checkmark.seal", "IP 质量", model.info?.quality?.rawValue ?? pending,
                         model.info?.quality.map { $0 == .native ? green : yellow } ?? .secondary)
                    line("shield.lefthalf.filled", "IP 风险", model.info?.risk?.rawValue ?? pending,
                         model.info?.risk.map { $0 == .low ? green : $0 == .medium ? yellow : .red } ?? .secondary)
                    if !quick {
                        line("globe", "出口时区", model.info?.timezone ?? (model.loadingInfo ? "检测中" : "未知"))
                        line("desktopcomputer", "Mac 时区", local.identifier + suffix,
                             matches.map { $0 ? green : Color.red } ?? .secondary)
                        line("chart.bar", "出口探测成功率", model.score)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).padding(.horizontal, 2)
    }

    private func checkUpdates() {
        showUpdates = true
        updates.check()
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(quick ? "Claude Guard" : model.mode.title).font(.headline)
                    Text(model.tool?.name ?? "未检测到代理").foregroundStyle(.secondary).lineLimit(1)
                        .help(model.detail)
                }
                Spacer(minLength: 0)
                Text(model.title).font(.caption.weight(.medium)).foregroundStyle(accent)
                    .lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal, 7).padding(.vertical, 4)
                    .background(accent.opacity(0.11), in: Capsule()).help(model.detail)
                ProjectMenu(updates: updates, showUpdates: checkUpdates)
                Button { showHelp.toggle() } label: {
                    Image(systemName: "questionmark.circle").frame(width: 18, height: 24)
                }.help("新手引导与名词说明").popover(isPresented: $showHelp) {
                    GuideHelp {
                        showHelp = false
                        hideGuide = false
                        openConsole(.setup)
                    }
                }
                if quick {
                    Button {
                        panelPinned.toggle()
                        controller?.panel.behavior = panelPinned ? .applicationDefined : .transient
                    } label: {
                        Image(systemName: panelPinned ? "pin.fill" : "pin").frame(width: 20, height: 24)
                    }.help(panelPinned ? "取消固定" : "固定快捷面板")
                    Button { openConsole(selectedTab ?? .overview) } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 20, height: 24)
                    }.help("打开控制台")
                }
                Button(action: model.recheck) {
                    Image(systemName: "arrow.clockwise").frame(width: 20, height: 24)
                }.help("重新核验工具、出口和 IP 信息").disabled(model.probing)
            }.buttonStyle(.plain).frame(height: 68)
            if quick {
                Picker("栏目", selection: $selectedTab) {
                    ForEach(DashboardNavTab.allCases.prefix(5)) { tab in
                        Text(tab.rawValue).tag(Optional(tab))
                    }
                }.labelsHidden().pickerStyle(.segmented).padding(.bottom, 10)
            }
            Divider()
            ScrollView { page }.id(selectedTab)
            Divider()
            HealthStrip(model: model)
            Divider()
            HStack(spacing: 8) {
                Label(model.tool.map { "代理 :\(String($0.port))" } ?? "代理未检测到", systemImage: "network")
                    .foregroundStyle(model.tool == nil ? yellow : .secondary)
                Text(model.tunnels.isEmpty ? "TUN 未发现" : "TUN " + model.tunnels.joined(separator: "、"))
                    .lineLimit(1).truncationMode(.tail).help("可见虚拟接口，不代表受管应用正在经此接口转发")
                Spacer(minLength: 0)
                Button {
                    if updates.available == nil { checkUpdates() } else { showUpdates.toggle() }
                } label: {
                    if let release = updates.available {
                        Label("更新 \(release.tag_name)", systemImage: "arrow.down.circle.fill").fixedSize()
                            .padding(.vertical, 4).padding(.horizontal, 6).background(Color.blue, in: RoundedRectangle(cornerRadius: 5))
                    } else {
                        Label(Project.version, systemImage: "arrow.down.circle").foregroundStyle(.secondary).fixedSize()
                    }
                }.help(updates.status).popover(isPresented: $showUpdates) { UpdateDetails(updates: updates, model: model) }
                if quick {
                    Button { openConsole(.settings) } label: { Image(systemName: "gearshape") }.help("设置")
                    Button { controller?.quit() } label: { Image(systemName: "power") }.help("退出管理器")
                }
                let time = model.checked?.formatted(date: .omitted, time: .standard) ?? "暂无数据"
                Text("最近核对 \(time)").font(.system(size: 10)).foregroundStyle(.secondary)
                    .fixedSize().monospacedDigit().help("当前出口上次成功探测的时间")
            }.font(.caption).buttonStyle(.plain).foregroundStyle(.secondary).frame(height: 36)
        }.padding(.horizontal, 16)
            .frame(width: quick ? 460 : 530, height: quick ? 590 : 660, alignment: .top)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    let model = GuardModel()
    let panel = NSPopover()
    var window: NSWindow!
    var status: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let loginEvent = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == keyAELaunchedAsLogInItem
        if loginEvent { NSApp.setActivationPolicy(.accessory) }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let mainMenu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 Claude Guard", action: #selector(quit), keyEquivalent: "q").target = self
        mainMenu.addItem(withTitle: "Claude Guard", action: nil, keyEquivalent: "").submenu = appMenu
        NSApp.mainMenu = mainMenu
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 691, height: 660),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = Project.title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: Dashboard(model: model, controller: self, quick: false))
        panel.behavior = .transient
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: Dashboard(model: model, controller: self, quick: true))
        panel.contentSize = NSSize(width: 460, height: 590)
        window.center()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.imagePosition = .imageLeft
        status.button?.target = self
        status.button?.action = #selector(clicked)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        model.refreshIcon = { [weak self] in self?.updateIcon() }
        model.visible = { [weak self] in self?.window.isVisible == true || self?.panel.isShown == true }
        model.notify = { NSSound.beep() }
        updateIcon()
        if !loginEvent { show() }
        model.start()
        UpdateCenter.shared.start()
    }

    func updateIcon() {
        guard let button = status?.button else { return }
        let label = " " + model.menuLabel
        if button.title != label {
            let symbol = model.frozen != nil ? "snowflake" :
                model.paused && model.protection.online ? "pause.circle.fill" : model.symbol
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: Project.title)
            button.attributedTitle = NSAttributedString(string: label, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            ])
            // 速率位数改变时不挤动相邻的菜单栏图标。
            status.length = model.ready ? 160 : NSStatusItem.variableLength
        }
        var detail = "\(Project.title) · \(model.mode.title) · \(model.title)"
        detail += "\n\(model.tool?.name ?? "未检测到代理") · \(model.actual) · \(model.exitVerification)"
        if let gate = model.protection.bridge?.gate {
            let counts = gate.counts
            detail += "\n放行 \(counts.admitted) · 拦截 \(counts.blocked) · 断开旧连接 \(counts.revoked) · 活跃 \(gate.connections)"
            detail += "\n上传 \(ByteFormatter.speed(model.rates.up)) · 下载 \(ByteFormatter.speed(model.rates.down))"
        }
        if button.toolTip != detail { button.toolTip = detail }
    }

    @objc func show() {
        if panel.isShown && panel.behavior == .transient { panel.performClose(nil) }
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.tick()
    }

    func windowWillClose(_ notification: Notification) {
        if !panel.isShown { NSApp.setActivationPolicy(.accessory) }
    }

    func popoverDidClose(_ notification: Notification) {
        if !window.isVisible { NSApp.setActivationPolicy(.accessory) }
    }

    func togglePanel() {
        if panel.isShown {
            panel.performClose(nil)
        } else if let button = status.button {
            NSApp.activate(ignoringOtherApps: true)
            // 启动初期或菜单栏空间不足时，状态项可能还没有可见位置。
            if window.isVisible, let view = window.contentView,
               button.window?.screen == nil || button.window?.frame.isEmpty == true {
                let y = view.isFlipped ? view.bounds.maxY - 44 : view.bounds.minY + 22
                let anchor = NSRect(x: 15, y: y, width: 130, height: 22)
                panel.show(relativeTo: anchor, of: view, preferredEdge: .maxX)
            } else {
                panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
            model.tick()
        }
    }

    @objc func clicked() {
        guard NSApp.currentEvent?.type == .rightMouseUp else { togglePanel(); return }
        let menu = NSMenu()
        menu.addItem(withTitle: "打开控制台", action: #selector(show), keyEquivalent: "").target = self
        let open = menu.addItem(withTitle: "打开 Claude", action: #selector(openClaude), keyEquivalent: "")
        open.target = self
        menu.autoenablesItems = false
        open.isEnabled = model.claudeEnabled && model.ready && !model.running
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出管理器并断开通道", action: #selector(quit), keyEquivalent: "q").target = self
        status.menu = menu
        status.button?.performClick(nil)
        status.menu = nil
    }

    @objc func openClaude() {
        model.openClaude()
    }
    @objc func quit() { NSApp.terminate(nil) }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.frozen != nil || (model.protection.bridge?.online == true && model.anyRunning) else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "受管应用仍在运行"
        alert.informativeText = model.frozen != nil ? "退出 Guard 会解冻 Claude 并停止保护，Claude 可能恢复直连。" :
            model.mode == .proxy ? "退出 Guard 会断开本机代理入口，不会阻止直连。" :
            "退出 Guard 会清除 ProxyBridge 规则，受管应用可能恢复直连。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "仍然退出")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { model.stop() }
}

let app = NSApplication.shared
if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: GuardID.host)
    .first(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
    existing.activate(options: [.activateAllWindows])
    exit(0)
}
let delegate = AppDelegate()
app.delegate = delegate
app.run()
