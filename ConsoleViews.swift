import SwiftUI
import Charts

// 导航、统计区间与告警交互改编自 Denszh/ai-net-guard，见 AI-NetGuard-LICENSE.txt。
struct RateChart: View {
    let samples: [TrafficLog.Sample]

    var body: some View {
        if let last = samples.last, samples.contains(where: { $0.up > 0 || $0.down > 0 }) {
            Chart(samples) { sample in
                LineMark(x: .value("时间", sample.id), y: .value("上传", sample.up),
                         series: .value("方向", "上传")).foregroundStyle(.cyan)
                LineMark(x: .value("时间", sample.id), y: .value("下载", sample.down),
                         series: .value("方向", "下载")).foregroundStyle(.green)
            }
            .chartXScale(domain: last.id.addingTimeInterval(-60)...last.id)
            .chartXAxis(.hidden).chartYAxis(.hidden)
        } else {
            Label("近 60 秒暂无转发流量", systemImage: "waveform.path.ecg")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct GateSummary: View {
    @ObservedObject var model: GuardModel

    private func metric(_ label: String, _ value: Int, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(String(value)).font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(color)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity)
    }

    var body: some View {
        if let bridge = model.protection.bridge {
            let gate = bridge.gate
            let counts = gate.counts
            let state = !bridge.online ? "未开启" : model.paused ? "已暂停" : model.ready ? "已开启" : "未放行"
            let entrance = bridge.port.map { "127.0.0.1:\(String($0))" } ?? "未开启"
            let upstream = bridge.upstream == 0 ? "未放行" : "127.0.0.1:\(String(bridge.upstream))"
            let verification = gate.verifying ? "\(gate.waiting) 条等待核验" : model.probing ? "复检中" : model.exitVerification
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(gate.mode.title, systemImage: gate.mode == .system ? "shield" : "network").font(.headline)
                    Text(state).font(.caption.weight(.medium)).foregroundStyle(model.ready ? Color.green : .secondary)
                    Spacer()
                    Text("已选 \(model.enabledTargets.count) · 运行 \(model.enabledTargets.filter(model.isRunning).count)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text("入口 \(entrance)")
                    Image(systemName: "arrow.right")
                    Text("上游 \(upstream)")
                }.font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                HStack(spacing: 0) {
                    metric("放行", counts.admitted, .green)
                    metric("拦截", counts.blocked, .orange)
                    metric("断开旧连接", counts.revoked, .yellow)
                    metric("活跃", gate.connections, .cyan)
                }
                Divider()
                HStack {
                    Text(gate.mode == .system ? "系统拦截 \(counts.systemBlocks) · 入口拒绝 \(counts.rejected)" : "仅统计经本机入口的连接")
                    Spacer()
                    Text("出口核验：\(verification)")
                }.font(.caption).foregroundStyle(.secondary)
            }.monospacedDigit().padding(11)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
        }
    }
}

enum StatsRange: String, CaseIterable, Identifiable {
    case today = "今日"
    case sevenDays = "近 7 天"
    case thirtyDays = "近 30 天"
    case custom = "自定义"
    var id: String { rawValue }
}

struct StatsTabView: View {
    @ObservedObject var model: GuardModel
    @State private var range: StatsRange = .today
    @State private var start = Calendar.current.startOfDay(for: Date())
    @State private var end = Calendar.current.startOfDay(for: Date())

    private var bounds: ClosedRange<Date> {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        switch range {
        case .today: return today...today
        case .sevenDays: return cal.date(byAdding: .day, value: -6, to: today)!...today
        case .thirtyDays: return cal.date(byAdding: .day, value: -29, to: today)!...today
        case .custom: return cal.startOfDay(for: min(start, end))...cal.startOfDay(for: max(start, end))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("通道流量").font(.headline)
            Picker("区间", selection: $range) {
                ForEach(StatsRange.allCases) { item in Text(item.rawValue).tag(item) }
            }.labelsHidden().pickerStyle(.segmented)
            if range == .custom {
                let earliest = Calendar.current.date(byAdding: .day, value: -89, to: Calendar.current.startOfDay(for: .now))!
                HStack {
                    DatePicker("从", selection: $start, in: earliest...Date(), displayedComponents: .date)
                    DatePicker("至", selection: $end, in: earliest...Date(), displayedComponents: .date)
                }.controlSize(.small)
            }
            let days = model.traffic.daily.filter { bounds.contains($0.id) }
            HStack {
                Label("上传 " + ByteFormatter.total(days.reduce(0) { $0 + $1.up }), systemImage: "arrow.up")
                    .foregroundStyle(.cyan)
                Spacer()
                Label("下载 " + ByteFormatter.total(days.reduce(0) { $0 + $1.down }), systemImage: "arrow.down")
                    .foregroundStyle(.green)
            }.monospacedDigit()
            if days.isEmpty {
                Text("所选日期暂无转发记录").foregroundStyle(.secondary)
            } else if range != .today {
                Chart(days) { day in
                    BarMark(x: .value("日期", day.id, unit: .day), y: .value("上传", Double(day.up) / 1024))
                        .foregroundStyle(.cyan)
                    BarMark(x: .value("日期", day.id, unit: .day), y: .value("下载", Double(day.down) / 1024))
                        .foregroundStyle(.green)
                }.chartYAxisLabel("KB").frame(height: 126)
            }
            Divider()
            Text("实时速率 · 近 60 秒").font(.headline)
            RateChart(samples: model.traffic.recent).frame(height: 86)
            let peak = model.traffic.recent
            HStack {
                Text("上传峰值 " + ByteFormatter.speed(peak.map(\.up).max() ?? 0)).foregroundStyle(.cyan)
                Spacer()
                Text("下载峰值 " + ByteFormatter.speed(peak.map(\.down).max() ?? 0)).foregroundStyle(.green)
            }.font(.callout).monospacedDigit()
            if model.protection.bridge != nil {
                Divider()
                GateSummary(model: model)
                Text("本次运行按模式累计。断开旧连接只计主动撤销，不含正常结束。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

enum ConnectionsSubTab: String, CaseIterable, Identifiable {
    case live = "实时连接"
    case sessions = "会话历史"
    var id: String { rawValue }
}

struct ConnectionsTabView: View {
    @ObservedObject var model: GuardModel
    @State private var subTab: ConnectionsSubTab = .live
    @State private var onlyRevoked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $subTab) {
                ForEach(ConnectionsSubTab.allCases) { item in Text(item.rawValue).tag(item) }
            }.labelsHidden().pickerStyle(.segmented)
            if let gate = model.protection.bridge?.gate {
                if subTab == .sessions {
                    Toggle("仅显示被撤销的连接", isOn: $onlyRevoked)
                } else {
                    Text("当前 \(gate.connections) 条连接 · \(gate.waiting) 条等待核验")
                }
                let rows = subTab == .live ? gate.active.values.sorted { $0.id > $1.id } :
                    gate.history.filter { !onlyRevoked || $0.revoked }
                if rows.isEmpty {
                    ContentUnavailableView(subTab == .live ? "暂无转发连接" : "暂无会话记录",
                                           systemImage: "arrow.left.arrow.right")
                }
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("#\(row.id)  \(row.mode.title)  ·  127.0.0.1:\(String(row.port))")
                            Spacer()
                            Text(row.revoked ? "已撤销" : row.ended == nil ? "转发中" : "已结束")
                                .foregroundStyle(row.revoked ? Color.yellow : .secondary)
                        }
                        HStack {
                            Text(row.started, style: .time)
                            if let ended = row.ended { Text("至"); Text(ended, style: .time) }
                            Spacer()
                            Label(ByteFormatter.total(row.uploaded), systemImage: "arrow.up")
                            Label(ByteFormatter.total(row.downloaded), systemImage: "arrow.down")
                        }.font(.caption).foregroundStyle(.secondary)
                    }.monospacedDigit()
                    Divider()
                }
                Text("只记录本机入口，本次运行保留最近 100 条。").font(.caption).foregroundStyle(.secondary)
            } else { Text("当前扩展未提供会话明细") }
        }
    }
}

enum ToolsSubTab: String, CaseIterable, Identifiable {
    case audit = "体检"
    case rules = "规则"
    case dryRun = "演练"
    var id: String { rawValue }
}

struct ToolsTabView: View {
    @ObservedObject var model: GuardModel
    @State var subTab: ToolsSubTab = .audit
    @State private var drill: Drill = .disconnect
    @State private var results: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: $subTab) {
                ForEach(ToolsSubTab.allCases) { item in Text(item.rawValue).tag(item) }
            }.labelsHidden().pickerStyle(.segmented)
            switch subTab {
            case .audit:
                let checks = model.channelChecks
                Text("网络体检 · \(model.channelScore)/100 · \(checks.filter(\.passed).count)/\(checks.count) 项就绪").font(.headline)
                ForEach(checks.indices, id: \.self) { i in
                    let check = checks[i]
                    HStack {
                        Image(systemName: check.passed ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(check.passed ? .green : .yellow)
                        Text(check.label)
                        Spacer()
                        Text("\(check.passed ? check.points : 0)/\(check.points)")
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                Text("TUN 接口：\(model.tunnels.isEmpty ? "未发现" : model.tunnels.joined(separator: "、"))")
                Text("出口探测成功率：\(model.score)")
                Text("网络状态不代表账号风险。虚拟接口存在不等于应用经过该接口。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("重新体检", action: model.recheck).disabled(model.probing)
            case .rules:
                Text("已选 \(model.enabledTargets.count) 个应用 · \(model.mode.title)").font(.headline)
                Text(model.protection.message).foregroundStyle(model.filtering ? .green : .yellow)
                if let bridge = model.protection.bridge {
                    Text("本机入口：\(bridge.port.map { "127.0.0.1:\($0)" } ?? "未开启")")
                    Text("上游许可：\(bridge.upstream == 0 ? "未放行" : "127.0.0.1:\(bridge.upstream)")")
                    if bridge.filtering, let port = bridge.port, let data = try? ProxyBridge.profile(port: port, selection: bridge.targets),
                       let json = try? JSONSerialization.jsonObject(with: data),
                       let formatted = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
                        let text = String(decoding: formatted, as: UTF8.self)
                        HStack {
                            Text("ProxyBridge · 已载入的配置").font(.headline)
                            Spacer()
                            Button { copyText(text) } label: { Image(systemName: "doc.on.doc") }.help("复制当前规则")
                        }
                        Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    } else if model.mode == .proxy {
                        Text("仅在 Guard 启动应用时传入代理。不会阻止其他路径或桌面直接启动的连接。")
                    }
                }
            case .dryRun:
                Text("断线保护演练 · \(model.mode.title)").font(.headline)
                Picker("场景", selection: $drill) {
                    ForEach(Drill.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.onChange(of: drill) { _, _ in results = [] }
                Button("开始演练") { results = drill.run(mode: model.mode) }
                Text("仅对临时测试进程验证冻结和恢复，不影响 Claude 或当前连接。").foregroundStyle(.secondary).font(.caption)
                ForEach(results, id: \.self) { result in Label(result, systemImage: "arrow.right") }
            }
        }.onChange(of: model.mode) { _, _ in results = [] }
    }
}

func copyText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

struct AlertsTabView: View {
    @ObservedObject var model: GuardModel
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本次运行告警 (\(model.warnings.count))").font(.headline)
                Spacer()
                if !model.warnings.isEmpty {
                    Button { copyText(model.warnings.joined(separator: "\n")) } label: {
                        Image(systemName: "doc.on.doc")
                    }.help("复制告警")
                    Button { confirmClear = true } label: { Image(systemName: "trash") }.help("清空告警")
                }
            }
            Divider()
            if model.warnings.isEmpty {
                ContentUnavailableView("本次运行暂无告警", systemImage: "bell")
            } else {
                ForEach(model.warnings.indices, id: \.self) { i in
                    Label(model.warnings[i], systemImage: "exclamationmark.triangle").monospacedDigit()
                        .foregroundStyle(.yellow).textSelection(.enabled)
                    Divider()
                }
            }
        }.alert("清空本次运行的告警？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive, action: model.clearWarnings)
        }
    }
}
