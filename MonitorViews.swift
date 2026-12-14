import SwiftUI
import UniformTypeIdentifiers

struct TargetSummary: View {
    @ObservedObject var model: GuardModel
    let manage: () -> Void
    @State private var detail: GuardTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(action: manage) {
                    Label("应用监控 (\(model.enabledTargets.count))", systemImage: "square.grid.2x2")
                }.buttonStyle(.plain).font(.headline).help("管理应用")
                Spacer()
                if let gate = model.protection.bridge?.gate {
                    Text("通道累计 " + ByteFormatter.total(gate.uploaded + gate.downloaded))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(model.enabledTargets) { item in
                HStack(spacing: 8) {
                    Button { detail = item } label: { TargetIcon(item: item) }
                        .buttonStyle(.plain).help("查看 \(item.name) 的进程与通道详情")
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(item.name).fontWeight(.semibold).lineLimit(1).help(item.path)
                            if item.pinned { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                        }
                        if let reading = model.readings[item.id], let up = reading.bytesOut, let down = reading.bytesIn {
                            Text("↑ \(ByteFormatter.total(up))   ↓ \(ByteFormatter.total(down))")
                                .monospacedDigit().help("系统可归属的进程流量，包含非代理流量，不计入通道累计")
                        } else {
                            Text(model.isRunning(item) ? "进程流量暂无数据" : "未运行")
                        }
                    }.font(.callout)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        if item.path == Route.claude && model.frozen != nil {
                            Text("已冻结").foregroundStyle(.yellow)
                        } else if model.filtering {
                            Text(model.paused ? "规则已载入 · 暂停" : "规则已载入").foregroundStyle(.cyan)
                        } else {
                            Text(model.launched(item) ? "已传入代理" : model.mode == .system ? "规则未载入" : "接入未确认")
                        }
                        Text(model.isRunning(item) ? "运行中" : item.isApp ? "桌面应用" : "命令行")
                            .foregroundStyle(.secondary)
                    }.font(.caption)
                    if item.isApp {
                        Button { model.openTarget(item) } label: { Image(systemName: "arrow.up.forward.app") }
                            .disabled(!model.ready || model.isRunning(item)).help("从 Guard 启动 \(item.name)")
                    } else {
                        Button {
                            if let port = model.protection.bridge?.port { copyText("http://127.0.0.1:\(port)") }
                        } label: { Image(systemName: "doc.on.doc") }
                        .disabled(!model.ready).help("复制本次通道的代理地址")
                    }
                }.padding(9).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
            }
            if model.enabledTargets.isEmpty { Button("添加应用", action: manage) }
        }.popover(item: $detail) { item in
            let reading = model.readings[item.id]
            VStack(alignment: .leading, spacing: 9) {
                HStack { TargetIcon(item: item); Text(item.name).font(.headline) }
                Text(item.path).font(.caption).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                Divider()
                Text("已识别进程：\(reading?.pids.count ?? 0)")
                Text("进程上传：\(reading?.bytesOut.map(ByteFormatter.total) ?? "暂无数据")")
                Text("进程下载：\(reading?.bytesIn.map(ByteFormatter.total) ?? "暂无数据")")
                Divider()
                Text("共享通道：\(model.mode.title)")
                Text("探测出口：\(model.actual) · \(model.exitVerification)")
                Text("出口为通道检测结果，未按应用单独核验。").font(.caption).foregroundStyle(.secondary)
            }.padding(16).frame(width: 286)
        }
    }
}

private struct TargetIcon: View {
    let item: GuardTarget
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
            .resizable().scaledToFit().frame(width: 27, height: 27)
    }
}

struct MonitorEditor: View {
    @ObservedObject var model: GuardModel
    @Binding var draft: [GuardTarget]?
    @State private var cli = false
    @State private var query = ""
    @State private var executable = ""
    @State private var feedback = ""
    private var items: [GuardTarget] { draft ?? model.targets }

    private func add(_ item: GuardTarget?) {
        guard var item, item.isApp != cli else {
            feedback = "无法唯一识别该程序，请选择独立的应用或可执行文件。"
            return
        }
        guard !items.contains(where: { $0.id == item.id }) else { feedback = "该程序已添加"; return }
        item.enabled = true
        draft = items + [item]
        feedback = ""
        executable = ""
    }

    private func edit(_ item: GuardTarget, _ change: (inout GuardTarget) -> Void) {
        var list = items
        guard let index = list.firstIndex(where: { $0.id == item.id }) else { return }
        change(&list[index])
        draft = list
        feedback = ""
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("类型", selection: $cli) {
                    Text("本机应用 (.app)").tag(false)
                    Text("命令行 / 后台进程").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                Button {
                    let dialog = NSOpenPanel()
                    dialog.canChooseDirectories = false
                    dialog.allowedContentTypes = cli ? [.item] : [.applicationBundle]
                    if dialog.runModal() == .OK, let url = dialog.url { add(GuardTarget.candidate(url)) }
                } label: { Image(systemName: "folder.badge.plus") }.help("从访达选择")
                Button { model.scanApps(manual: true) } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.scanningApps).help("重新扫描应用")
            }
            if cli {
                HStack {
                    TextField("进程名或可执行文件绝对路径", text: $executable)
                        .onSubmit { add(AppReading.resolveCLI(executable)) }
                    Button("添加") { add(AppReading.resolveCLI(executable)) }.disabled(executable.isEmpty)
                }
                Text("按可执行文件匹配，不记录参数。代理模式下，命令行程序需在自身设置中使用本机入口。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                TextField("搜索应用或路径", text: $query)
                let matches = model.installedApps.filter { query.isEmpty || $0.path.localizedCaseInsensitiveContains(query) }
                if model.scanningApps && matches.isEmpty { ProgressView().controlSize(.small) }
                else if !model.autoScanAI && model.installedApps.isEmpty { Button("扫描本机应用") { model.scanApps(manual: true) } }
                else if matches.isEmpty { Text("没有匹配的应用").foregroundStyle(.secondary) }
                ForEach(matches) { item in
                    HStack {
                        TargetIcon(item: item)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).lineLimit(1)
                            Text(item.url.deletingLastPathComponent().path).font(.caption)
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        if items.contains(where: { $0.id == item.id }) {
                            Text("已添加").font(.caption).foregroundStyle(.mint)
                        } else if model.ignoredAI.contains(item.discoveryKey) {
                            Button("恢复添加") { add(item) }.controlSize(.small).help("本机已排除，恢复后需应用更改")
                        } else {
                            Button { add(item) } label: { Label("添加", systemImage: "plus") }.controlSize(.small)
                        }
                    }.padding(.vertical, 2)
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("管理应用 · 已选 \(items.filter(\.enabled).count)").font(.headline)
                Spacer()
                Button("撤销") { draft = nil; feedback = "" }.disabled(draft == nil)
                Button("应用更改") {
                    if let issue = model.saveTargets(items) { feedback = issue }
                    else { draft = nil; feedback = "" }
                }.buttonStyle(.borderedProminent).disabled(items == model.targets)
            }
            if !feedback.isEmpty { Text(feedback).foregroundStyle(.yellow).font(.caption) }
            if !model.discoveryNote.isEmpty { Text(model.discoveryNote).font(.caption).foregroundStyle(.secondary) }
            if items != model.targets { Text("更改尚未生效").foregroundStyle(.orange).font(.caption) }
            ForEach(items.sorted { $0.pinned && !$1.pinned }) { item in
                HStack(spacing: 10) {
                    TargetIcon(item: item)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).fontWeight(.medium)
                        Text(item.path).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }.help(item.path).lineLimit(1)
                    Spacer()
                    Button { edit(item) { $0.pinned.toggle() } } label: {
                        Image(systemName: item.pinned ? "star.fill" : "star").foregroundStyle(item.pinned ? Color.yellow : .secondary)
                    }.help(item.pinned ? "取消置顶" : "置顶")
                    Toggle(item.name, isOn: Binding(get: { item.enabled }, set: { value in edit(item) { $0.enabled = value } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    Button { draft = items.filter { $0.id != item.id }; feedback = "" } label: {
                        Image(systemName: "trash")
                    }.help("移出列表并停止自动添加，不删除本机应用")
                }.buttonStyle(.plain).padding(8).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            }
            Divider()
            choices
        }.onAppear { model.scanApps() }
    }
}
