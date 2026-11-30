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

        print("3 刷回（boot_a 被改坏）")
        let f = dev + "/boot_a.img"
        var d = try! Data(contentsOf: URL(fileURLWithPath: f)); d[7] ^= 0xFF
        try! d.write(to: URL(fileURLWithPath: f))
        (o, stages, asks) = run(r, .restore(item, userdata: false, brom: false))
        ok(o?.ok == true && o?.summary.contains("boot_a") == true, "只写回 boot_a：\(o?.summary ?? "")")
        ok(!asks.contains("confirm_restore"), "确认框已输入过“刷回”，不再问")
        ok(stages.contains("identify") && stages.contains("write") && stages.contains("verify"), "刷回阶段：\(stages)")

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
        let all = BackupItem.loadAll()   // DOCKYARD_BACKUPS 指向测试目录
        ok(all.contains { $0.complete && $0.device == "zte-f50" && $0.stamp == item.stamp }, "找到这次的备份（共 \(all.count) 项）")
        ok(all.contains { !$0.complete }, "取消的那次标为不完整")
        ok(all.first?.deviceShort == "F50", "备份显示设备名")

        print("通过 \(passed) 个，失败 \(failed) 个")
        exit(failed == 0 ? 0 : 1)
    }
}
