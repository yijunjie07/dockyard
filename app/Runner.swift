import Foundation
import AppKit

// devices/<ID>.json 里界面要用的几项
struct DeviceProfile: Identifiable, Hashable {
    let id: String
    let name: String
    let shortName: String
    let userdataNote: String
    let modes: [String]          // 支持的连接方式：direct（直连）、brom（BootROM，短接）

    var supportsBrom: Bool { modes.contains("brom") }

    // App 里在 Resources/devices；测试时跟着 DOCKYARD_TOOL 指向的源码目录
    static var dir: URL {
        if let t = ProcessInfo.processInfo.environment["DOCKYARD_TOOL"] {
            return URL(fileURLWithPath: t).deletingLastPathComponent().appendingPathComponent("devices")
        }
        return Bundle.main.resourceURL!.appendingPathComponent("devices")
    }

    static func loadAll() -> [DeviceProfile] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.filter { $0.hasSuffix(".json") }.sorted().compactMap { n in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(n)),
                  let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let id = j["id"] as? String, let name = j["name"] as? String else { return nil }
            let modes = (j["connect"] as? [String: Any]).map { Array($0.keys).sorted() } ?? ["direct"]
            return DeviceProfile(id: id, name: name, shortName: j["short_name"] as? String ?? name,
                                 userdataNote: j["userdata_note"] as? String ?? "", modes: modes)
        }
    }

    static let all = loadAll()
    static func find(_ id: String) -> DeviceProfile? { all.first { $0.id == id } }
}

// 一个备份目录：~/DockyardBackups/<设备ID>/<时间>/
struct BackupItem: Identifiable, Hashable {
    let device: String      // 设备 ID，如 zte-f50
    let stamp: String       // 目录名，如 20261130-055115
    let url: URL
    let complete: Bool
    let problem: String?
    let bytes: Int64
    let partitions: Int
    let userdata: Bool
    let mode: String
    let firmware: String?
    let seconds: Int

    var id: String { device + "/" + stamp }
    var profile: DeviceProfile? { DeviceProfile.find(device) }
    var deviceName: String { profile?.name ?? device }
    var deviceShort: String { profile?.shortName ?? device }

    var title: String {
        // 20261130-055115 → 2026-11-30 05:51
        let s = Array(stamp)
        guard s.count >= 15 else { return stamp }
        return "\(String(s[0..<4]))-\(String(s[4..<6]))-\(String(s[6..<8])) \(String(s[9..<11])):\(String(s[11..<13]))"
    }

    static var root: URL {
        if let p = ProcessInfo.processInfo.environment["DOCKYARD_BACKUPS"] { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("DockyardBackups")
    }

    static func loadAll() -> [BackupItem] {
        var out: [BackupItem] = []
        for device in subdirs(root) {
            for name in subdirs(root.appendingPathComponent(device)) {
                let dir = root.appendingPathComponent(device).appendingPathComponent(name)
                if let data = try? Data(contentsOf: dir.appendingPathComponent("backup.json")),
                   let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    let props = j["props"] as? [String: Any] ?? [:]
                    out.append(BackupItem(device: device, stamp: name, url: dir, complete: true, problem: nil,
                                          bytes: (j["bytes"] as? NSNumber)?.int64Value ?? 0,
                                          partitions: j["partitions"] as? Int ?? 0,
                                          userdata: j["userdata"] as? Bool ?? false,
                                          mode: j["mode"] as? String ?? "direct",
                                          firmware: props["ro.build.display.id"] as? String,
                                          seconds: j["seconds"] as? Int ?? 0))
                } else {
                    let why = (try? String(contentsOf: dir.appendingPathComponent("INCOMPLETE.txt"), encoding: .utf8))?
                        .split(separator: "\n").first.map(String.init)
                    let size = (try? FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("img"),
                                                                             includingPropertiesForKeys: [.fileSizeKey]))?
                        .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } ?? 0
                    out.append(BackupItem(device: device, stamp: name, url: dir, complete: false, problem: why ?? "没有完成",
                                          bytes: size, partitions: 0, userdata: false, mode: "direct",
                                          firmware: nil, seconds: 0))
                }
            }
        }
        return out.sorted { $0.stamp > $1.stamp }
    }

    private static func subdirs(_ u: URL) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: u.path) else { return [] }
        return names.filter { n in
            var isDir: ObjCBool = false
            return !n.hasPrefix(".") && fm.fileExists(atPath: u.appendingPathComponent(n).path, isDirectory: &isDir)
                && isDir.boolValue
        }
    }
}

enum Job: Equatable {
    case backup(DeviceProfile, userdata: Bool, brom: Bool)
    case restore(BackupItem, userdata: Bool, brom: Bool)
    case check(BackupItem)

    var deviceShort: String {
        switch self {
        case .backup(let d, _, _): return d.shortName
        case .restore(let b, _, _), .check(let b): return b.deviceShort
        }
    }

    var brom: Bool {
        switch self {
        case .backup(_, _, let b), .restore(_, _, let b): return b
        case .check: return false
        }
    }

    var title: String {
        switch self {
        case .backup(let d, _, _): return "备份整台 \(d.shortName)"
        case .restore(let b, _, _): return "刷回 \(b.title) 的备份"
        case .check(let b): return "校验 \(b.title) 的备份"
        }
    }

    // 界面左边的步骤：(id, 名字)；工具发来的阶段 id 对到这里
    var steps: [(String, String)] {
        switch self {
        case .backup(_, let ud, _):
            var s = [("connect", "连接 \(deviceShort)"), ("read", "读取分区")]
            if ud { s.append(("userdata", "读取 userdata")) }
            s += [("recheck", "关键分区复核"), ("hash", "计算校验值")]
            return s
        case .restore:
            return [("check", "校验备份文件"), ("connect", "连接 \(deviceShort)"), ("identify", "确认是同一台"),
                    ("write", "比对并写回"), ("verify", "读回核对")]
        case .check:
            return [("check", "校验备份文件")]
        }
    }

    static func step(forStage id: String) -> String {
        switch id {
        case "plug", "wait": return "connect"
        case "verify2": return "verify"
        default: return id
        }
    }
}

struct Ask: Equatable {
    let id: String
    let msg: String
    let attempt: Int
    let detail: String
    let part: String
}

struct Outcome: Equatable {
    let ok: Bool
    let msg: String
    let summary: String
    let path: String?
    let cancelled: Bool
    let code: Int
}

struct Progress: Equatable {
    var done: Int64 = 0, total: Int64 = 0, speed: Int64 = 0
    var eta: Int? = nil
    var i = 0, n = 0
    var part = "", step = ""
    var fraction: Double? {
        if total > 0 { return min(1, Double(done) / Double(total)) }
        if n > 0 { return Double(i) / Double(n) }
        return nil
    }
}

// 跑 dockyard.py --gui，把它的 JSON 事件变成界面状态
final class Runner: ObservableObject {
    @Published var job: Job?
    @Published var stage = ""            // 当前步骤 id（Job.steps 里的）
    @Published var stageText = ""
    @Published var waiting = false       // 正在等设备插上
    @Published var ask: Ask?
    @Published var progress = Progress()
    @Published var messages: [String] = []
    @Published var log = ""
    @Published var outcome: Outcome?
    @Published var running = false

    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var autoConfirm = false

    static var resources: URL { Bundle.main.resourceURL! }
    static var spdDump: URL { Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("spd_dump") }
    static let python = "/usr/bin/python3"

    var canCancelSafely: Bool {
        if case .restore = job, stage == "write" || stage == "verify" { return false }
        return true
    }

    func start(_ job: Job) {
        guard !running else { return }
        // DOCKYARD_TOOL / DOCKYARD_SPD 环境变量只给测试用：指向源码里的 dockyard.py 和假的 spd_dump
        let env0 = ProcessInfo.processInfo.environment
        var args = [env0["DOCKYARD_TOOL"] ?? Runner.resources.appendingPathComponent("dockyard.py").path]
        switch job {
        case .backup(let d, let ud, let brom):
            args += ["backup", "--device", d.id]
            if !ud { args.append("--no-userdata") }
            if brom { args.append("--brom") }
        case .restore(let b, let ud, let brom):
            args += ["restore", b.url.path]
            if !ud { args.append("--no-userdata") }
            if brom { args.append("--brom") }
            autoConfirm = true      // 已经在确认框里输入过“刷回”
        case .check(let b):
            args += ["check", b.url.path]
        }
        args.append("--gui")

        self.job = job
        stage = job.steps.first?.0 ?? ""
        stageText = ""
        waiting = false
        ask = nil
        progress = Progress()
        messages = []
        log = ""
        outcome = nil
        buffer = Data()

        let p = Process()
        p.executableURL = URL(fileURLWithPath: Runner.python)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        if env["DOCKYARD_SPD"] == nil { env["DOCKYARD_SPD"] = Runner.spdDump.path }
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        p.environment = env
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = inp
        stdin = inp.fileHandleForWriting
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(d) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let s = String(decoding: d, as: UTF8.self)
            DispatchQueue.main.async { self?.appendLog(s) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.finished(code: Int(proc.terminationStatus)) }
        }
        do {
            try p.run()
            process = p
            running = true
        } catch {
            outcome = Outcome(ok: false, msg: "启动失败：\(error.localizedDescription)\n需要 \(Runner.python)（Xcode 命令行工具）。",
                              summary: "", path: nil, cancelled: false, code: -1)
        }
    }

    func answer(_ text: String) {
        ask = nil
        if let h = stdin, let d = (text + "\n").data(using: .utf8) {
            try? h.write(contentsOf: d)
        }
    }

    func cancel() {
        guard let p = process, p.isRunning else { return }
        ask = nil
        p.terminate()   // SIGTERM：dockyard.py 会先关掉 spd_dump 再退出
    }

    func dismiss() {
        guard !running else { return }
        job = nil
        outcome = nil
    }

    private func appendLog(_ s: String) {
        log += s
        if log.count > 400_000 { log = String(log.suffix(300_000)) }
    }

    private func consume(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let ev = obj["ev"] as? String else {
                appendLog(String(decoding: line, as: UTF8.self) + "\n")
                continue
            }
            handle(ev, obj)
        }
    }

    private func handle(_ ev: String, _ o: [String: Any]) {
        switch ev {
        case "log":
            appendLog(o["text"] as? String ?? "")
        case "say":
            if let m = o["msg"] as? String {
                messages.append(m)
                appendLog("» " + m + "\n")
            }
        case "stage":
            let id = o["id"] as? String ?? ""
            stage = Job.step(forStage: id)
            stageText = o["text"] as? String ?? ""
            waiting = (id == "wait")
            progress = Progress()
        case "progress":
            var p = Progress()
            p.done = (o["done"] as? NSNumber)?.int64Value ?? 0
            p.total = (o["total"] as? NSNumber)?.int64Value ?? 0
            p.speed = (o["speed"] as? NSNumber)?.int64Value ?? 0
            p.eta = o["eta"] as? Int
            p.i = o["i"] as? Int ?? 0
            p.n = o["n"] as? Int ?? 0
            p.part = o["part"] as? String ?? ""
            p.step = o["step"] as? String ?? ""
            progress = p
            if waiting { waiting = false }
        case "ask":
            let a = Ask(id: o["id"] as? String ?? "", msg: o["msg"] as? String ?? "",
                        attempt: o["attempt"] as? Int ?? 1, detail: o["detail"] as? String ?? "",
                        part: o["part"] as? String ?? "")
            if a.id == "confirm_restore" && autoConfirm {
                answer("刷回")
            } else {
                waiting = false
                ask = a
            }
        case "result":
            outcome = Outcome(ok: o["ok"] as? Bool ?? false, msg: o["msg"] as? String ?? "",
                              summary: o["summary"] as? String ?? "", path: o["path"] as? String,
                              cancelled: o["cancelled"] as? Bool ?? false, code: o["code"] as? Int ?? 0)
        default:
            break
        }
    }

    private func finished(code: Int) {
        running = false
        waiting = false
        ask = nil
        process = nil
        stdin = nil
        autoConfirm = false
        if outcome == nil {
            outcome = Outcome(ok: code == 0, msg: code == 0 ? "完成" : "程序异常退出（\(code)），详细见日志",
                              summary: "", path: nil, cancelled: false, code: code)
        }
    }
}
