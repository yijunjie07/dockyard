// 不开界面，直接驱动 App 里的 Runner（Swift）↔ dockyard.py --gui（Python）↔ 假 spd_dump，走一遍完整流程。
// 用法：zsh test/runner_test.sh
import Foundation
import Combine

@main
struct RunnerTest {
    static var passed = 0, failed = 0

    static func ok(_ c: Bool, _ name: String) {
        if c { passed += 1; print("  PASS", name) } else { failed += 1; print("  FAIL", name) }
    }

    // 跑到结束；遇到问题按 id 回答。返回结果和见过的阶段、问题
    static func run(_ r: Runner, _ job: Job, answers: [String: [String]] = [:],
                    onStage: ((String) -> Void)? = nil) -> (Outcome?, [String], [String]) {
        var q = answers
        var stages: [String] = [], asks: [String] = []
        // 订阅阶段变化：假设备很快，轮询会漏掉一闪而过的阶段
        let sub = r.$stage.dropFirst().removeDuplicates().sink { s in stages.append(s); onStage?(s) }
        defer { sub.cancel() }
        r.start(job)
        let end = Date().addingTimeInterval(180)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if let a = r.ask {
                asks.append(a.id)
                var ans = ""
                if var list = q[a.id], !list.isEmpty { ans = list.removeFirst(); q[a.id] = list }
                r.answer(ans)
            }
            if !r.running, let o = r.outcome { return (o, stages, asks) }
        }
        r.cancel()
        return (nil, stages, asks)
    }

    static func main() {
        let env = ProcessInfo.processInfo.environment
        let dev = env["FAKE_DEV"]!
        let r = Runner()
        guard let f50 = DeviceProfile.find("zte-f50") else { print("  FAIL 找不到 devices/zte-f50.json"); exit(1) }
        ok(f50.supportsBrom && f50.shortName == "F50", "读到设备配置：\(f50.name)")

        print("1 备份")
        var (o, stages, asks) = run(r, .backup(f50, userdata: true, brom: false))
        ok(o?.ok == true, "成功：\(o?.msg ?? "nil")")
        ok(asks == ["plug"], "只问了一次 plug")
        ok(stages.contains("connect") && stages.contains("userdata") && stages.contains("hash"), "阶段：\(stages)")
        ok(!r.log.isEmpty, "收到 spd_dump 日志")
        let path = o?.path ?? ""
        ok(FileManager.default.fileExists(atPath: path + "/backup.json"), "备份目录完整")
        r.dismiss()
        ok(r.job == nil, "dismiss 回到主页")

        let item = BackupItem(device: "zte-f50", stamp: (path as NSString).lastPathComponent, url: URL(fileURLWithPath: path),
                              complete: true, problem: nil, bytes: 0, partitions: 0, userdata: true,
                              mode: "direct", firmware: nil, seconds: 0)

        print("2 校验")
        (o, _, _) = run(r, .check(item))
        ok(o?.ok == true && o?.msg.contains("完好") == true, "校验通过")

        print("3 还原（boot_a 被改坏）")
        let f = dev + "/boot_a.img"
        var d = try! Data(contentsOf: URL(fileURLWithPath: f)); d[7] ^= 0xFF
        try! d.write(to: URL(fileURLWithPath: f))
        (o, stages, asks) = run(r, .restore(item, userdata: false, brom: false))
        ok(o?.ok == true && o?.summary.contains("boot_a") == true, "只写回 boot_a：\(o?.summary ?? "")")
        ok(!asks.contains("confirm_restore"), "确认框已输入过“还原”，不再问")
        ok(stages.contains("identify") && stages.contains("write") && stages.contains("verify"), "还原阶段：\(stages)")

        print("4 连不上一次后重试")
        setenv("FAKE_FAIL", "1", 1)
        (o, _, asks) = run(r, .backup(f50, userdata: false, brom: false))
        unsetenv("FAKE_FAIL"); try? FileManager.default.removeItem(atPath: dev + "/.fails")
        ok(o?.ok == true && asks == ["plug", "retry", "plug"], "plug→retry→plug：\(asks)")

        print("5 放弃")
        setenv("FAKE_FAIL", "9", 1)
        (o, _, _) = run(r, .backup(f50, userdata: false, brom: false), answers: ["retry": ["q"]])
        unsetenv("FAKE_FAIL"); try? FileManager.default.removeItem(atPath: dev + "/.fails")
        ok(o?.ok == false && o?.cancelled == false, "结果是没完成：\(o?.msg ?? "")")

        print("6 读取中取消")
        setenv("FAKE_SLOW", "0.2", 1)
        (o, _, _) = run(r, .backup(f50, userdata: false, brom: false), onStage: { s in
            if s == "read" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { r.cancel() } }
        })
        unsetenv("FAKE_SLOW")
        Thread.sleep(forTimeInterval: 0.5)
        let ps = Process(); ps.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        ps.arguments = ["-f", "fake_spd_dump"]; let pipe = Pipe(); ps.standardOutput = pipe
        try! ps.run(); ps.waitUntilExit()
        let left = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ok(o?.cancelled == true, "结果是已取消")
        ok(left.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "没有残留 spd_dump 进程")

        print("7 备份列表")
        let all = Library().items   // DOCKYARD_BACKUPS、DOCKYARD_CONFIG 都指向测试目录
        ok(all.contains { $0.complete && $0.device == "zte-f50" && $0.stamp == item.stamp }, "找到这次的备份（共 \(all.count) 项）")
        ok(all.contains { !$0.complete }, "取消的那次标为不完整")
        ok(all.first?.deviceShort == "F50", "备份显示设备名")

        print("8 换备份位置、打开别处的备份")
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: env["DOCKYARD_CONFIG"]!).deletingLastPathComponent().standardizedFileURL   // 去掉 TMPDIR 带来的 //
        let lib = Library()
        let spaced = tmp.appendingPathComponent("新 位置")
        try? fm.createDirectory(at: spaced, withIntermediateDirectories: true)
        let got = try? lib.setCurrent(spaced)
        ok(got?.path == spaced.path && lib.current.path == spaced.path, "换到带空格的位置")
        ok(fm.fileExists(atPath: env["DOCKYARD_CONFIG"]!), "写进了和命令行共用的设置文件")
        (o, _, _) = run(r, .backup(f50, userdata: false, brom: false))
        ok(o?.ok == true && (o?.path ?? "").hasPrefix(spaced.path + "/zte-f50/"), "dockyard.py 按设置备份到新位置")
        lib.reload()
        ok(lib.items.contains { $0.url.path.hasPrefix(spaced.path) } && lib.items.contains { $0.stamp == item.stamp },
           "新旧两个位置的备份都在列表里")
        let elsewhere = tmp.appendingPathComponent("别处 的备份")
        let copy = elsewhere.appendingPathComponent("20990101-000000")
        try? fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try? fm.copyItem(at: URL(fileURLWithPath: o?.path ?? ""), to: copy)
        var res = lib.open([copy])
        ok(res.added == 1 && lib.items.first?.stamp == "20990101-000000" && lib.items.first?.extra == true,
           "打开别处的单个备份，排在最前")
        let empty = tmp.appendingPathComponent("空文件夹")
        try? fm.createDirectory(at: empty, withIntermediateDirectories: true)
        res = lib.open([empty])
        ok(res.added == 0 && res.problems.count == 1, "不是备份的文件夹会提示：\(res.problems.first ?? "")")
        print("9 还原别处的备份（路径带空格）")
        let boot = URL(fileURLWithPath: dev + "/boot_a.img")
        var bd = try! Data(contentsOf: boot); bd[9] ^= 0xFF; try! bd.write(to: boot)
        let target = lib.items.first!
        (o, _, _) = run(r, .restore(target, userdata: false, brom: false))
        ok(o?.ok == true && o?.summary.contains("boot_a") == true, "还原成功，写回 boot_a：\(o?.summary ?? "")")
        print("10 磁盘没连接、从列表中移除")
        try? fm.removeItem(at: copy)
        lib.reload()
        ok(lib.items.last?.missing == true && lib.items.last?.stamp == "20990101-000000", "不见了的备份标成磁盘没连接，排在最后")
        lib.remove(lib.items.last!)
        ok(!lib.items.contains { $0.missing } && !Library.readConfig().extraBackups.contains(copy.path), "从列表中移除")
        ok(Library.isOffline(URL(fileURLWithPath: "/Volumes/DockyardNoSuchDisk/x")) && !Library.isOffline(spaced),
           "认出没连接的磁盘")
        print("11 还原时取消：写完当前分区再停")
        func flip(_ n: String) {
            let u = URL(fileURLWithPath: dev + "/" + n + ".img")
            var d = try! Data(contentsOf: u); d[4096] ^= 0xFF; try! d.write(to: u)
        }
        (o, _, _) = run(r, .restore(item, userdata: false, brom: false))      // 先和备份一致
        flip("uboot_log"); flip("fbootlogo")
        setenv("FAKE_SLOW", "0.3", 1)
        var sawStopping = false, finishedCalled = false
        r.onFinished = { finishedCalled = true }
        (o, _, _) = run(r, .restore(item, userdata: false, brom: false), onStage: { s in
            if s == "write" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { r.cancel(); sawStopping = r.stopping }
            }
        })
        unsetenv("FAKE_SLOW")
        ok(sawStopping, "写入阶段点取消：界面显示“正在停止”")
        ok(o?.cancelled == true && (o?.msg.contains("分区之间") ?? false), "停在分区之间：\(o?.msg ?? "")")
        ok(!r.stopping && !r.running && finishedCalled, "结束后清掉停止状态，退出用的回调被调用")
        Thread.sleep(forTimeInterval: 0.5)
        let ps2 = Process(); ps2.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        ps2.arguments = ["-f", "fake_spd_dump"]; let pipe2 = Pipe(); ps2.standardOutput = pipe2
        try! ps2.run(); ps2.waitUntilExit()
        ok(String(decoding: pipe2.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "没有残留 spd_dump 进程")

        print("12 写前检查：备份比设备现在的旧要确认")
        let bootURL = URL(fileURLWithPath: dev + "/boot_a.img")
        var bb = try! Data(contentsOf: bootURL)
        let v = UInt32((13 << 25) | (25 << 4) | 6)          // 13.0.0，补丁 2025-06（备份里是 2025-01）
        bb.replaceSubrange(16..<20, with: withUnsafeBytes(of: v.littleEndian) { Data($0) })
        try! bb.write(to: bootURL)
        (o, _, asks) = run(r, .restore(item, userdata: false, brom: false), answers: ["older_system": ["no"]])
        ok(asks.contains("older_system") && o?.ok == false, "问了“备份比现在旧”，不输入“继续”就停")
        (o, _, asks) = run(r, .restore(item, userdata: false, brom: false), answers: ["older_system": ["继续"]])
        ok(o?.ok == true, "输入“继续”后还原成功：\(o?.msg ?? "")")

        print("13 打开别的工具做的 zip 备份")
        let zipURL = URL(fileURLWithPath: env["FAKE_ZIP"]!)
        res = lib.open([zipURL])
        let z = lib.items.first { $0.kind == "zip" }
        ok(res.added == 1 && z?.complete == true && z?.device == "zte-f50" && z?.partitions == 73,
           "认出是 F50 的 zip 备份，73 个分区：\(z?.problem ?? "")")
        (o, _, _) = run(r, .check(z!))
        ok(o?.ok == true, "校验 zip：\(o?.msg ?? "")")
        flip("boot_a")
        (o, _, _) = run(r, .restore(z!, userdata: false, brom: false))
        ok(o?.ok == true && o?.summary.contains("boot_a") == true, "从 zip 还原：\(o?.summary ?? "")")
        let junkZip = tmp.appendingPathComponent("不是备份.zip")
        try? Data("not a zip".utf8).write(to: junkZip)
        res = lib.open([junkZip])
        ok(res.added == 0 && res.problems.count == 1, "不是备份的 zip 会提示：\(res.problems.first ?? "")")

        print("14 别的工具的备份解压出来的文件夹")
        let folderURL = URL(fileURLWithPath: env["FAKE_FOLDER"]!)
        res = lib.open([folderURL])
        let fd = lib.items.first { $0.kind == "folder" }
        ok(res.added == 1 && fd?.complete == true && fd?.device == "zte-f50" && fd?.partitions == 73,
           "认出是 F50 的备份文件夹，73 个分区：\(fd?.problem ?? "")")
        (o, _, _) = run(r, .check(fd!))
        ok(o?.ok == true && o?.msg.contains("没有校验值") == true, "检查文件夹：\(o?.msg ?? "")")
        flip("boot_a")
        (o, _, _) = run(r, .restore(fd!, userdata: false, brom: false))
        ok(o?.ok == true && o?.summary.contains("boot_a") == true, "从文件夹还原：\(o?.summary ?? "")")
        lib.reload()
        ok(lib.items.contains { $0.kind == "folder" }, "重新扫描后文件夹备份还在列表里")

        print("15 选成了 Dockyard 备份里的 img 文件夹")
        let before = lib.items.count
        res = lib.open([item.url.appendingPathComponent("img")])
        ok(res.added == 1 && lib.items.count == before && !lib.items.contains { $0.url.lastPathComponent == "img" },
           "当成备份本身打开，不会多出一个没校验值的“文件夹备份”")

        print("16 压缩成 zip 的 Dockyard 备份（用访达“压缩”同样的 ditto 命令）")
        let packed = tmp.appendingPathComponent("压缩的备份.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", item.url.path, packed.path]
        try? ditto.run()
        ditto.waitUntilExit()
        res = lib.open([packed])
        let pk = lib.items.first { $0.kind == "packed" }
        ok(res.added == 1 && pk?.complete == true && pk?.device == "zte-f50" && pk?.stamp == item.stamp
           && pk?.userdataSkipped == true && pk?.isZip == true,
           "认出是压缩的 Dockyard 备份：\(pk?.problem ?? "")")
        flip("boot_a")
        (o, _, _) = run(r, .restore(pk!, userdata: false, brom: false))
        ok(o?.ok == true && o?.summary.contains("boot_a") == true, "从压缩的备份还原：\(o?.summary ?? "")")

        print("通过 \(passed) 个，失败 \(failed) 个")
        exit(failed == 0 ? 0 : 1)
    }
}
