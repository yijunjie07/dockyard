# Device profiles / 设备配置

Each supported device has one JSON file here. Dockyard reads it to know how to connect, which
partitions matter, and what extra files are needed. Adding a device is mostly adding a file —
then testing backup → check → restore on real hardware before calling it supported.

每种设备一个 JSON 文件。加新设备主要是加一个配置文件，然后在真机上把 备份 → 校验 → 还原 走一遍。

| Field 字段 | Meaning 含义 |
|---|---|
| `id` | Folder name for backups and `vendor/<id>/`; `--device <id>` · 备份目录名、`--device` 的值 |
| `name`, `short_name` | Shown in the app and messages · 界面和提示里显示的名字 |
| `soc`, `aliases` | Informational · 仅供参考 |
| `status` | `experimental` (not yet run on real hardware), `backup-verified` (a real backup worked), `verified` (backup and restore both worked on real hardware) · 验证程度：实验性 / 只验证过备份 / 已验证 |
| `userdata_note` | What userdata holds on this device (shown next to the checkbox) · userdata 里有什么 |
| `connect.<mode>.args` | `spd_dump` arguments up to the `FDL2 >` prompt. Modes: `direct` (no disassembly), `brom` (BootROM, test-point short). `{vendor}` → `vendor/<id>` · 连接参数 |
| `connect.<mode>.cwd` | Working directory for `spd_dump` (optional) · 工作目录（可选） |
| `connect.<mode>.files` | Files this mode needs: `name`, `url` (pinned commit), `sha256`. Downloaded by `python3 dockyard.py fetch`, never committed · 这种模式要用的文件，编译/安装时下载并校验 |
| `partitions.first_stage` | Boot stage outside the partition table that `r all` also reads (Unisoc: `splloader`) and its size in bytes · 分区表之外的第一级引导 |
| `partitions.critical` | Device-unique partitions (IMEI, calibration, boot chain): read twice during backup and compared · 设备专属分区，备份时读两遍比对 |
| `partitions.identity` | Compared before restore; a mismatch means "probably another unit" · 还原前用来认机器 |
| `partitions.never_write` | Skipped on restore (`spd_dump` skips or only erases them) · 还原时不写 |
| `partitions.not_in_read_all` | Partitions `r all` does not read · `r all` 不读的分区 |
| `partitions.restore_last` | Written last, in this order · 还原时最后写、按这个顺序 |
| `partitions.data_group` | Restored together or not at all (userdata + metadata: the key that decrypts userdata lives in metadata) · 数据组：要么一起还原，要么都不动 |
| `partitions.misc`, `partitions.boot` | Names used to read the slot / pending-update state (AOSP misc layout) and the boot patch level · 用来读槽位、未完成的系统更新和 boot 的安全补丁 |
| `adb.serial` | Optional: adb address used to record model / firmware / serial at backup time · 可选：备份时用 adb 记下型号和版本 |
