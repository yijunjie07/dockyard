import Foundation
import AppKit

func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

/// 给人看的位置：个人文件夹里写成 ~/…；移动硬盘写成“盘名 › 文件夹”，盘名不会被省略掉
func prettyPath(_ path: String) -> String {
    let c = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
    if c.count > 2, c[1] == "Volumes" { return ([c[2]] + c.dropFirst(3)).joined(separator: " › ") }
    return tilde(path)
}

func isExternal(_ path: String) -> Bool { path.hasPrefix("/Volumes/") }

// App 和命令行共用的设置：~/Library/Application Support/Dockyard/config.json（App 写，dockyard.py 只读）
struct DockyardConfig: Codable, Equatable {
    var backupRoot: String?            // 当前备份位置；nil = 默认 ~/DockyardBackups
    var knownRoots: [String] = []      // 以前用过、打开过的备份位置：里面的备份继续显示
    var extraBackups: [String] = []    // 单独打开过的备份目录

    enum CodingKeys: String, CodingKey {
        case backupRoot = "backup_root", knownRoots = "known_roots", extraBackups = "extra_backups"
    }

    init() {}

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        backupRoot = try c.decodeIfPresent(String.self, forKey: .backupRoot)
        knownRoots = try c.decodeIfPresent([String].self, forKey: .knownRoots) ?? []
        extraBackups = try c.decodeIfPresent([String].self, forKey: .extraBackups) ?? []
    }
}

// 一个备份目录：<备份位置>/<设备ID>/<时间>/，或者单独打开的任意目录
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
    var extra = false       // 单独打开的（不在备份位置里），可以从列表里移除
    var missing = false     // 记得有这个备份，但它所在的磁盘没连接
    /// dockyard：自己的备份文件夹；zip：别的工具（比如 UFI-TOOLS）做的 zip；
    /// packed：压缩成 zip 的 Dockyard 备份；folder：别的工具的备份解压出来的文件夹（只有 分区名.bin，没有校验值）
    var kind = "dockyard"
    var userdataSkipped = false   // 备份里有 userdata，但这种格式不能还原它（zip 里的、别的工具的）

    var isZip: Bool { kind == "zip" || kind == "packed" }
    /// 不是 Dockyard 备份文件夹的：交给后台程序看过才知道是什么
    var inspected: Bool { kind != "dockyard" }

    var id: String { url.standardizedFileURL.path }
    var profile: DeviceProfile? { DeviceProfile.find(device) }
    var deviceName: String { profile?.name ?? device }
    var deviceShort: String { profile?.shortName ?? device }

    var title: String {
        // 20261130-055115 → 2026-11-30 05:51
        let s = Array(stamp)
        guard s.count >= 15 else { return stamp }
        return "\(String(s[0..<4]))-\(String(s[4..<6]))-\(String(s[6..<8])) \(String(s[9..<11])):\(String(s[11..<13]))"
    }

    private static var inspectCache: [String: (Date, BackupItem)] = [:]

    /// zip、别的工具的备份文件夹：交给后台程序认设备、数分区（按修改时间缓存）
    static func loadInspected(_ url: URL) -> BackupItem {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let c = inspectCache[url.path], c.0 == mtime { return c.1 }
        let isZip = url.pathExtension.lowercased() == "zip"
        let j = Engine.inspect(url.path)
        let problem = j == nil ? (isZip ? "读不出这个 zip" : "读不出这个文件夹") : j?["problem"] as? String
        let item = BackupItem(device: j?["device"] as? String ?? "unknown",
                              stamp: j?["created"] as? String ?? url.deletingPathExtension().lastPathComponent,
                              url: url, complete: problem == nil, problem: problem,
                              bytes: (j?["bytes"] as? NSNumber)?.int64Value ?? 0, partitions: j?["partitions"] as? Int ?? 0,
                              userdata: false, mode: j?["mode"] as? String ?? "direct", firmware: j?["firmware"] as? String,
                              seconds: j?["seconds"] as? Int ?? 0, kind: j?["kind"] as? String ?? (isZip ? "zip" : "folder"),
                              userdataSkipped: j?["has_userdata"] as? Bool ?? false)
        inspectCache[url.path] = (mtime, item)
        return item
    }

    /// 读一个备份目录；不像备份的目录返回 nil
    static func load(_ dir: URL, device: String? = nil) -> BackupItem? {
        let fm = FileManager.default
        let fallback = device ?? dir.deletingLastPathComponent().lastPathComponent
        if let data = try? Data(contentsOf: dir.appendingPathComponent("backup.json")),
           let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let props = j["props"] as? [String: Any] ?? [:]
            return BackupItem(device: j["device"] as? String ?? fallback, stamp: dir.lastPathComponent, url: dir,
                              complete: true, problem: nil,
                              bytes: (j["bytes"] as? NSNumber)?.int64Value ?? 0,
                              partitions: j["partitions"] as? Int ?? 0,
                              userdata: j["userdata"] as? Bool ?? false,
                              mode: j["mode"] as? String ?? "direct",
                              firmware: props["ro.build.display.id"] as? String,
                              seconds: j["seconds"] as? Int ?? 0)
        }
        let img = dir.appendingPathComponent("img"), why = dir.appendingPathComponent("INCOMPLETE.txt")
        guard fm.fileExists(atPath: img.path) || fm.fileExists(atPath: why.path) else { return nil }
        let first = (try? String(contentsOf: why, encoding: .utf8))?.split(separator: "\n").first.map(String.init)
        let size = (try? fm.contentsOfDirectory(at: img, includingPropertiesForKeys: [.fileSizeKey]))?
            .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } ?? 0
        return BackupItem(device: fallback, stamp: dir.lastPathComponent, url: dir, complete: false,
                          problem: first ?? "没有完成", bytes: size, partitions: 0, userdata: false, mode: "direct",
                          firmware: nil, seconds: 0)
    }
}

struct LocationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// 备份位置和备份列表
final class Library: ObservableObject {
    @Published private(set) var config = DockyardConfig()
    @Published private(set) var items: [BackupItem] = []
    @Published private(set) var offlineRoots: [URL] = []    // 记得的备份位置，但所在磁盘没连接

    static var configURL: URL {
        if let p = ProcessInfo.processInfo.environment["DOCKYARD_CONFIG"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Dockyard/config.json")
    }

    // 默认备份位置（测试时用环境变量 DOCKYARD_BACKUPS 换掉，和 dockyard.py 一样）
    static var defaultRoot: URL {
        if let p = ProcessInfo.processInfo.environment["DOCKYARD_BACKUPS"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("DockyardBackups")
    }

    var current: URL { config.backupRoot.map { URL(fileURLWithPath: $0) } ?? Library.defaultRoot }
    var currentOffline: Bool { Library.isOffline(current) }

    init() { reload() }

    // 截图用：直接给定内容，不读磁盘
    init(demo items: [BackupItem], offline: [URL] = [], current: String? = nil) {
        self.items = items
        offlineRoots = offline
        config.backupRoot = current
    }

    static func readConfig() -> DockyardConfig {
        guard let d = try? Data(contentsOf: configURL),
              let c = try? JSONDecoder().decode(DockyardConfig.self, from: d) else { return DockyardConfig() }
        return c
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? FileManager.default.createDirectory(at: Library.configURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let d = try? enc.encode(config) { try? d.write(to: Library.configURL, options: .atomic) }
    }

    /// /Volumes/<盘名>/… 而这块盘没挂载
    static func isOffline(_ url: URL) -> Bool {
        let c = url.standardizedFileURL.pathComponents      // ["/", "Volumes", "盘名", …]
        guard c.count > 2, c[1] == "Volumes" else { return false }
        let vol = URL(fileURLWithPath: "/Volumes").appendingPathComponent(c[2])
        return (try? vol.resourceValues(forKeys: [.isVolumeKey]))?.isVolume != true
    }

    /// 这个位置所在的磁盘能不能放备份；nil = 可以
    static func volumeProblem(_ url: URL) -> String? {
        let v = try? url.resourceValues(forKeys: [.volumeTypeNameKey, .volumeIsReadOnlyKey, .volumeLocalizedNameKey])
        let name = v?.volumeLocalizedName ?? "这块磁盘"
        if v?.volumeTypeName == "msdos" {
            return "“\(name)”是 FAT32 格式，单个文件不能超过 4 GB，放不下分区备份。换个位置，或者在“磁盘工具”里把它抹成 exFAT 或 APFS。"
        }
        if v?.volumeIsReadOnly == true {
            return "“\(name)”只能读、不能写\(v?.volumeTypeName == "ntfs" ? "（Mac 默认不能写 NTFS 格式的磁盘）" : "")。换个位置。"
        }
        return nil
    }

    static func subdirs(_ u: URL) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: u.path) else { return [] }
        return names.filter { n in
            var isDir: ObjCBool = false
            return !n.hasPrefix(".") && fm.fileExists(atPath: u.appendingPathComponent(n).path, isDirectory: &isDir)
                && isDir.boolValue
        }
    }

    static func containsBackups(_ url: URL, depth: Int) -> Bool {
        if depth == 0 { return FileManager.default.fileExists(atPath: url.appendingPathComponent("backup.json").path) }
        return subdirs(url).contains { containsBackups(url.appendingPathComponent($0), depth: depth - 1) }
    }

    private static func key(_ u: URL) -> String { u.resolvingSymlinksInPath().standardizedFileURL.path }

    /// 重新读设置、扫一遍所有备份位置
    func reload() {
        config = Library.readConfig()
        var seen = Set<String>(), seenRoots = Set<String>()
        var out: [BackupItem] = [], offline: [URL] = []
        let roots = ([current] + config.knownRoots.map { URL(fileURLWithPath: $0) } + [Library.defaultRoot])
            .filter { seenRoots.insert(Library.key($0)).inserted }
        for root in roots {
            if Library.isOffline(root) { offline.append(root); continue }
            for dev in Library.subdirs(root) {
                for name in Library.subdirs(root.appendingPathComponent(dev)) {
                    let dir = root.appendingPathComponent(dev).appendingPathComponent(name)
                    if let it = BackupItem.load(dir, device: dev), seen.insert(Library.key(dir)).inserted { out.append(it) }
                }
            }
        }
        for p in config.extraBackups {
            let dir = URL(fileURLWithPath: p)
            guard seen.insert(Library.key(dir)).inserted else { continue }
            let isZip = dir.pathExtension.lowercased() == "zip"
            if !FileManager.default.fileExists(atPath: p) {
                out.append(BackupItem(device: isZip ? "unknown" : dir.deletingLastPathComponent().lastPathComponent,
                                      stamp: isZip ? dir.lastPathComponent : dir.lastPathComponent,
                                      url: dir, complete: false, problem: "所在磁盘没有连接", bytes: 0, partitions: 0,
                                      userdata: false, mode: "direct", firmware: nil, seconds: 0, extra: true, missing: true,
                                      kind: isZip ? "zip" : "dockyard"))
            } else if var it = isZip ? BackupItem.loadInspected(dir)
                        : BackupItem.load(dir) ?? (Library.hasImages(dir) ? BackupItem.loadInspected(dir) : nil) {
                it.extra = true
                out.append(it)
            }
        }
        // 能用的在前、新的在前；磁盘没连接的放最后
        items = out.sorted { ($0.missing ? 1 : 0, $1.stamp) < ($1.missing ? 1 : 0, $0.stamp) }
        offlineRoots = offline
    }

    /// 换备份位置。选的是整块磁盘时在里面建 DockyardBackups。旧位置记下来，里面的备份继续显示
    @discardableResult
    func setCurrent(_ chosen: URL) throws -> URL {
        var url = chosen.standardizedFileURL
        if url.path != "/", (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true {
            url = url.appendingPathComponent("DockyardBackups")
        }
        if let p = Library.volumeProblem(chosen) { throw LocationError(message: p) }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw LocationError(message: "这里不能建文件夹：\(error.localizedDescription)")
        }
        guard FileManager.default.isWritableFile(atPath: url.path) else {
            throw LocationError(message: "这个位置不能写入，换个位置。")
        }
        let old = current.path, def = Library.defaultRoot.path
        config.backupRoot = url.path == def ? nil : url.path
        for p in [old, url.path] where p != def && !config.knownRoots.contains(p) { config.knownRoots.append(p) }
        save()
        reload()
        return url
    }

    /// 文件夹里直接放着 分区名.bin / .img（别的工具的备份解压出来的样子）
    static func hasImages(_ url: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return false }
        return names.contains { !$0.hasPrefix(".") && ["bin", "img"].contains(($0 as NSString).pathExtension.lowercased()) }
    }

    /// 打开别处的备份：一个备份目录、装着备份的文件夹（备份位置、设备文件夹）、zip，或者别的工具的备份解压出来的文件夹
    func open(_ urls: [URL]) -> (added: Int, problems: [String]) {
        var added = 0, problems: [String] = []
        let fm = FileManager.default
        func remember(root: String) {
            if !config.knownRoots.contains(root) { config.knownRoots.append(root) }
            added += 1
        }
        for u in urls {
            var url = u.standardizedFileURL
            // 选成了 Dockyard 备份里的 img 文件夹：换成备份本身，不然就丢了校验值和分区表
            if url.lastPathComponent == "img",
               fm.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("backup.json").path) {
                url = url.deletingLastPathComponent()
            }
            if url.pathExtension.lowercased() == "zip" || (!Library.containsBackups(url, depth: 0) && Library.hasImages(url)
                    && !fm.fileExists(atPath: url.appendingPathComponent("INCOMPLETE.txt").path)) {
                let it = BackupItem.loadInspected(url)
                if let p = it.problem {
                    problems.append("\(url.lastPathComponent)：\(p.hasSuffix("。") ? String(p.dropLast()) : p)。")
                } else {
                    if !config.extraBackups.contains(url.path) { config.extraBackups.append(url.path) }
                    added += 1
                }
            } else if fm.fileExists(atPath: url.appendingPathComponent("backup.json").path) {
                if !config.extraBackups.contains(url.path) { config.extraBackups.append(url.path) }
                added += 1
            } else if fm.fileExists(atPath: url.appendingPathComponent("INCOMPLETE.txt").path) {
                problems.append("\(url.lastPathComponent)：这个备份没做完，不能用来还原。")
            } else if Library.containsBackups(url, depth: 2) {          // <位置>/<设备>/<时间>
                remember(root: url.path)
            } else if Library.containsBackups(url, depth: 1) {          // <设备>/<时间>
                remember(root: url.deletingLastPathComponent().path)
            } else {
                problems.append("\(url.lastPathComponent)：这里没有找到 Dockyard 的备份。")
            }
        }
        save()
        reload()
        return (added, problems)
    }

    /// 从列表里移除单独打开的备份（不删除文件）
    func remove(_ item: BackupItem) {
        config.extraBackups.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.path == item.url.standardizedFileURL.path }
        save()
        reload()
    }

    /// 不再显示这个备份位置（不删除文件）
    func removeRoot(_ url: URL) {
        config.knownRoots.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.path == url.standardizedFileURL.path }
        save()
        reload()
    }
}
