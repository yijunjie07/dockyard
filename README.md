# Dockyard

**Full-device backup and brick recovery for portable 5G hotspots on macOS — starting with the ZTE F50.**
**在 Mac 上给随身 WiFi / 5G 热点做整机备份、变砖后还原。第一个支持的设备是中兴 F50。**

[English](#english) · [中文](#中文)

> [!WARNING]
> **Experimental.** Every test runs against a simulated device; Dockyard has **not yet completed a backup → restore
> cycle on real hardware**. Writing to flash memory can brick a device. Use at your own risk.
>
> **实验阶段。** 所有测试都是用模拟设备跑的，还**没有在真机上完整走过一次 备份 → 还原**。往闪存里写东西有可能让设备变砖，风险自负。

---

## English

### What it does

- **Backup** — reads every partition over USB in Unisoc (Spreadtrum) download mode: first-stage bootloader, both A/B
  slots, modem, NV / IMEI / calibration, `super`, and optionally `userdata`. Every file gets a SHA-256; device-unique
  partitions (IMEI, calibration, boot chain) are read twice and compared.
- **Restore** — first checks the partition table and the partitions that identify *this* unit, then compares each
  partition with the backup, writes only the ones that differ, and reads everything back to verify.
- **Works on a dead device** — download mode lives below Android, so a unit that no longer boots can still be restored.
- **A native Mac app** — it guides you step by step through unplugging, reconnecting and retrying.

### Supported devices

| Device | SoC | Direct mode | BootROM mode | Status |
|---|---|---|---|---|
| ZTE F50 (MU300) | Unisoc UMS9620 (T760) | ✓ | ✓ | experimental |

Each device is one JSON file in [`devices/`](devices/README.md). Adding a device is mostly adding a profile —
then testing backup → check → restore on real hardware. See **[Adding a device](docs/adding-a-device.md)**; the app
shows a device's status (experimental / backup verified / verified).

### Requirements

- A Mac with Apple silicon
- Xcode Command Line Tools (`xcode-select --install`) — provides `/usr/bin/python3` and `swiftc`
- [Homebrew](https://brew.sh) `libusb` — needed to build only; the app links it statically

### Build the app

```sh
git clone <this repo> dockyard && cd dockyard
brew install libusb
zsh build-app.sh --test      # run all tests, then build Dockyard.app
open Dockyard.app
```

The build clones `spd_dump` at a pinned commit and downloads the device files listed in `devices/*.json`, checking each
SHA-256. Neither is committed to this repository. `DOCKYARD_SPD_COMMIT=<commit> zsh build-app.sh` builds with another
`spd_dump` version; Dockyard handles both the pinned one and the 2026 releases.

### Connecting

1. Quit WeChat for Mac — it probes newly attached USB devices and can grab the hotspot.
2. Unplug the device from its power source and wait 10 seconds.
3. Start the backup/restore, then plug the device straight into the Mac with a data cable (no hubs or docks).

**Direct mode** (default) needs no disassembly: `spd_dump` catches the device at power-on and switches it into
download mode using the bootloader on its own flash. It often takes a few tries.
**BootROM mode** (*短接* in the app) is for when the bootloader itself is broken: open the case, short the test point while
plugging in, and the chip's boot ROM loads the download-mode files from `vendor/<device>/`.
The F50's test point location is not reliably documented — don't guess.

### Backups

Stored in `<location>/<device>/<time>/`: `img/*.bin`, `partition.xml`, `SHA256SUMS`, `backup.json`, logs.
A backup only counts once `backup.json` exists; unfinished ones get `INCOMPLETE.txt` and cannot be restored.

- **Location** — `~/DockyardBackups` by default. Pick another folder or an external drive under *保存到 → 更改…*
  (remembered in `~/Library/Application Support/Dockyard/config.json`). Picking a whole
  drive puts backups in its `DockyardBackups` folder. Spaces and non-ASCII names are fine. FAT32 drives are refused
  (4 GB file limit); macOS can't write NTFS drives. Old locations stay in the list after you switch.
- **Restoring from anywhere** — *打开其他位置的备份…* (or drag a folder into the window) adds a single backup or a
  folder of backups. Backups on a drive that isn't plugged in are shown greyed out. A backup on a read-only drive can
  still be restored; its logs then go to `~/Library/Logs/Dockyard`.
- **Zip backups from other tools** — a zip with one `<partition>.bin` per partition (for example from UFI-TOOLS) can be
  opened the same way. Dockyard recognises the device from the partitions inside, checks the zip's own CRCs, and
  restores partition by partition — comparing while it reads the zip and unpacking only what has to be written. These
  zips have no userdata, so `metadata` is left alone too.
- **Unzipped folders from other tools** — the folder you get by double-clicking such a zip works too. It has no
  checksums, so Dockyard can only refuse empty files and all-zero IMEI partitions, and asks before writing an all-zero
  critical partition over a non-empty one. If you still have the zip, open the zip instead.
- **Compressed Dockyard backups** — a Dockyard backup folder compressed into a zip (Finder → Compress) is checked just
  like the folder: `backup.json`, the exact partition table and `SHA256SUMS`. Only userdata needs unzipping first.
- **Logs** — while a backup runs, the connection log is kept in `~/Library/Logs/Dockyard`; it moves into the backup
  folder when the backup succeeds, and stays there (with its path in the message) when it doesn't.

**A backup contains the unit's IMEI and calibration data. Keep it private and never restore it onto another unit.**

Not covered: the eMMC `boot1` area, RPMB (not readable by design) and unpartitioned space.
On restore, `calinv` (calibration log) and the runtime NV partitions are not written — `spd_dump` skips or only erases
them, and the device rebuilds them at boot. Some F50 units are reported to mirror writes from slot A to slot B in
download mode, so restore writes B before A and verifies both; if only B differs afterwards, the result says so.

### Restore safety

- **Checks before the first write**: same partition table, same unit (identity partitions), no unfinished system
  update on the device (virtual A/B merge state in `misc`), and whether the backup's system is older than the device's
  (boot patch level — the device's encryption keys are bound to it). Anything doubtful stops the restore unless you
  type 继续 ("continue"); nothing has been written at that point.
- **userdata and metadata go together**: the key that decrypts userdata lives in `metadata`, so restoring without
  userdata leaves `metadata` untouched too.
- **Cancelling** during the write phase stops between two partitions — nothing is left half-written. Cancelling again
  forces an immediate stop; the report names the partition that may be half-written, and restoring again rewrites it.
- **What can't be restored**: state kept inside the chip (TEE keys, rollback counters). If the device shows "Cannot load
  Android system" after a restore, choosing to wipe data is the safe way out; the system itself is fine.

### Permissions

- **USB** — no admin password and no driver: `spd_dump` talks to the device through libusb as a normal user.
- **Files** — the default location in your home folder needs no permission. For a location on an external drive (or in
  Desktop / Documents / Downloads) macOS may ask once whether Dockyard may access it; click *Allow*. You can change
  this later in *System Settings → Privacy & Security → Files and Folders*. The app is only ad-hoc signed, so after a
  rebuild macOS may ask again.
- **Local network** — optional. During a backup Dockyard asks the device over adb for its model and firmware version;
  macOS asks before allowing that. Denying it only leaves those details out of the backup.
- **Sleep** — no permission needed. While a backup or restore runs, the Mac is kept from idle sleep (which would cut
  the USB connection). The display may still turn off — that's fine. Closing a MacBook's lid still puts it to sleep.

### Project layout

| Path | What |
|---|---|
| `dockyard.py` | Engine the app runs in the background: backup / restore / check (Python 3.9 stdlib only; JSON lines to the app) |
| `spd_backend.py` | The only code that talks to `spd_dump`; another chip family would get another backend |
| `devices/*.json` | One profile per device |
| `app/*.swift` | Mac app (SwiftUI) |
| `build-app.sh` | Builds `Dockyard.app` from source (`--test` runs the tests first) |
| `tools/make_icon.swift` | Draws the app icon |
| `test/` | Fake `spd_dump`, fake device and three test suites (engine, app protocol, Swift integration) |

### Roadmap

- More devices
- Flashing firmware images (stock firmware, custom boot / kernel images) — only after a verified full backup exists

### Credits and licenses

- Dockyard is released under the [MIT License](LICENSE).
- [`spd_dump`](https://github.com/TomKing062/spreadtrum_flash) by TomKing062, based on
  [ilyakurdyukov/spreadtrum_flash](https://github.com/ilyakurdyukov/spreadtrum_flash) (Unlicense). Cloned at build
  time at a pinned commit.
- F50 BootROM-mode files come from [dikeckaan/zte-f50-toolkit](https://github.com/dikeckaan/zte-f50-toolkit) (pinned
  commit). That repository has no license, so the files are **not** included here; the build downloads them and checks
  their SHA-256. A built `Dockyard.app` does contain them — keep that in mind before redistributing it.

Dockyard is not affiliated with ZTE or Unisoc.

---

## 中文

### 能做什么

- **备份**：用数据线在展锐下载模式下读出全部分区，包括第一级引导、A/B 两个槽、基带、NV / IMEI / 校准数据、`super`，
  `userdata` 可选。每个文件记 SHA-256；IMEI、校准、引导链这些设备专属分区读两遍比对。
- **还原**：先核对分区表和用来认机器的分区，确认是同一台；再逐个和备份比对，只写不一样的，写完全部读回核对。
- **开不了机也能救**：下载模式在 Android 之下，系统坏了、开不了机也能还原。
- **原生 Mac App**：一步步提示拔电、插线、重试。

### 支持的设备

| 设备 | 芯片 | 直连 | 短接（BootROM） | 状态 |
|---|---|---|---|---|
| 中兴 F50（MU300） | 紫光展锐 UMS9620（T760） | ✓ | ✓ | 实验阶段 |

每种设备是 [`devices/`](devices/README.md) 里的一个 JSON 文件。加新设备主要是加配置，再在真机上把 备份 → 校验 → 还原 走一遍。
见 **[适配新设备](docs/adding-a-device.md)**；App 里会显示设备的验证程度（实验性 / 只验证过备份 / 已验证）。

### 需要

- Apple 芯片的 Mac
- Xcode 命令行工具（`xcode-select --install`），提供 `/usr/bin/python3` 和 `swiftc`
- [Homebrew](https://brew.sh) 的 `libusb`：只有编译时要，App 里是静态链接的

### 编译 App

```sh
git clone <本仓库> dockyard && cd dockyard
brew install libusb
zsh build-app.sh --test      # 先跑全部测试，再编译 Dockyard.app
open Dockyard.app
```

编译时会按固定版本下载 `spd_dump` 源码，并按 `devices/*.json` 下载设备要用的文件、核对 SHA-256。这两样都不放进仓库。
`DOCKYARD_SPD_COMMIT=<提交> zsh build-app.sh` 可以用别的 `spd_dump` 版本编译；Dockyard 同时兼容固定的旧版和 2026 年的新版。

### 连接

1. 退出 Mac 版微信：它会去探测新插上的 USB 设备，可能把热点抢走。
2. 把设备从电源上拔下来，等 10 秒。
3. 开始备份或还原，再用能传数据的线把设备直接插到 Mac 上（不要经过扩展坞）。

**直连**（默认）：不拆机。`spd_dump` 在开机的一瞬间把设备切进下载模式，用的是它自己闪存里的引导程序。经常要试几次。
**短接**：只有引导程序本身也坏了才用。拆机，一边短接测试点一边插线，芯片的 BootROM 会加载
`vendor/<设备>/` 里的下载模式文件。F50 的测试点在哪，网上说法不一，别凭猜测短接。

### 备份

存在 `<备份位置>/<设备>/<时间>/`：`img/*.bin`、`partition.xml`、`SHA256SUMS`、`backup.json`、日志。
有 `backup.json` 才算完整备份；没做完的会有 `INCOMPLETE.txt`，不能拿来还原。

- **备份位置**：默认 `~/DockyardBackups`。在“保存到 → 更改…”里可以换成别的文件夹或者移动硬盘（设置保存在
  `~/Library/Application Support/Dockyard/config.json`）。选整块磁盘的话，备份放在它的
  `DockyardBackups` 文件夹里。路径带空格、中文都可以。FAT32 格式的盘会被拒绝（单个文件不能超过 4 GB）；
  Mac 默认不能写 NTFS 格式的盘。换位置以后，旧位置里的备份照样显示。
- **还原别处的备份**：点“打开其他位置的备份…”（或者把文件夹拖进窗口），可以加一个备份，也可以加一整个装着备份的文件夹。
  所在磁盘没插上的备份会显示成灰色。备份在只读的盘上也能还原，这时日志放在 `~/Library/Logs/Dockyard`。
- **别的工具做的 zip 备份**：里面是一个个 `分区名.bin` 的 zip（比如 UFI-TOOLS 做的）也能这样打开。按里面的分区认设备，用 zip
  自带的校验值检查；还原时一边读 zip 一边比对，只解压要写的分区。这种备份没有 userdata，所以 `metadata` 也不动。
- **别的工具的 zip 解压出来的文件夹**：在访达里双击 zip 得到的文件夹也能打开。它没有校验值，只能拒绝空文件和全是 0 的
  IMEI 分区；关键分区全是 0、而设备上的不是时，写之前会问你。原来的 zip 还在的话，打开 zip 更可靠。
- **压缩成 zip 的 Dockyard 备份**：把备份文件夹“压缩”成 zip（比如存网盘）后也能直接打开，照样核对 `backup.json`、分区表和
  `SHA256SUMS`。只有 userdata 要先解压才能还原。
- **日志**：备份进行中，连接日志放在 `~/Library/Logs/Dockyard`；备份成功后搬进备份文件夹，失败时留在原处，提示里会写明位置。

**备份里有这台设备的 IMEI 和校准数据：只自己留着，不要发给别人，也不要刷到别的机器上。**

没有备份的：eMMC 的 `boot1` 区、RPMB（本来就读不出来）、分区之外的空闲区域。
还原时不写 `calinv`（校准记录）和运行时 NV：`spd_dump` 对它们是跳过或擦除，开机会自己重建。
有人发现 F50 在下载模式下写 A 槽会把 B 槽一起改掉，所以还原时先写 B 槽再写 A 槽，最后都读回核对；
如果只有 B 槽对不上，结果里会说明。

### 还原时的保护

- **写入前的检查**：分区表一致；是同一台机器（比对 IMEI 所在分区）；设备上没有没完成的系统更新（读 `misc` 里虚拟 A/B 的合并状态）；
  备份的系统不比设备现在的旧（比 boot 的安全补丁级别，设备的加密钥匙就绑定在它上面）。有疑问时必须输入“继续”才往下走，
  否则直接停止——这时还什么都没写。
- **userdata 和 metadata 一起还原**：解开 userdata 的钥匙在 `metadata` 里，所以不还原 userdata 时，`metadata` 也不动。
- **取消**：写入阶段点取消，会等当前分区写完、停在两个分区之间，不会留下写了一半的分区。再点一次是强制停止，报告里会写明
  哪个分区可能只写了一半，重新还原会重写它。
- **还原不了的东西**：芯片里保存的状态（TEE 里的钥匙、回滚计数）。还原后如果提示“无法加载 Android 系统”，选择清除数据是
  安全的出口，系统本身是好的。

### 权限

- **USB**：不用输管理员密码，也不用装驱动。`spd_dump` 用 libusb 以普通用户身份和设备通信。
- **文件**：默认位置在你的个人文件夹里，不需要权限。备份位置放在移动硬盘上（或者“桌面”“文稿”“下载”里）时，
  macOS 可能会弹一次框问是否允许 Dockyard 访问，点“允许”就行。以后可以在“系统设置 → 隐私与安全性 → 文件与文件夹”里改。
  App 只是本机自签名，重新编译后 macOS 可能会再问一次。
- **本地网络**：可选。备份时 Dockyard 会通过 adb 向设备要型号和固件版本，macOS 会先问你允不允许。不允许的话，
  备份里只是少记这几项信息。
- **睡眠**：不需要权限。备份、还原期间 Mac 不会自动睡眠（睡眠会断开 USB）。屏幕照常会变暗、关掉，不影响。
  合上 MacBook 的盖子还是会睡眠，备份期间别合盖。

### 源码结构

| 路径 | 内容 |
|---|---|
| `dockyard.py` | App 在后台运行的备份 / 还原 / 校验程序（只用 Python 3.9 标准库，用一行行 JSON 和 App 通信） |
| `spd_backend.py` | 唯一和 `spd_dump` 打交道的代码；以后别的芯片再加别的后端 |
| `devices/*.json` | 每种设备一份配置 |
| `app/*.swift` | Mac App（SwiftUI） |
| `build-app.sh` | 从源码编译 `Dockyard.app`（`--test` 先跑测试） |
| `tools/make_icon.swift` | 画 App 图标 |
| `test/` | 假的 `spd_dump`、假设备和三套测试（后台程序、App 通信协议、Swift 集成） |

### 计划

- 支持更多设备
- 刷写固件（官方固件、自定义 boot / 内核镜像）：前提是已经有一份校验过的完整备份

### 致谢与许可证

- Dockyard 使用 [MIT 许可证](LICENSE)。
- [`spd_dump`](https://github.com/TomKing062/spreadtrum_flash)：TomKing062 的版本，基于
  [ilyakurdyukov/spreadtrum_flash](https://github.com/ilyakurdyukov/spreadtrum_flash)（Unlicense）。编译时按固定提交下载。
- F50 短接模式用的文件来自 [dikeckaan/zte-f50-toolkit](https://github.com/dikeckaan/zte-f50-toolkit)（固定提交）。
  那个仓库没有写许可证，所以这些文件**不放进本仓库**，编译时下载并核对 SHA-256。编译好的 `Dockyard.app` 里包含它们，
  要转发 App 时请注意这一点。

Dockyard 与中兴、紫光展锐没有关系。
