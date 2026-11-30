# Dockyard

**Full-device backup and brick recovery for portable 5G hotspots on macOS — starting with the ZTE F50.**
**在 Mac 上给随身 WiFi / 5G 热点做整机备份、变砖后刷回。第一个支持的设备是中兴 F50。**

[English](#english) · [中文](#中文)

> [!WARNING]
> **Experimental.** Every test runs against a simulated device; Dockyard has **not yet completed a backup → restore
> cycle on real hardware**. Writing to flash memory can brick a device. Use at your own risk.
>
> **实验阶段。** 所有测试都是用模拟设备跑的，还**没有在真机上完整走过一次 备份 → 刷回**。往闪存里写东西有可能让设备变砖，风险自负。

---

## English

### What it does

- **Backup** — reads every partition over USB in Unisoc (Spreadtrum) download mode: first-stage bootloader, both A/B
  slots, modem, NV / IMEI / calibration, `super`, and optionally `userdata`. Every file gets a SHA-256; device-unique
  partitions (IMEI, calibration, boot chain) are read twice and compared.
- **Restore** — first checks the partition table and the partitions that identify *this* unit, then compares each
  partition with the backup, writes only the ones that differ, and reads everything back to verify.
- **Works on a dead device** — download mode lives below Android, so a unit that no longer boots can still be restored.
- **Mac app and command line** — a native SwiftUI app guides you through unplugging, reconnecting and retrying; the
  same engine (`dockyard.py`) runs from the terminal.

### Supported devices

| Device | SoC | Direct mode | BootROM mode | Status |
|---|---|---|---|---|
| ZTE F50 (MU300) | Unisoc UMS9620 (T760) | ✓ | ✓ | experimental |

Each device is one JSON file in [`devices/`](devices/README.md). Adding a device is mostly adding a profile —
then testing backup → check → restore on real hardware.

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
SHA-256. Neither is committed to this repository.

### Command line

```sh
zsh install.command                                   # build bin/spd_dump, download device files
python3 dockyard.py devices                           # list supported devices
python3 dockyard.py backup  [--device zte-f50] [--no-userdata] [--brom]
python3 dockyard.py check   ~/DockyardBackups/zte-f50/<time>
python3 dockyard.py restore [<backup dir>] [--no-userdata] [--brom] [--dry-run]
```

`backup.command` and `restore.command` are double-clickable wrappers that ask the same questions.

### Connecting

1. Quit WeChat for Mac — it probes newly attached USB devices and can grab the hotspot.
2. Unplug the device from its power source and wait 10 seconds.
3. Start the backup/restore, then plug the device straight into the Mac with a data cable (no hubs or docks).

**Direct mode** (default) needs no disassembly: `spd_dump` catches the device at power-on and switches it into
download mode using the bootloader on its own flash. It often takes a few tries.
**BootROM mode** (`--brom`) is for when the bootloader itself is broken: open the case, short the test point while
plugging in, and the chip's boot ROM loads the download-mode files from `vendor/<device>/`.
The F50's test point location is not reliably documented — don't guess.

### Backups

Stored in `~/DockyardBackups/<device>/<time>/`: `img/*.bin`, `partition.xml`, `SHA256SUMS`, `backup.json`, logs.
A backup only counts once `backup.json` exists; unfinished ones get `INCOMPLETE.txt` and cannot be restored.

**A backup contains the unit's IMEI and calibration data. Keep it private and never restore it onto another unit.**

Not covered: the eMMC `boot1` area, RPMB (not readable by design) and unpartitioned space.
On restore, `calinv` (calibration log) and the runtime NV partitions are not written — `spd_dump` skips or only erases
them, and the device rebuilds them at boot. Some F50 units are reported to mirror writes from slot A to slot B in
download mode, so restore writes B before A and verifies both; if only B differs afterwards, the result says so.

### Project layout

| Path | What |
|---|---|
| `dockyard.py` | Backup / restore / check engine (Python 3.9 stdlib only). `--gui` speaks JSON lines to the app |
| `devices/*.json` | One profile per device |
| `app/*.swift` | Mac app (SwiftUI) |
| `build-app.sh` | Builds `Dockyard.app` from source (`--test` runs the tests first) |
| `install.command`, `backup.command`, `restore.command` | Command-line setup and double-click wrappers |
| `tools/make_icon.swift` | Draws the app icon |
| `test/` | Fake `spd_dump`, fake device and three test suites (CLI, app protocol, Swift integration) |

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
- **刷回**：先核对分区表和用来认机器的分区，确认是同一台；再逐个和备份比对，只写不一样的，写完全部读回核对。
- **开不了机也能救**：下载模式在 Android 之下，系统坏了、开不了机也能刷回。
- **App 和命令行**：原生 SwiftUI 界面一步步提示拔电、插线、重试；同一套逻辑（`dockyard.py`）也能在终端里用。

### 支持的设备

| 设备 | 芯片 | 直连 | 短接（BootROM） | 状态 |
|---|---|---|---|---|
| 中兴 F50（MU300） | 紫光展锐 UMS9620（T760） | ✓ | ✓ | 实验阶段 |

每种设备是 [`devices/`](devices/README.md) 里的一个 JSON 文件。加新设备主要是加配置，再在真机上把 备份 → 校验 → 刷回 走一遍。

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

### 命令行

```sh
zsh install.command                                   # 编译 bin/spd_dump，下载设备文件
python3 dockyard.py devices                           # 列出支持的设备
python3 dockyard.py backup  [--device zte-f50] [--no-userdata] [--brom]
python3 dockyard.py check   ~/DockyardBackups/zte-f50/<时间>
python3 dockyard.py restore [备份目录] [--no-userdata] [--brom] [--dry-run]
```

`backup.command`、`restore.command` 可以双击运行，会问同样的问题。

### 连接

1. 退出 Mac 版微信：它会去探测新插上的 USB 设备，可能把热点抢走。
2. 把设备从电源上拔下来，等 10 秒。
3. 开始备份或刷回，再用能传数据的线把设备直接插到 Mac 上（不要经过扩展坞）。

**直连**（默认）：不拆机。`spd_dump` 在开机的一瞬间把设备切进下载模式，用的是它自己闪存里的引导程序。经常要试几次。
**短接**（`--brom`）：只有引导程序本身也坏了才用。拆机，一边短接测试点一边插线，芯片的 BootROM 会加载
`vendor/<设备>/` 里的下载模式文件。F50 的测试点在哪，网上说法不一，别凭猜测短接。

### 备份

存在 `~/DockyardBackups/<设备>/<时间>/`：`img/*.bin`、`partition.xml`、`SHA256SUMS`、`backup.json`、日志。
有 `backup.json` 才算完整备份；没做完的会有 `INCOMPLETE.txt`，不能拿来刷回。

**备份里有这台设备的 IMEI 和校准数据：只自己留着，不要发给别人，也不要刷到别的机器上。**

没有备份的：eMMC 的 `boot1` 区、RPMB（本来就读不出来）、分区之外的空闲区域。
刷回时不写 `calinv`（校准记录）和运行时 NV：`spd_dump` 对它们是跳过或擦除，开机会自己重建。
有人发现 F50 在下载模式下写 A 槽会把 B 槽一起改掉，所以刷回时先写 B 槽再写 A 槽，最后都读回核对；
如果只有 B 槽对不上，结果里会说明。

### 源码结构

| 路径 | 内容 |
|---|---|
| `dockyard.py` | 备份 / 刷回 / 校验逻辑（只用 Python 3.9 标准库）；`--gui` 时用一行行 JSON 和 App 通信 |
| `devices/*.json` | 每种设备一份配置 |
| `app/*.swift` | Mac App（SwiftUI） |
| `build-app.sh` | 从源码编译 `Dockyard.app`（`--test` 先跑测试） |
| `install.command`、`backup.command`、`restore.command` | 命令行安装和双击脚本 |
| `tools/make_icon.swift` | 画 App 图标 |
| `test/` | 假的 `spd_dump`、假设备和三套测试（命令行、App 通信协议、Swift 集成） |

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
