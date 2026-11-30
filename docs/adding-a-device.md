# Adding a device · 适配新设备

[English](#english) · [中文](#中文)

---

## English

Dockyard talks to devices through `spd_dump`, so a new device must use a **Unisoc (Spreadtrum)** chip — for example
portable 5G hotspots on T760/T770 (UMS9620) or 5G CPEs on the V510 platform. Other chips (Qualcomm, MediaTek, …) need
a different backend; see `spd_backend.py` for the interface one would implement.

### 1. Collect information (read-only, while the device runs normally)
```sh
adb shell getprop ro.product.model ; adb shell getprop ro.board.platform ; adb shell getprop ro.soc.model
adb shell getprop ro.boot.slot_suffix ; adb shell getprop ro.crypto.type
adb shell ls /dev/block/by-name                                # partition names
adb shell 'grep -h keydirectory /vendor/etc/fstab.*'           # metadata encryption in use?
```
Never post serial numbers or IMEIs.

### 2. Write `devices/<id>.json`
Copy `devices/zte-f50.json`; the fields are explained in [devices/README.md](../devices/README.md). Set
`"status": "experimental"`. The parts that matter most:
- `connect.direct.args` — `--wait 300 --kickto 2 exec` works on many Unisoc devices, but not all.
- `connect.brom` — only if this chip's FDL files and exec address exist (see the `soc` folder of
  TomKing062/CVE-2022-38694_unlock_bootloader). Leave it out otherwise.
- `partitions.critical` — everything unique to one unit: NV, calibration, `persist`, vendor config partitions, the boot
  chain. These are read twice during a backup.
- `partitions.identity` — two partitions that differ between units (on the F50: `prodnv`, `miscdata`).
- `partitions.data_group` — `userdata` + `metadata` (+ `cache`): restored together or not at all.

### 3. Test in this order — stop at the first problem
1. **Back up** (read-only) and run **校验 (check)** on the backup.
2. Back up a **second time** and compare the two `SHA256SUMS`. Only partitions that change while the device runs
   (`misc`, `metadata`, logs, `userdata`) may differ.
3. Right after a backup, do a **rehearsal restore without userdata**: it should report that almost everything is
   identical and skipped.
4. Only then trust a real restore.

### 4. Share the result
Open a GitHub issue with the device JSON, `partition.xml`, the `system` part of `backup.json` (remove serial numbers),
and which steps passed. **Never share the `img/` files** — they contain the unit's IMEI and calibration data.

| `status` | Meaning |
|---|---|
| `experimental` | Not yet run on real hardware |
| `backup-verified` | Steps 1–2 passed on real hardware |
| `verified` | Steps 1–3 passed and a real restore worked |

---

## 中文

Dockyard 通过 `spd_dump` 和设备通信，所以新设备必须是**展锐（Unisoc / Spreadtrum）**芯片，比如用 T760/T770（UMS9620）
的 5G 随身 WiFi、用 V510 平台的 5G CPE。别的芯片（高通、联发科……）要另写一个后端，接口参考 `spd_backend.py`。

### 1. 收集信息（只读，设备正常开机时用 adb）
```sh
adb shell getprop ro.product.model ; adb shell getprop ro.board.platform ; adb shell getprop ro.soc.model
adb shell getprop ro.boot.slot_suffix ; adb shell getprop ro.crypto.type
adb shell ls /dev/block/by-name                                # 分区名
adb shell 'grep -h keydirectory /vendor/etc/fstab.*'           # 有没有开 metadata 加密
```
不要公开序列号和 IMEI。

### 2. 写 `devices/<id>.json`
复制 `devices/zte-f50.json` 改，字段说明见 [devices/README.md](../devices/README.md)。`"status"` 写 `"experimental"`。最要紧的几项：
- `connect.direct.args`：`--wait 300 --kickto 2 exec` 在很多展锐设备上能用，但不是全部。
- `connect.brom`：只有这款芯片有现成的引导文件和地址时才写（见 TomKing062/CVE-2022-38694_unlock_bootloader 的 `soc` 目录），没有就删掉。
- `partitions.critical`：这台机器独有的东西——NV、校准、`persist`、厂商配置分区、引导链。备份时读两遍比对。
- `partitions.identity`：两个每台机器都不一样的分区（F50 是 `prodnv`、`miscdata`），还原前用来认机器。
- `partitions.data_group`：`userdata` + `metadata`（+ `cache`），要么一起还原，要么都不动。

### 3. 按顺序测，有问题就停
1. **备份**（只读），然后对备份点**“校验”**。
2. 再**备份一次**，比较两份的 `SHA256SUMS`。只有运行中会变的分区（`misc`、`metadata`、日志类、`userdata`）可以不一样。
3. 刚备份完就**演练还原（不带 userdata）**：应该显示几乎全部“一样、跳过”。
4. 都通过以后，才相信真正的还原。

### 4. 分享结果
在 GitHub 开一个 issue，附上设备配置 JSON、`partition.xml`、`backup.json` 里的 `system` 部分（删掉序列号），以及哪几步通过了。
**千万别分享 `img/` 里的文件**：里面有这台机器的 IMEI 和校准数据。

| `status` | 含义 |
|---|---|
| `experimental` | 还没在真机上跑过 |
| `backup-verified` | 真机上第 1、2 步通过 |
| `verified` | 第 1–3 步都通过，并且真的还原成功过 |
