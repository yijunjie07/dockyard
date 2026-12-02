import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var runner: Runner?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let r = runner, r.running else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "还在\(r.job?.title ?? "运行")，确定退出？"
        let safe = r.canCancelSafely && !r.stopping
        a.informativeText = safe
            ? "退出会中止这次操作。"
            : "正在往 \(r.job?.deviceShort ?? "设备") 写入。会等当前分区写完再停止并退出，不会留下写了一半的分区；"
              + "之后设备是部分还原的状态，重新还原就行。"
        a.alertStyle = .warning
        a.addButton(withTitle: "继续运行")
        a.addButton(withTitle: safe ? "退出" : "写完当前分区后退出")
        if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        if safe {
            r.cancel()
            Thread.sleep(forTimeInterval: 1.0)   // 给 dockyard.py 一点时间关掉 spd_dump
            return .terminateNow
        }
        r.onFinished = { NSApp.reply(toApplicationShouldTerminate: true) }
        if !r.stopping { r.cancel() }
        return .terminateLater
    }
}

@main
struct DockyardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var runner = Runner()
    @StateObject private var library = Library()

    init() {
        // 内部自检用：Dockyard --snapshot <目录>，把几个界面状态画成 PNG 后退出
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Snapshot.run(to: URL(fileURLWithPath: args[i + 1]))
        }
    }

    var body: some Scene {
        WindowGroup("Dockyard") {
            ContentView(runner: runner, library: library)
                .onAppear { delegate.runner = runner }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

// 不显示窗口，把视图渲染成图片（用来检查界面，不截屏幕）
enum Snapshot {
    static func run(to dir: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f50 = DeviceProfile.find("zte-f50")
            ?? DeviceProfile(id: "zte-f50", name: "ZTE F50", shortName: "F50",
                             userdataNote: "UFI-TOOLS 设置、插件、Magisk 模块等；约 20 GiB，多 20 分钟左右",
                             modes: ["brom", "direct"])
        let other = DeviceProfile(id: "demo-x", name: "示例设备 X", shortName: "X", userdataNote: "", modes: ["direct"])
        let home = "/Users/x/DockyardBackups"
        func item(_ root: String, _ stamp: String, complete: Bool = true, problem: String? = nil, bytes: Int64,
                  parts: Int, userdata: Bool, mode: String = "direct", seconds: Int, extra: Bool = false,
                  missing: Bool = false) -> BackupItem {
            BackupItem(device: "zte-f50", stamp: stamp, url: URL(fileURLWithPath: "\(root)/zte-f50/\(stamp)"),
                       complete: complete, problem: problem, bytes: bytes, partitions: parts, userdata: userdata,
                       mode: mode, firmware: complete ? "F50_FLYMODEM_ZYV1.0.0B09" : nil, seconds: seconds,
                       extra: extra, missing: missing)
        }
        let zipItem = BackupItem(device: "zte-f50", stamp: "20261016-193948",
                                 url: URL(fileURLWithPath: "/Users/x/Desktop/backup_4652.zip"), complete: true, problem: nil,
                                 bytes: 5_678_321_192, partitions: 73, userdata: false, mode: "direct", firmware: nil,
                                 seconds: 0, extra: true, kind: "zip")
        let folderItem = BackupItem(device: "zte-f50", stamp: "20261016-193948",
                                    url: URL(fileURLWithPath: "/Users/x/Desktop/backup_4652"), complete: true, problem: nil,
                                    bytes: 5_678_321_192, partitions: 73, userdata: false, mode: "direct", firmware: nil,
                                    seconds: 0, extra: true, kind: "folder")
        let packedItem = BackupItem(device: "zte-f50", stamp: "20261128-090010",
                                    url: URL(fileURLWithPath: "/Volumes/网盘同步/20261128-090010.zip"), complete: true,
                                    problem: nil, bytes: 27_400_000_000, partitions: 74, userdata: false, mode: "direct",
                                    firmware: "F50_FLYMODEM_ZYV1.0.0B09", seconds: 1980, extra: true, kind: "packed",
                                    userdataSkipped: true)
        let demoBackups = [
            item(home, "20261130-150212", bytes: 27_400_000_000, parts: 74, userdata: true, seconds: 1980),
            item(home, "20261130-142233", complete: false, problem: "isedata：文件不存在", bytes: 5_100_000_000,
                 parts: 0, userdata: false, seconds: 0),
            item(home, "20261128-090010", bytes: 6_050_000_000, parts: 73, userdata: false, mode: "brom", seconds: 640),
        ]
        let multiLocation = Library(demo: [
            item("/Volumes/备份盘/DockyardBackups", "20261201-210500", bytes: 27_500_000_000, parts: 74, userdata: true, seconds: 2040),
            demoBackups[0],
            item("/Users/x/Downloads/别人发我的", "20261120-080000", bytes: 6_000_000_000, parts: 73, userdata: false,
                 seconds: 610, extra: true),
            zipItem,
            folderItem,
            packedItem,
            item("/Volumes/旧U盘/备份", "20261015-120000", complete: false, problem: "所在磁盘没有连接", bytes: 0, parts: 0,
                 userdata: false, seconds: 0, extra: true, missing: true),
        ], offline: [URL(fileURLWithPath: "/Volumes/旧移动硬盘/DockyardBackups")], current: "/Volumes/备份盘/DockyardBackups")
        let none = Library(demo: [])
        func runner(_ f: (Runner) -> Void) -> Runner { let r = Runner(); f(r); return r }
        func running(_ f: (Runner) -> Void) -> AnyView { AnyView(ContentView(runner: runner(f), library: none)) }
        let backup = Job.backup(f50, userdata: true, brom: false)
        let states: [(String, AnyView)] = [
            ("1-home", AnyView(ContentView(runner: Runner(), library: Library(demo: demoBackups), devices: [f50]))),
            ("2-home-empty", AnyView(ContentView(runner: Runner(), library: none, devices: [f50]))),
            ("3-plug", running { $0.job = backup; $0.stage = "connect"; $0.running = true
                $0.ask = Ask(id: "plug", msg: "", attempt: 1, detail: "", part: "") }),
            ("4-wait", running { $0.job = backup; $0.stage = "connect"; $0.running = true; $0.waiting = true }),
            ("5-retry", running { $0.job = backup; $0.stage = "connect"; $0.running = true
                $0.ask = Ask(id: "retry", msg: "没有连上下载模式。 直连已经失败 3 次。可以继续重试，或者放弃后改用短接模式。",
                             attempt: 3, detail: "Waiting for boot_diag/cali_diag/dl_diag connection (300s)\nError writing to serial port", part: "") }),
            ("6-reading", running { $0.job = backup; $0.stage = "userdata"; $0.running = true
                $0.stageText = "读取 userdata（20 GiB，比较久）"
                $0.progress = Progress(done: 9_800_000_000, total: 27_300_000_000, speed: 14_200_000, eta: 1232, i: 0, n: 0, part: "userdata", step: "")
                $0.messages = ["✓ 已进入下载模式（FDL2）"]
                $0.log = "save dir is /var/folders/x/T/dyAbc/d/img\nRead Part Done: super+0x0, target: 0x80000000, read: 0x80000000\n" }),
            ("7-restore-write", running {
                $0.job = .restore(demoBackups[0], userdata: true, brom: false); $0.stage = "write"; $0.running = true
                $0.stageText = "逐个比对，不一样的写回"
                $0.progress = Progress(done: 0, total: 0, speed: 0, eta: nil, i: 41, n: 71, part: "boot_a", step: "write") }),
            ("8-identity", running {
                $0.job = .restore(demoBackups[0], userdata: true, brom: false); $0.stage = "identify"; $0.running = true
                $0.ask = Ask(id: "identity", msg: "", attempt: 1, detail: "", part: "prodnv") }),
            ("9-done", running { $0.job = backup; $0.stage = "hash"
                $0.outcome = Outcome(ok: true, msg: "备份完成：74 个分区，共 25.5 GiB，用时 33 分钟", summary: "",
                                     path: "/tmp", cancelled: false, code: 0) }),
            ("10-mismatch", running {
                $0.job = .restore(demoBackups[0], userdata: false, brom: false); $0.stage = "verify"
                $0.outcome = Outcome(ok: false, msg: "读回和备份不一致：boot_b vendor_boot_b\n都是 B 槽：这台机器的下载模式写一个槽会顺带改另一个槽，B 槽成了 A 槽的副本。平时从 A 槽启动，不受影响。",
                                     summary: "一样跳过 68 个，写入 3 个：boot_b boot_a vendor_boot_a", path: nil, cancelled: false, code: 2) }),
            ("11-restore-sheet", AnyView(RestoreSheet(backup: demoBackups[0], onCancel: {}, onStart: { _, _ in }))),
            ("12-home-multi", AnyView(ContentView(runner: Runner(), library: Library(demo: demoBackups), devices: [f50, other]))),
            ("13-home-locations", AnyView(ContentView(runner: Runner(), library: multiLocation, devices: [f50]))),
            ("14-older-system", running {
                $0.job = .restore(demoBackups[0], userdata: false, brom: false); $0.stage = "identify"; $0.running = true
                $0.ask = Ask(id: "older_system", msg: "备份的系统（安全补丁 2025-01）比 F50 现在的（2025-09）旧，而这次不还原 userdata。\n系统降级后，现在的数据很可能解不开，开机会提示清除数据。建议勾选“连 userdata 一起还原”，或者取消。\n确定继续请输入 继续：",
                             attempt: 1, detail: "", part: "") }),
            ("16-restore-sheet-zip", AnyView(RestoreSheet(backup: zipItem, onCancel: {}, onStart: { _, _ in }))),
            ("17-restore-sheet-folder", AnyView(RestoreSheet(backup: folderItem, onCancel: {}, onStart: { _, _ in }))),
            ("18-restore-sheet-packed", AnyView(RestoreSheet(backup: packedItem, onCancel: {}, onStart: { _, _ in }))),
            ("19-zero-parts", running {
                $0.job = .restore(folderItem, userdata: false, brom: false); $0.stage = "identify"; $0.running = true
                $0.ask = Ask(id: "zero_parts", msg: "备份里这些关键分区全是 0，而 F50 上现在不是：uboot_a。\n写进去等于把它们清空，多半是备份没做好，还原后可能开不了机，或者丢掉校准数据。\n确定继续请输入 继续：",
                             attempt: 1, detail: "", part: "") }),
            ("15-stopping", running {
                $0.job = .restore(demoBackups[0], userdata: true, brom: false); $0.stage = "write"; $0.running = true; $0.stopping = true
                $0.stageText = "逐个比对，不一样的写回"
                $0.progress = Progress(done: 0, total: 0, speed: 0, eta: nil, i: 41, n: 71, part: "boot_a", step: "write") }),
        ]
        for (name, view) in states {
            for dark in [false, true] {
                let size = name.contains("sheet") ? NSSize(width: 560, height: 420) : NSSize(width: 880, height: 640)
                let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
                    .background(Color(nsColor: .windowBackgroundColor)))
                host.frame = NSRect(origin: .zero, size: size)
                let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                w.contentView = host
                w.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let png = rep.representation(using: .png, properties: [:])
                    try? png?.write(to: dir.appendingPathComponent("\(name)\(dark ? "-dark" : "").png"))
                }
                w.orderOut(nil)
            }
        }
        exit(0)
    }
}
