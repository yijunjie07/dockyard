import SwiftUI
import AppKit
import UniformTypeIdentifiers

func bytes(_ n: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .binary
    return f.string(fromByteCount: n)
}

func duration(_ s: Int) -> String {
    if s < 60 { return "\(s) 秒" }
    if s < 3600 { return "\(s / 60) 分 \(s % 60) 秒" }
    return "\(s / 3600) 小时 \(s % 3600 / 60) 分"
}

// MARK: - 主窗口

struct ContentView: View {
    @ObservedObject var runner: Runner
    @ObservedObject var library: Library
    let devices: [DeviceProfile]
    @State private var deviceId: String
    @State private var includeUserdata = true
    @State private var bromMode = false
    @State private var restoreTarget: BackupItem?
    @State private var alertText: String?
    @State private var dropTargeted = false

    init(runner: Runner, library: Library, devices: [DeviceProfile]? = nil) {
        self.runner = runner
        self.library = library
        let devs = devices ?? DeviceProfile.all
        self.devices = devs
        _deviceId = State(initialValue: devs.first?.id ?? "")
    }

    var device: DeviceProfile? { devices.first { $0.id == deviceId } }

    var body: some View {
        Group {
            if runner.job != nil {
                RunView(runner: runner, onClose: {
                    runner.dismiss()
                    library.reload()
                })
            } else {
                home
            }
        }
        .frame(minWidth: 780, minHeight: 600)
        .sheet(item: $restoreTarget) { b in
            RestoreSheet(backup: b, onCancel: { restoreTarget = nil }, onStart: { ud, brom in
                restoreTarget = nil
                runner.start(.restore(b, userdata: ud, brom: brom))
            })
        }
        .alert("没法使用", isPresented: Binding(get: { alertText != nil }, set: { if !$0 { alertText = nil } })) {
            Button("好") { alertText = nil }
        } message: {
            Text(alertText ?? "")
        }
    }

    var home: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 20) {
                newBackupCard.frame(width: 300)
                backupList
            }
            .padding(20)
            Spacer(minLength: 0)
            footer
        }
    }

    var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("Dockyard").font(.title2.weight(.semibold))
                Text("随身 WiFi 整机备份与还原：用数据线连 Mac，在下载模式下读写全部分区。系统坏了、开不了机也能还原。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    // MARK: 新备份

    var newBackupCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("新备份", systemImage: "externaldrive.badge.plus").font(.headline)
            if let dev = device {
                if devices.count > 1 {
                    Picker("设备", selection: $deviceId) {
                        ForEach(devices) { Text($0.name).tag($0.id) }
                    }
                } else {
                    Label(dev.name, systemImage: "wifi.router").foregroundStyle(.secondary)
                }
                if let note = dev.statusNote {
                    Label(note, systemImage: "flask").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                locationRow
                Toggle(isOn: $includeUserdata) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("包含 userdata")
                        if !dev.userdataNote.isEmpty {
                            Text(dev.userdataNote).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.checkbox)
                if dev.supportsBrom {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("连接方式").font(.subheadline)
                        Picker("连接方式", selection: $bromMode) {
                            Text("直连（不拆机）").tag(false)
                            Text("短接（拆机）").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        Text(bromMode ? "只有直连怎么都进不去、引导程序也坏了时才用。需要短接主板测试点。"
                                      : "先点开始，再按提示把 \(dev.shortName) 拔电、插到这台 Mac 上。经常要试几次，正常。")
                            .font(.caption).foregroundStyle(bromMode ? Color.orange : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button {
                    runner.start(.backup(dev, userdata: includeUserdata, brom: bromMode && dev.supportsBrom))
                } label: {
                    Label("开始备份", systemImage: "arrow.down.doc").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(library.currentOffline)
                Text("备份时 \(dev.shortName) 会断网。备份只读，不会改动设备。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("找不到设备配置（devices/*.json），App 不完整，请重新编译。")
                    .font(.callout).foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(nsColor: .separatorColor)))
    }

    var locationRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("保存到").font(.subheadline)
            HStack(spacing: 6) {
                Image(systemName: library.currentOffline ? "externaldrive.badge.xmark"
                                      : isExternal(library.current.path) ? "externaldrive" : "folder")
                    .foregroundStyle(library.currentOffline ? Color.orange : Color.secondary)
                Text(prettyPath(library.current.path))
                    .font(.callout).lineLimit(2).truncationMode(.middle)
                    .help(library.current.path)
                Spacer(minLength: 4)
                Button("更改…", action: chooseLocation)
            }
            if library.currentOffline {
                Text("这个位置所在的磁盘没有连接。插上磁盘，或者换个位置。")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func chooseLocation() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.allowsMultipleSelection = false
        p.prompt = "存到这里"
        p.message = "选择备份保存的位置。每次备份会在里面按设备、按时间各建一个文件夹；选整块磁盘的话，会放在里面的 DockyardBackups 文件夹。"
        if !library.currentOffline { p.directoryURL = library.current }
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try library.setCurrent(url) } catch { alertText = error.localizedDescription }
    }

    // MARK: 已有备份

    func openOther() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.allowedContentTypes = [.zip, .folder]
        p.allowsMultipleSelection = true
        p.prompt = "打开"
        p.message = "选一个备份文件夹、装着备份的文件夹（比如移动硬盘上的 DockyardBackups），或者别的工具做的备份（比如 UFI-TOOLS 的 zip，或者它解压出来的文件夹）。"
        guard p.runModal() == .OK else { return }
        add(p.urls)
    }

    func add(_ urls: [URL]) {
        let r = library.open(urls)
        if !r.problems.isEmpty { alertText = r.problems.joined(separator: "\n") }
    }

    // 不在当前备份位置里的备份：显示它在哪
    func locationNote(_ b: BackupItem) -> String? {
        let cur = library.current.standardizedFileURL.path
        return b.url.standardizedFileURL.path.hasPrefix(cur + "/") ? nil : tilde(b.url.deletingLastPathComponent().path)
    }

    var backupList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("已有备份", systemImage: "archivebox").font(.headline)
                Spacer()
                Button { library.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("刷新")
                Button {
                    try? FileManager.default.createDirectory(at: library.current, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(library.current)
                } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("在访达中打开备份位置").disabled(library.currentOffline)
                Button("打开其他位置的备份…", action: openOther).buttonStyle(.borderless)
            }
            Group {
                if library.items.isEmpty && library.offlineRoots.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray").font(.system(size: 34)).foregroundStyle(.tertiary)
                        Text("还没有备份").foregroundStyle(.secondary)
                        Text("先做一次完整备份，出问题时才能还原。\n备份在别的地方（也支持 UFI-TOOLS 的 zip 和解压出来的文件夹）？点“打开其他位置的备份…”，或者拖到这里。")
                            .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)
                    .background(RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5])).foregroundStyle(.quaternary))
                } else {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(library.items) { b in
                                BackupRow(backup: b, location: locationNote(b),
                                          onCheck: { runner.start(.check(b)) },
                                          onRestore: { restoreTarget = b },
                                          onRemove: b.extra ? { library.remove(b) } : nil)
                            }
                            ForEach(library.offlineRoots, id: \.self) { u in
                                OfflineRootRow(url: u,
                                               isCurrent: u.standardizedFileURL == library.current.standardizedFileURL,
                                               onRemove: { library.removeRoot(u) })
                            }
                        }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 2)
                .opacity(dropTargeted ? 1 : 0).allowsHitTesting(false))
            .dropDestination(for: URL.self) { urls, _ in
                add(urls)
                return true
            } isTargeted: { dropTargeted = $0 }
        }
        .frame(maxWidth: .infinity)
    }

    var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield").foregroundStyle(.secondary)
            Text("备份里有设备的 IMEI 和校准数据：只自己留着，不要发给别人，也不要还原到别的机器上。")
            Spacer()
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct BackupRow: View {
    let backup: BackupItem
    var location: String? = nil
    let onCheck: () -> Void
    let onRestore: () -> Void
    var onRemove: (() -> Void)? = nil

    var icon: (String, Color) {
        if backup.missing { return ("externaldrive.badge.xmark", .secondary) }
        return backup.complete ? ("checkmark.seal.fill", .green) : ("exclamationmark.triangle.fill", .orange)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon.0).font(.title2).foregroundStyle(icon.1).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(backup.title).font(.body.weight(.medium))
                    if backup.userdata { Tag("含 userdata") }
                    if backup.mode == "brom" { Tag("短接") }
                    if backup.isZip { Tag("zip 备份") }
                    if backup.kind == "folder" { Tag("没有校验值") }
                }
                if backup.missing {
                    Text("所在磁盘没有连接：\(prettyPath(backup.url.path))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } else if backup.complete {
                    Text([backup.deviceName, bytes(backup.bytes), "\(backup.partitions) 个分区", backup.firmware ?? "",
                          backup.inspected ? backup.url.lastPathComponent : "",
                          backup.seconds > 0 ? "用时 " + duration(backup.seconds) : ""]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(backup.inspected ? "不能用来还原：\(backup.problem ?? "")" : "不完整，不能用来还原：\(backup.problem ?? "")")
                        .font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                if let l = location, !backup.missing {
                    Label(l, systemImage: "folder").font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            if backup.missing {
                if let r = onRemove { Button("从列表中移除", action: r).help("只是不再显示，不删除任何文件") }
            } else {
                Button { NSWorkspace.shared.activateFileViewerSelecting([backup.url]) } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless).help("在访达中显示")
                if backup.complete {
                    Button("校验", action: onCheck).help("只在电脑上检查备份文件有没有坏，不用连设备")
                    Button("还原…", action: onRestore)
                }
            }
        }
        .padding(12)
        .opacity(backup.missing ? 0.75 : 1)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
        .contextMenu {
            if !backup.missing {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([backup.url]) }
            }
            if let r = onRemove { Button("从列表中移除（不删除文件）", action: r) }
        }
    }
}

// 记得的备份位置，但所在磁盘没连接
struct OfflineRootRow: View {
    let url: URL
    let isCurrent: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.badge.xmark").font(.title2).foregroundStyle(.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(prettyPath(url.path)).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .help(url.path)
                Text(isCurrent ? "当前的备份位置，所在磁盘没有连接。插上后点刷新。"
                               : "这个备份位置所在的磁盘没有连接。插上后点刷新，就能看到里面的备份。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !isCurrent {
                Button("从列表中移除", action: onRemove).help("只是不再显示，不删除任何文件")
            }
        }
        .padding(12)
        .opacity(0.8)
        .background(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.quaternary))
    }
}

struct Tag: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
            .foregroundStyle(Color.accentColor)
    }
}

// MARK: - 还原确认

struct RestoreSheet: View {
    let backup: BackupItem
    let onCancel: () -> Void
    let onStart: (Bool, Bool) -> Void
    @State private var userdata = true
    @State private var brom = false
    @State private var typed = ""

    init(backup: BackupItem, onCancel: @escaping () -> Void, onStart: @escaping (Bool, Bool) -> Void) {
        self.backup = backup
        self.onCancel = onCancel
        self.onStart = onStart
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("把 \(backup.deviceShort) 还原到 \(backup.title)", systemImage: "arrow.uturn.backward.circle")
                .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 6) {
                Text("会先逐个读出 \(backup.deviceShort) 现在的分区和备份比对：一样的跳过，不一样的才写，写完全部读回核对。")
                Text("先核对分区表和 IMEI 所在分区，不是同一台 \(backup.deviceShort) 会停下来问你。")
                Text("校准记录（calinv）和运行时 NV（runtimenv）不写，开机会自己重建。")
                Text("写之前还会检查：设备上有没有没完成的系统更新、备份的系统是不是比现在的旧。")
                switch backup.kind {
                case "zip":
                    Text("这是别的工具做的 zip 备份：没有分区表文件，还原前逐个分区核对；只解压要写的分区。")
                case "packed":
                    Text("这是压缩成 zip 的 Dockyard 备份：照样核对分区表和校验值；只解压要写的分区。")
                case "folder":
                    Text("这是别的工具的备份解压出来的文件夹：没有分区表文件，也没有校验值——文件有没有坏查不出来，只能查空文件、全零和大小。原来的 zip 还在的话，打开 zip 更可靠。")
                        .foregroundStyle(.orange)
                default:
                    EmptyView()
                }
                if backup.userdataSkipped {
                    Text(backup.kind == "packed"
                         ? "zip 里的 userdata 不能直接还原（太大）。要连 userdata 一起还原：先在访达里解压，再打开解压出来的文件夹。"
                         : "里面的 userdata 暂不支持还原，会跳过。")
                }
                if let note = backup.profile?.statusNote {
                    Text("\(backup.deviceName)：\(note)").foregroundStyle(.orange)
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            if backup.userdata {
                Toggle(isOn: $userdata) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("连 userdata 一起还原")
                        Text("\(backup.deviceShort) 上的设置、插件、模块、日志会变回备份那天的样子").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
            if !(userdata && backup.userdata) {
                Label(backup.userdata || backup.userdataSkipped
                      ? "不还原 userdata 时，metadata 也不还原：解开数据的钥匙和系统更新的状态都在里面，必须和 userdata 一起还原。"
                      : "这份备份没有 userdata，所以 metadata 也不还原：解开数据的钥匙在里面，必须和 userdata 一起还原。",
                      systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if backup.profile?.supportsBrom ?? false {
                Picker("连接方式", selection: $brom) {
                    Text("直连（不拆机）").tag(false)
                    Text("短接（拆机）").tag(true)
                }
                .pickerStyle(.segmented)
            }
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("还原过程中不要拔线。确认请输入“还原”两个字：")
                TextField("在这里输入", text: $typed).textFieldStyle(.roundedBorder).frame(width: 110)
            }
            HStack {
                Spacer()
                Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
                Button("开始还原") { onStart(userdata && backup.userdata, brom) }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(typed.trimmingCharacters(in: .whitespaces) != "还原")
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }
}

// MARK: - 运行中

struct RunView: View {
    @ObservedObject var runner: Runner
    let onClose: () -> Void
    @State private var showLog = false
    @State private var confirmCancel = false
    @State private var confirmForce = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(runner.job?.title ?? "").font(.title2.weight(.semibold))
                Spacer()
                if runner.running && runner.stopping {
                    Button("强制停止…") { confirmForce = true }.tint(.red)
                } else if runner.running {
                    Button("取消") {
                        if runner.canCancelSafely { runner.cancel() } else { confirmCancel = true }
                    }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                StepList(runner: runner).frame(width: 200).padding(20)
                Divider()
                VStack(alignment: .leading, spacing: 16) {
                    panel
                    Spacer(minLength: 0)
                    logArea
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .alert("写完当前分区后停止？", isPresented: $confirmCancel) {
            Button("继续还原", role: .cancel) {}
            Button("写完这个分区后停止") { runner.cancel() }
        } message: {
            Text("会等正在写的分区写完再停，不会留下写了一半的分区。停下后 \(runner.job?.deviceShort ?? "设备") 是部分还原的状态，重新还原就行，一样的分区会自动跳过。")
        }
        .alert("强制停止？", isPresented: $confirmForce) {
            Button("等它写完", role: .cancel) {}
            Button("强制停止", role: .destructive) { runner.cancel() }
        } message: {
            Text("会中断正在写的分区，它可能只写了一半，设备可能开不了机。之后重新还原会重写它。")
        }
    }

    @ViewBuilder var panel: some View {
        if let o = runner.outcome {
            ResultPanel(outcome: o, job: runner.job, onClose: onClose, onShowLog: { showLog = true })
        } else if let a = runner.ask {
            AskPanel(ask: a, job: runner.job) { runner.answer($0) }
        } else if runner.waiting {
            Card(icon: "cable.connector", tint: .accentColor) {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("现在把 \(runner.job?.deviceShort ?? "设备") 用数据线插到这台 Mac 上").font(.title3.weight(.medium))
                }
                Text("最多等 5 分钟。插上后几秒内会进入下载模式。").foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if runner.stopping {
                    Label("正在停止：等当前分区写完就停（\(runner.progress.part.isEmpty ? "请稍候" : runner.progress.part)）",
                          systemImage: "hourglass")
                        .font(.callout.weight(.medium)).foregroundStyle(.orange)
                }
                ProgressPanel(runner: runner)
            }
        }
    }

    var logArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showLog.toggle() }
            } label: {
                Label(showLog ? "隐藏详细日志" : "显示详细日志", systemImage: showLog ? "chevron.down" : "chevron.right")
            }
            .buttonStyle(.borderless).font(.caption)
            if showLog {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(runner.log.isEmpty ? "（还没有输出）" : String(runner.log.suffix(60_000)))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(height: 180)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
                    .onChange(of: runner.log) { proxy.scrollTo("end", anchor: .bottom) }
                    .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        }
    }
}

struct StepList: View {
    @ObservedObject var runner: Runner

    var body: some View {
        let steps = runner.job?.steps ?? []
        let cur = steps.firstIndex { $0.0 == runner.stage } ?? 0
        let finished = runner.outcome?.ok == true
        let failed = runner.outcome != nil && runner.outcome?.ok != true
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                HStack(spacing: 10) {
                    ZStack {
                        if finished || i < cur {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if i == cur && failed {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                        } else if i == cur {
                            Image(systemName: "circle.inset.filled").foregroundStyle(Color.accentColor)
                        } else {
                            Image(systemName: "circle").foregroundStyle(.tertiary)
                        }
                    }
                    .font(.system(size: 16))
                    Text(s.1)
                        .foregroundStyle(i <= cur || finished ? .primary : .secondary)
                        .fontWeight(i == cur && !finished ? .semibold : .regular)
                }
            }
        }
    }
}

struct Card<Content: View>: View {
    let icon: String
    let tint: Color
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon).font(.system(size: 30)).foregroundStyle(tint).frame(width: 40)
            VStack(alignment: .leading, spacing: 10) { content }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 12).fill(tint.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.25)))
    }
}

struct ProgressPanel: View {
    @ObservedObject var runner: Runner

    var body: some View {
        let p = runner.progress
        VStack(alignment: .leading, spacing: 12) {
            Text(runner.stageText.isEmpty ? "准备中…" : runner.stageText).font(.title3.weight(.medium))
            if let f = p.fraction {
                ProgressView(value: f)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            HStack(spacing: 16) {
                if p.total > 0 {
                    Text("\(bytes(p.done)) / \(bytes(p.total))")
                    if p.speed > 0 { Text("\(bytes(p.speed))/秒") }
                    if let e = p.eta { Text("还要约 \(duration(e))") }
                } else if p.n > 0 {
                    Text("第 \(p.i) / \(p.n) 个")
                }
                Spacer()
                if !p.part.isEmpty {
                    Text(stepName(p.step) + p.part).font(.callout.monospaced())
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            if let last = runner.messages.last {
                Text(last).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    func stepName(_ s: String) -> String {
        switch s {
        case "compare": return "比对 "
        case "write": return "写入 "
        case "verify": return "核对 "
        default: return ""
        }
    }
}

struct AskPanel: View {
    let ask: Ask
    let job: Job?
    let reply: (String) -> Void
    @State private var typed = ""
    @State private var showDetail = false

    var brom: Bool { job?.brom ?? false }
    var dev: String { job?.deviceShort ?? "设备" }

    var warningTitle: String {
        switch ask.id {
        case "pending_update": return "\(dev) 上有没完成的系统更新"
        case "older_system": return "备份的系统比 \(dev) 现在的旧"
        case "zero_parts": return "备份里有关键分区是空的"
        default: return "备份里带着一条开机命令"
        }
    }

    var body: some View {
        switch ask.id {
        case "plug":
            Card(icon: "powerplug", tint: .accentColor) {
                Text(ask.attempt > 1 ? "第 \(ask.attempt) 次尝试" : "准备连接").font(.title3.weight(.medium))
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 把 \(dev) 从现在的电源（充电头、电脑）上拔下来，等 10 秒")
                    if brom { Text("2. 准备好短接主板测试点") }
                    Text("\(brom ? 3 : 2). 点下面的“继续”，然后\(brom ? "一边短接、一边" : "")用数据线把 \(dev) 插到这台 Mac 上")
                    Text("用能传数据的线，直接插 Mac，不要经过扩展坞。").foregroundStyle(.secondary).font(.callout)
                }
                Button("继续") { reply("") }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        case "retry":
            Card(icon: "exclamationmark.triangle", tint: .orange) {
                Text("没有连上下载模式").font(.title3.weight(.medium))
                let rest = ask.msg.replacingOccurrences(of: "没有连上下载模式。", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                Text(rest.isEmpty ? "直连经常要试几次。拔掉 \(dev)，等 10 秒，再试一次。" : rest)
                if !ask.detail.isEmpty {
                    DisclosureGroup("工具输出", isExpanded: $showDetail) {
                        Text(ask.detail).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                }
                HStack {
                    Button("再试一次") { reply("") }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    Button("放弃") { reply("q") }
                }
            }
        case "wechat":
            Card(icon: "message", tint: .orange) {
                Text("请先退出微信").font(.title3.weight(.medium))
                Text("微信 Mac 版会去探测新插上的 USB 设备，可能把设备抢走，导致连不上。")
                Button("已经退出，继续") { reply("") }.buttonStyle(.borderedProminent)
            }
        case "identity":
            Card(icon: "person.crop.circle.badge.questionmark", tint: .red) {
                Text("这个备份可能不是这台 \(dev) 的").font(.title3.weight(.medium))
                Text("\(ask.part) 分区（存 IMEI 等设备专属数据）和备份不一样。可能插错了机器，也可能是它本身坏了。")
                HStack {
                    Text("确定要继续写入，请输入“继续”：")
                    TextField("在这里输入", text: $typed).textFieldStyle(.roundedBorder).frame(width: 110)
                }
                HStack {
                    Button("停止，什么都不写") { reply("no") }.keyboardShortcut(.cancelAction)
                    Button("继续写入") { reply("继续") }.tint(.red)
                        .disabled(typed.trimmingCharacters(in: .whitespaces) != "继续")
                }
            }
        case "pending_update", "older_system", "backup_command", "zero_parts":
            Card(icon: "exclamationmark.triangle.fill", tint: .orange) {
                Text(warningTitle).font(.title3.weight(.medium))
                Text(ask.msg.split(separator: "\n").filter { !$0.contains("请输入 继续") }.joined(separator: "\n"))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("确定要继续，请输入“继续”：")
                    TextField("在这里输入", text: $typed).textFieldStyle(.roundedBorder).frame(width: 110)
                }
                HStack {
                    Button("停止，什么都不写") { reply("no") }.keyboardShortcut(.cancelAction)
                    Button("继续") { reply("继续") }.tint(.orange)
                        .disabled(typed.trimmingCharacters(in: .whitespaces) != "继续")
                }
            }
        default:
            Card(icon: "questionmark.circle", tint: .accentColor) {
                Text(ask.msg)
                HStack {
                    TextField("", text: $typed).textFieldStyle(.roundedBorder).frame(width: 160)
                    Button("确定") { reply(typed) }
                }
            }
        }
    }
}

struct ResultPanel: View {
    let outcome: Outcome
    let job: Job?
    let onClose: () -> Void
    let onShowLog: () -> Void

    var body: some View {
        let tint: Color = outcome.ok ? .green : (outcome.cancelled ? .secondary : (outcome.code == 2 ? .orange : .red))
        Card(icon: outcome.ok ? "checkmark.circle.fill" : (outcome.cancelled ? "stop.circle" : "xmark.octagon.fill"), tint: tint) {
            Text(outcome.ok ? "完成" : (outcome.cancelled ? "已取消" : "没有完成")).font(.title2.weight(.semibold))
            Text(outcome.msg).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !outcome.summary.isEmpty {
                Text("本次：" + outcome.summary).font(.callout).foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if case .backup? = job, outcome.ok {
                Text("里面有这台 \(job?.deviceShort ?? "设备") 的 IMEI 和校准数据，只自己留着。").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("完成", action: onClose).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                if let p = outcome.path {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                }
                if !outcome.ok && !outcome.cancelled {
                    Button("显示日志", action: onShowLog)
                }
            }
        }
    }
}
