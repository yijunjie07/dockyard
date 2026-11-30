#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Dockyard.app 的后台程序：随身 WiFi / 5G 热点的整机备份与还原（展锐下载模式，Mac 有线连接）

App 用 --gui 在后台运行它：标准输出每行一个 JSON 事件（say/stage/ask/progress/log/result），
问题的回答从标准输入一行行读。不加 --gui 时输出文字，只用于开发和测试。

  dockyard.py backup  [--device ID] [--brom] [--no-userdata] --gui
  dockyard.py restore 备份目录 [--brom] [--no-userdata] [--dry-run] --gui
  dockyard.py check   备份目录 --gui      只在电脑上校验备份文件，不连设备
  dockyard.py devices                     列出支持的设备（编译时自检用）
  dockyard.py fetch   [--device ID]       下载 BootROM 模式要用的引导文件并核对 SHA256（编译时用）

每种设备一份配置：devices/<ID>.json（分区、连接参数、要下载的文件）。只有一种设备时可以不写 --device；
还原时用哪种设备从备份里的 backup.json 读。

备份放在 <备份位置>/<设备ID>/<时间>/。备份位置在 App 里选，存在 ~/Library/Application Support/Dockyard/config.json
（App 写，这里只读），默认 ~/DockyardBackups。路径里有空格、中文都可以。

底层是 spd_dump（TomKing062/spreadtrum_flash）。它连上设备后进入 "FDL2 >" 交互提示符，
本程序在同一个会话里一条条发命令：下载模式下 FDL2 只能连一次，断开就得重新拔插。

两种连接方式：
  直连（默认）：先运行，再把设备插到 Mac。spd_dump 在开机的一瞬间把它踢进下载模式，
              用的是设备自己闪存里的引导程序。系统坏了、引导程序还在时都能用。
  BootROM（--brom，App 里叫“短接”）：拆机短接测试点再插 USB，芯片直接进 BootROM，
              再加载 vendor/<ID>/ 里的引导文件。引导程序也坏了（真·变砖）时用。

本文件只依赖 macOS 自带的 python3（3.9），不用第三方库。
"""
import atexit
import hashlib
import json
import os
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
# App 包里：Contents/Resources/dockyard.py 和 Contents/MacOS/spd_dump
SPD = os.environ.get("DOCKYARD_SPD") or os.path.normpath(os.path.join(HERE, "..", "MacOS", "spd_dump"))
DEVICES = os.path.join(HERE, "devices")
VENDOR = os.path.join(HERE, "vendor")
# 默认备份位置（测试时用环境变量 DOCKYARD_BACKUPS 换掉）
DEFAULT_ROOT = os.environ.get("DOCKYARD_BACKUPS") or os.path.expanduser("~/DockyardBackups")
# App 和命令行共用的设置，App 负责写，这里只读：backup_root 当前备份位置，known_roots 以前用过的位置，
# extra_backups 在 App 里单独打开过的备份目录
LOG_DIR = os.environ.get("DOCKYARD_LOGS") or os.path.expanduser("~/Library/Logs/Dockyard")   # 备份位置不能写时放日志
CONFIG = os.environ.get("DOCKYARD_CONFIG") or os.path.expanduser("~/Library/Application Support/Dockyard/config.json")
PROMPT = b"FDL2 >"
CONFIRM = b'to confirm the "'
DONE_MARK = "backup.json"          # 备份完整、校验通过才写这个文件
INCOMPLETE = "INCOMPLETE.txt"      # 没做完的备份：写明缺了什么
MODE_NAME = {"direct": "直连", "brom": "BootROM（短接）"}


class Device:
    """一种设备的全部专属信息，来自 devices/<ID>.json（字段说明见 devices/README.md）"""

    def __init__(self, path):
        with open(path, encoding="utf-8") as f:
            d = json.load(f)
        self.raw = d
        self.id = d["id"]
        self.name = d["name"]
        self.short = d.get("short_name") or d["name"]
        self.connect = d["connect"]
        self.adb = d.get("adb", {})
        self.vendor = os.path.join(VENDOR, self.id)
        p = d["partitions"]
        self.first_stage = p["first_stage"]                    # 分区表之外的第一级引导（展锐是 splloader）
        self.critical = p["critical"]                          # 设备专属、找不回来的分区：备份时读两遍比对
        self.identity = p["identity"]                          # 还原前比对，不一样多半不是同一台
        self.never_write = set(p.get("never_write", []))       # spd_dump 写入时跳过或只擦除：不参与还原
        self.not_in_r_all = set(p.get("not_in_read_all", []))  # "r all" 不读的分区
        self.restore_last = p.get("restore_last", [])          # 还原时放到最后、按这个顺序写
        self.data_group = p.get("data_group", ["userdata", "metadata"])  # 要么一起还原，要么都不动
        self.misc = p.get("misc", "misc")                      # AOSP 布局：recovery 命令、槽位、系统更新状态
        self.boot = p.get("boot", "boot")                      # boot 镜像头里有系统版本和安全补丁

    def connect_args(self, mode):
        """spd_dump 的连接参数和工作目录；{vendor} 换成 vendor/<ID>"""
        c = self.connect.get(mode)
        if not c:
            die("%s 不支持%s模式" % (self.name, MODE_NAME.get(mode, mode)))
        args = [a.replace("{vendor}", self.vendor) for a in c["args"]]
        return args, c.get("cwd", "").replace("{vendor}", self.vendor) or HERE

    def files(self, mode=None):
        """连接要用到的文件（配置里列出、fetch 下载的）；mode=None 是所有模式的"""
        return [f for m, c in self.connect.items() if mode in (None, m) for f in c.get("files", [])]


def load_devices():
    out = {}
    if os.path.isdir(DEVICES):
        for fn in sorted(os.listdir(DEVICES)):
            if fn.endswith(".json"):
                d = Device(os.path.join(DEVICES, fn))
                out[d.id] = d
    return out


def pick_device(want=None):
    devs = load_devices()
    if not devs:
        die("找不到设备配置：%s" % DEVICES)
    if want:
        if want not in devs:
            die("不认识的设备：%s（支持：%s）" % (want, "、".join(devs)))
        return devs[want]
    if len(devs) > 1:
        die("支持多种设备，要用 --device 指定：%s" % "、".join(devs))
    return next(iter(devs.values()))


DEV = None   # 这次操作的设备（Device）


def load_config():
    try:
        with open(CONFIG, encoding="utf-8") as f:
            c = json.load(f)
        return c if isinstance(c, dict) else {}
    except (OSError, ValueError):
        return {}


def backup_root():
    """备份位置：App 里选的，没选过就是默认位置"""
    r = load_config().get("backup_root")
    return r if isinstance(r, str) and r else DEFAULT_ROOT


# ---------------------------------------------------------------- 输出：终端用文字，App 用 JSON 事件
GUI = False
_emit_lock = threading.Lock()


def emit(ev, **kw):
    d = {"ev": ev}
    d.update(kw)
    line = json.dumps(d, ensure_ascii=False)
    with _emit_lock:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def say(msg=""):
    if GUI:
        if msg.strip():
            emit("say", msg=msg.strip("\n"))
    else:
        print(msg, flush=True)


def stage(sid, text):
    """进入一个阶段：App 据此切换步骤显示"""
    if GUI:
        emit("stage", id=sid, text=text)
    else:
        say("\n>>> " + text)


def progress(**kw):
    if GUI:
        emit("progress", **kw)


def die(msg):
    if GUI:
        emit("result", ok=False, msg=msg)
    else:
        say("\n✗ " + msg)
    sys.exit(1)


def ask(msg, aid="", **extra):
    """终端里是 input()；App 里发一个 ask 事件，等它从标准输入回一行"""
    if GUI:
        emit("ask", id=aid, msg=msg.strip(), **extra)
        line = sys.stdin.readline()
        if not line:          # App 没了
            raise KeyboardInterrupt
        return line.rstrip("\n")
    try:
        return input(msg)
    except EOFError:
        return ""


# 正在跑的 spd_dump：不管怎么退出（出错、取消、被 App 结束）都要关掉它，
# 否则它读到标准输入结束会一直空转，占满一个 CPU 核
_sessions = set()


_aliases = []    # spd_alias 建的临时目录


def _cleanup():
    for s in list(_sessions):
        s.kill()
    for d in _aliases:
        shutil.rmtree(d, ignore_errors=True)
    del _aliases[:]


WRITING = False   # 还原的比对/写入/核对阶段：取消要等当前分区做完再停
STOP = 0          # 收到取消的次数


class StopRequested(Exception):
    """写入阶段收到取消：在分区之间停下"""


def _on_signal(signum, frame):
    global STOP
    STOP += 1
    if WRITING and STOP == 1:
        return            # 第一次只做记号，restore 在分区之间检查；再取消一次就强制停
    raise KeyboardInterrupt


def check_stop():
    if STOP:
        raise StopRequested()


atexit.register(_cleanup)
signal.signal(signal.SIGTERM, _on_signal)
signal.signal(signal.SIGHUP, _on_signal)


def sha256(path, limit=None):
    h = hashlib.sha256()
    left = limit
    with open(path, "rb") as f:
        while True:
            n = 8 << 20 if left is None else min(8 << 20, left)
            if n == 0:
                break
            b = f.read(n)
            if not b:
                break
            h.update(b)
            if left is not None:
                left -= len(b)
    return h.hexdigest()


def sha256_range(path, offset, size):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        f.seek(offset)
        left = size
        while left > 0:
            b = f.read(min(8 << 20, left))
            if not b:
                break
            h.update(b)
            left -= len(b)
    return h.hexdigest()


def human(n):
    for unit in ("B", "KiB", "MiB", "GiB"):
        if n < 1024 or unit == "GiB":
            return ("%.1f %s" % (n, unit)) if unit != "B" else "%d B" % n
        n /= 1024.0


def spd_alias(real):
    """给 spd_dump 用的路径。它的命令按空格分词、每个参数最长 383 字节，移动硬盘的路径常常带空格，
    中文一个字又占 3 字节，所以在临时目录里建一个没有空格的短符号链接，指向真正的目录"""
    base = tempfile.mkdtemp(prefix="dy")
    if re.search(r"\s", base) or len(base) > 200:
        shutil.rmtree(base, ignore_errors=True)
        base = tempfile.mkdtemp(prefix="dy", dir="/tmp")
    _aliases.append(base)
    link = os.path.join(base, "d")
    os.symlink(os.path.abspath(real), link)
    return link


def volume_of(path):
    """path 所在磁盘的 (挂载点, 格式)，格式如 apfs / hfs / exfat / msdos（FAT32）/ ntfs / smbfs"""
    try:
        lines = subprocess.run(["/bin/df", "-P", path], capture_output=True, text=True).stdout.splitlines()
        mnt = lines[1].split(None, 5)[5]
        for line in subprocess.run(["/sbin/mount"], capture_output=True, text=True).stdout.splitlines():
            m = re.match(r"^.+? on (.+) \(([^,)]+)", line)
            if m and m.group(1) == mnt:
                return mnt, m.group(2)
        return mnt, ""
    except (OSError, IndexError):
        return "", ""


def check_target(path):
    """备份前检查目标位置：磁盘接着没有、格式放不放得下大文件、能不能写。通过后目录已经建好"""
    parts = os.path.abspath(path).split(os.sep)
    # /Volumes/<盘名> 没挂载时，往里写会写进系统盘的 /Volumes 目录，绝对不能建
    if len(parts) > 2 and parts[1] == "Volumes" and not os.path.ismount(os.path.join("/Volumes", parts[2])):
        die("备份位置所在的磁盘没有连接：/Volumes/%s。插上磁盘，或者换个位置。" % parts[2])
    probe = path
    while not os.path.exists(probe):
        probe = os.path.dirname(probe)
    mnt, fs = volume_of(probe)
    if fs == "msdos":
        die("%s 是 FAT32 格式，单个文件不能超过 4 GB，放不下分区备份。换个位置，或者把这块磁盘抹成 exFAT / APFS。" % mnt)
    try:
        os.makedirs(path, exist_ok=True)
    except OSError as e:
        die("备份位置不能写入：%s（%s）%s" % (path, e.strerror, "。Mac 默认不能写 NTFS 格式的磁盘" if fs == "ntfs" else ""))
    if not os.access(path, os.W_OK):
        die("备份位置不能写入：%s%s" % (path, "。Mac 默认不能写 NTFS 格式的磁盘" if fs == "ntfs" else ""))


def keep_awake():
    """备份、还原一次要半小时：期间不让 Mac 自动睡眠（合上盖子除外），本进程退出时自动解除"""
    try:
        subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())], stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass


VAB_MAGIC = 0x56740AB0
VAB_STATUS = {0: "没有", 1: "状态未知", 2: "快照已生成、等待合并", 3: "正在合并", 4: "已取消"}


def read_misc(path):
    """按 AOSP 布局读 misc：开头 recovery 命令，0x800 当前槽，0x8000 虚拟 A/B 的合并状态。读不到的项不返回"""
    try:
        with open(path, "rb") as f:
            m = f.read(0x8000 + 16)
    except OSError:
        return {}

    def cstr(b):
        return b.split(b"\0", 1)[0].decode("utf-8", "replace").strip()
    out = {"command": cstr(m[0:32]), "recovery": cstr(m[64:832])}
    if cstr(m[0x800:0x820]) in ("_a", "_b"):
        out["slot"] = cstr(m[0x800:0x820])
    if len(m) >= 0x8007 and struct.unpack("<I", m[0x8001:0x8005])[0] == VAB_MAGIC:
        out["merge_status"] = m[0x8005]
    return out


def update_pending(misc):
    return misc.get("merge_status") in (2, 3)


def boot_version(path):
    """boot 镜像头里的 (系统版本, (年, 月))；芯片里的加密钥匙绑定的就是这个补丁级别。不是 boot 镜像返回 None"""
    try:
        with open(path, "rb") as f:
            h = f.read(48)
    except OSError:
        return None
    if len(h) < 48 or h[:8] != b"ANDROID!":
        return None
    hv = struct.unpack("<I", h[40:44])[0]
    v = struct.unpack("<I", h[16:20] if hv >= 3 else h[44:48])[0]
    if not v:
        return None
    return (v >> 25, (v >> 18) & 0x7F, (v >> 11) & 0x7F), (((v >> 4) & 0x7F) + 2000, v & 0xF)


def patch_text(bv):
    return "%d-%02d" % bv[1] if bv else "未知"


def older(a, b):
    """a 比 b 旧：先比安全补丁，再比系统版本"""
    return bool(a and b) and (a[1], a[0]) < (b[1], b[0])


def system_info(img):
    """从备份的分区里读：当前槽、boot 的系统版本和补丁、有没有没完成的系统更新、misc 里的 recovery 命令"""
    misc = read_misc(os.path.join(img, DEV.misc + ".bin"))
    slot = misc.get("slot", "_a")
    bv = boot_version(os.path.join(img, DEV.boot + slot + ".bin"))
    return {"slot": slot, "boot_patch": patch_text(bv) if bv else None,
            "os_version": ".".join(map(str, bv[0])) if bv else None,
            "pending_update": update_pending(misc), "recovery_command": misc.get("command", "")}


def parse_xml(path):
    """spd_dump 的 partition_list：<Partition id="名字" size="MiB"/>，最后一个分区 size 是 0xffffffff（占满剩余）"""
    out = []
    for p in ET.parse(path).getroot().iter("Partition"):
        s = p.get("size", "0")
        out.append((p.get("id"), None if s.lower() == "0xffffffff" else int(s)))
    return out


def wechat_running():
    try:
        r = subprocess.run(["pgrep", "-x", "WeChat"], capture_output=True)
        return r.returncode == 0
    except Exception:
        return False


def device_info():
    """设备还连着 WiFi、能用 adb 时，顺手记下型号、版本、序列号，还原时用来提醒是不是同一台"""
    # 从 App 启动时 PATH 里没有 Homebrew，常见位置都找一下
    adb = shutil.which("adb") or next((p for p in ("/opt/homebrew/bin/adb", "/usr/local/bin/adb")
                                       if os.access(p, os.X_OK)), None)
    serial = os.environ.get("DOCKYARD_ADB", DEV.adb.get("serial", ""))
    if not adb or not serial:
        return {}
    try:
        subprocess.run([adb, "connect", serial], capture_output=True, timeout=8, stdin=subprocess.DEVNULL)
        props = {}
        for k in ("ro.product.model", "ro.build.display.id", "ro.serialno", "ro.boot.slot_suffix",
                  "ro.build.fingerprint", "ro.build.version.security_patch", "ro.vendor.build.security_patch",
                  "ro.boot.verifiedbootstate", "ro.boot.flash.locked"):
            r = subprocess.run([adb, "-s", serial, "shell", "getprop", k], capture_output=True,
                               timeout=8, stdin=subprocess.DEVNULL, text=True)
            if r.returncode == 0 and r.stdout.strip():
                props[k] = r.stdout.strip()
        return props
    except Exception:
        return {}


# ---------------------------------------------------------------- spd_dump 会话
class SpdError(Exception):
    pass


class Session:
    """一个 spd_dump 交互会话。命令发出去之后，等下一个 "FDL2 >" 出现就算这条做完了。"""

    KEEP = 1 << 20   # 只留最近 1 MiB 输出在内存里，完整的在日志文件

    def __init__(self, mode, log_path):
        self.mode = mode
        self.log = open(log_path, "ab")
        self.buf = bytearray()
        self.total = 0           # 从开始到现在一共收到多少字节（buf 是它的末尾）
        self.prompts = 0
        self.confirms = 0
        self.lock = threading.Condition()
        self.proc = None
        self.quiet = False
        self.stuck = False

    def _reader(self):
        fd = self.proc.stdout.fileno()
        while True:
            try:
                b = os.read(fd, 65536)
            except OSError:
                b = b""
            if not b:
                break
            self.log.write(b)
            self.log.flush()
            if GUI:
                emit("log", text=b.decode("utf-8", "replace"))
            elif not self.quiet:
                sys.stdout.write(b.decode("utf-8", "replace"))
                sys.stdout.flush()
            with self.lock:
                # 提示符可能被切在两块之间：拿上一块的末尾拼起来再数
                edge = bytes(self.buf[-(len(PROMPT) - 1):]) if self.buf else b""
                self.prompts += (edge + b).count(PROMPT) - edge.count(PROMPT)
                # 停在 FDL1/BROM 提示符 = 没进到 FDL2，不用再等
                if not self.prompts and (b"FDL1 >" in edge + b or b"BROM >" in edge + b):
                    self.stuck = True
                edge = bytes(self.buf[-(len(CONFIRM) - 1):]) if self.buf else b""
                self.confirms += (edge + b).count(CONFIRM) - edge.count(CONFIRM)
                self.buf += b
                self.total += len(b)
                if len(self.buf) > 2 * self.KEEP:
                    del self.buf[:-self.KEEP]
                self.lock.notify_all()
        with self.lock:
            self.lock.notify_all()

    def since(self, start):
        """start 之后收到的输出（太早的已经丢了，就从内存里最早的开始）"""
        first = self.total - len(self.buf)
        return bytes(self.buf[max(0, start - first):]).decode("utf-8", "replace")

    def start(self):
        precheck(self.mode)
        args, cwd = DEV.connect_args(self.mode)
        # 工作目录由设备配置给出：BootROM 模式有的文件 spd_dump 按名字从当前目录找
        self.proc = subprocess.Popen([SPD] + args, cwd=cwd, stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=0)
        _sessions.add(self)
        threading.Thread(target=self._reader, daemon=True).start()
        # --wait 300：等设备插上最多 5 分钟，再给加载 FDL 留一分钟
        if not self._wait_prompt(1, 400):
            out = self.tail()
            self.kill()
            raise SpdError("没有连上下载模式。\n--- spd_dump 最后的输出 ---\n" + out)

    def _wait_prompt(self, target, timeout):
        end = time.time() + timeout
        with self.lock:
            while self.prompts < target:
                if self.stuck:
                    return False
                if self.proc.poll() is not None and self.prompts < target:
                    # 进程已经退出；把管道里剩下的读完再判断
                    self.lock.wait(0.3)
                    return self.prompts >= target
                left = end - time.time()
                if left <= 0:
                    return False
                self.lock.wait(min(left, 1.0))
        return True

    def tail(self, n=1500):
        with self.lock:
            return self.buf[-n:].decode("utf-8", "replace")

    def cmd(self, line, timeout=7200, confirm=False, soft=False):
        """发一条命令，等它做完。confirm=True 时遇到 spd_dump 的 y/n 确认自动答 y（读 userdata 会问）。
        soft=True：输出里有报错也不中止（r all 读不了某个分区时继续读别的，事后按文件核对）。"""
        if self.proc.poll() is not None:
            raise SpdError("spd_dump 已经退出（设备断开了？）\n" + self.tail())
        with self.lock:
            start = self.total
            target = self.prompts + 1
            confirms = self.confirms
        self.proc.stdin.write((line + "\n").encode())
        self.proc.stdin.flush()
        if confirm:
            end = time.time() + 60
            with self.lock:
                while self.confirms <= confirms and self.prompts < target and time.time() < end:
                    self.lock.wait(0.5)
                need = self.confirms > confirms
            if need:
                self.proc.stdin.write(b"y\n")
                self.proc.stdin.flush()
        if not self._wait_prompt(target, timeout):
            raise SpdError("命令没有做完：%s\n%s" % (line, self.tail()))
        with self.lock:
            out = self.since(start)
        bad = re.search(r"(failed|timeout reached|unexpected|part not exist|blacklist|broken NV|"
                        r"Partition table not available|FDL NOT READY|incompatible)", out, re.I)
        if bad and not soft:
            raise SpdError("命令出错：%s\n%s" % (line, out[-1500:]))
        return out

    def reset(self):
        """让设备正常重启；reset 成功后 spd_dump 自己退出"""
        try:
            if self.proc.poll() is None:
                self.proc.stdin.write(b"reset\n")
                self.proc.stdin.flush()
                self.proc.wait(timeout=30)
        except Exception:
            pass
        self.kill()

    def kill(self):
        _sessions.discard(self)
        if self.proc and self.proc.poll() is None:
            self.proc.kill()
            try:
                self.proc.wait(timeout=5)
            except Exception:
                pass


def precheck(mode):
    if not os.access(SPD, os.X_OK):
        die("找不到 spd_dump：%s（App 不完整，用 build-app.sh 重新编译）" % SPD)
    DEV.connect_args(mode)      # 设备不支持这种连接方式时直接报错
    for f in DEV.files(mode):
        if not os.path.exists(os.path.join(DEV.vendor, f["name"])):
            die("%s模式缺少 vendor/%s/%s（App 不完整，用 build-app.sh 重新编译）" % (MODE_NAME[mode], DEV.id, f["name"]))


def connect(mode, log_path):
    """反复尝试直到连上。直连模式偶尔要试好几次（官方工具也这么说）。"""
    attempt = 0
    while True:
        attempt += 1
        stage("plug", "连接 " + DEV.short)
        if GUI:
            ask("把 %s 拔下来等 10 秒，准备好后点继续，再把它插到这台 Mac 上" % DEV.short, "plug",
                mode=mode, attempt=attempt)
        else:
            say("")
            say("=" * 60)
            if attempt == 1:
                say("现在：")
                say("  1. 把 %s 从电源（充电头、电脑）上拔下来，等 10 秒，让它完全断电" % DEV.short)
                if mode == "brom":
                    say("  2. 准备好短接测试点")
                say("  %d. 按回车后，%s把 %s 用数据线插到这台 Mac 上" %
                    (3 if mode == "brom" else 2, "一边短接、一边" if mode == "brom" else "", DEV.short))
            else:
                say("第 %d 次尝试：拔掉 %s，等 10 秒，按回车，再插上" % (attempt, DEV.short))
            say("=" * 60)
            ask("准备好了按回车……")
        stage("wait", "等 %s 插上（最多 5 分钟）" % DEV.short)
        s = Session(mode, log_path)
        try:
            s.start()
            say("✓ 已进入下载模式（FDL2）")
            return s
        except SpdError as e:
            hint = ""
            if mode == "direct" and attempt >= 3 and "brom" in DEV.connect:
                hint = "直连已经失败 %d 次。可以继续重试，或者放弃后改用短接模式。" % attempt
            if GUI:
                a = ask("没有连上下载模式。" + (" " + hint if hint else ""), "retry",
                        attempt=attempt, detail=str(e)[-1200:])
            else:
                say("\n" + str(e))
                if hint:
                    say(hint)
                a = ask("重试吗？[回车=重试 / q=退出] ")
            if a.strip().lower() == "q":
                die("没有连上 %s，已放弃" % DEV.short)


# ---------------------------------------------------------------- 备份
def backup(mode, want_userdata):
    precheck(mode)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    root = os.path.join(backup_root(), DEV.id)
    check_target(root)
    out = os.path.join(root, stamp)
    k = 1
    while os.path.exists(out):
        k += 1
        out = os.path.join(root, "%s-%d" % (stamp, k))
    img = os.path.join(out, "img")
    chk = os.path.join(out, ".check")
    os.makedirs(img)
    os.makedirs(chk)
    try:
        _backup(out, img, chk, stamp, mode, want_userdata)
    except BaseException:
        # 一个分区都还没读到就退出（连不上、按了 q、Ctrl+C）：不留空目录
        if not os.listdir(img):
            shutil.rmtree(out, ignore_errors=True)
        raise


def _backup(out, img, chk, stamp, mode, want_userdata):
    need = int(os.environ.get("DOCKYARD_MIN_FREE_GIB", 30 if want_userdata else 8)) << 30
    free = shutil.disk_usage(out).free
    if free < need:
        die("Mac 剩余空间 %s，不够（至少要 %s）" % (human(free), human(need)))
    if wechat_running():
        ask("微信 Mac 版会去探测新插上的 USB 设备，可能把设备抢走。请先退出微信再继续。\n"
            "退出微信后按回车继续……", "wechat")
    info = {"created": stamp, "device": DEV.id, "device_name": DEV.name, "mode": mode,
            "userdata": want_userdata, "props": device_info()}
    if info["props"]:
        say("从 adb 读到：%s" % json.dumps(info["props"], ensure_ascii=False))
    say("备份会存到：%s" % out)
    say("期间 %s 不能上网%s。" % (DEV.short, "，带 userdata 大约要半小时以上" if want_userdata else ""))

    a = spd_alias(out)       # 给 spd_dump 的路径：没有空格、足够短
    s = connect(mode, os.path.join(out, "spd_dump.log"))
    t0 = time.time()
    watcher = None
    try:
        # 设了 path 之后 spd_dump 的输出文件都只取文件名、放进 path 目录
        s.cmd("path " + a)
        ptable = ptable_sizes(s.cmd("partition_list partition.xml", timeout=120))
        s.cmd("path " + os.path.join(a, "img"))
        watcher = DirProgress([img, chk], backup_total(ptable, want_userdata)) if GUI else None
        stage("read", "读取全部分区（不含 userdata/cache/blackbox）")
        s.cmd("r all", soft=True)   # 个别分区读不了也读完别的；缺什么下面按文件核对时列出来
        if want_userdata:
            stage("userdata", "读取 userdata（20 GiB，比较久）")
            s.cmd("r userdata", confirm=True, timeout=6 * 3600)
        stage("recheck", "关键分区再读一遍，和第一遍比对")
        s.cmd("path " + os.path.join(a, ".check"))
        for p in DEV.critical:
            s.cmd("r " + p)
    except SpdError as e:
        s.kill()
        open(os.path.join(out, INCOMPLETE), "w").write(str(e))
        die("备份中断：%s\n这次的文件不完整，不能拿来还原。重新运行再备份一次。" % e)
    finally:
        if watcher:
            watcher.stop()
    s.reset()
    info["seconds"] = int(time.time() - t0)
    say("✓ 读取完成，%s 正在重启。下面在电脑上校验文件（不用再连着设备）……" % DEV.short)
    verify_new_backup(out, info, want_userdata)


def ptable_sizes(out):
    """partition_list 打印的每行 "  序号  名字  大小MB"：比 xml 好，最后一个分区（userdata）也有真实大小"""
    sizes = {DEV.first_stage["name"]: DEV.first_stage["bytes"]}
    for m in re.finditer(r"^\s*\d+\s+(\S+)\s+(\d+)MB\s*$", out, re.M):
        sizes[m.group(1)] = int(m.group(2)) << 20
    return sizes


def backup_total(sizes, want_userdata):
    """备份一共要读多少字节：r all + userdata + 关键分区第二遍（用来算进度）"""
    total = 0
    for n, b in sizes.items():
        if n in DEV.not_in_r_all and not (n == "userdata" and want_userdata):
            continue
        total += b
    total += sum(sizes.get(n, 0) for n in DEV.critical)
    return total


class DirProgress:
    """每秒数一次备份目录里文件的总大小，换算成进度、速度、剩余时间发给 App"""

    def __init__(self, dirs, total):
        self.dirs, self.total = dirs, max(total, 1)
        self.stopped = threading.Event()
        self.t0 = time.time()
        self.hist = []
        threading.Thread(target=self._run, daemon=True).start()

    def _run(self):
        while not self.stopped.wait(1.0):
            done, newest, mt = 0, "", 0
            for d in self.dirs:
                try:
                    for e in os.scandir(d):
                        st = e.stat()
                        done += st.st_size
                        if st.st_mtime > mt:
                            mt, newest = st.st_mtime, e.name[:-4] if e.name.endswith(".bin") else e.name
                except OSError:
                    pass
            now = time.time()
            self.hist = [h for h in self.hist if now - h[0] <= 10] + [(now, done)]
            t, b = self.hist[0]
            speed = (done - b) / (now - t) if now > t else 0
            eta = int((self.total - done) / speed) if speed > 0 and done < self.total else None
            progress(done=done, total=self.total, speed=int(speed), eta=eta, part=newest,
                     elapsed=int(now - self.t0))

    def stop(self):
        self.stopped.set()


def verify_new_backup(out, info, want_userdata):
    img = os.path.join(out, "img")
    chk = os.path.join(out, ".check")
    parts = parse_xml(os.path.join(out, "partition.xml"))
    problems = []
    expect = [DEV.first_stage["name"]] + [n for n, _ in parts if n not in DEV.not_in_r_all]
    if want_userdata:
        expect.append("userdata")
    sizes = dict(parts)
    sizes[DEV.first_stage["name"]] = DEV.first_stage["bytes"] / 1048576.0
    for n in expect:
        f = os.path.join(img, n + ".bin")
        if not os.path.exists(f):
            problems.append("%s：文件不存在" % n)
            continue
        mib = sizes.get(n)
        real = os.path.getsize(f)
        want = None if mib is None else int(mib * 1048576)
        # 名字带 nv1 的（nr_fixnv1_*、nr_runtimenv1）spd_dump 实际读的是 nv2 从第 512 字节起的内容，
        # 少 512 字节；还原时它也按这个格式写 NV，所以原样保存
        if want is not None and "nv1" in n:
            want -= 512
        if want is not None and real != want:
            problems.append("%s：大小 %d，应为 %d" % (n, real, want))
    stage("hash", "在电脑上计算校验值（不用再连着设备）")
    sums = {}
    for i, n in enumerate(expect, 1):
        f = os.path.join(img, n + ".bin")
        if os.path.exists(f):
            progress(i=i, n=len(expect), part=n)
            sums[n] = sha256(f)
    with open(os.path.join(out, "SHA256SUMS"), "w") as fo:
        for n in expect:
            if n in sums:
                fo.write("%s  img/%s.bin\n" % (sums[n], n))
    for n in DEV.critical:
        a = os.path.join(img, n + ".bin")
        b = os.path.join(chk, n + ".bin")
        if n in sums and os.path.exists(b) and sha256(b) != sums[n]:
            problems.append("%s：两次读出来不一样（连接不稳？）" % n)
    shutil.rmtree(chk, ignore_errors=True)
    total = sum(os.path.getsize(os.path.join(img, n + ".bin")) for n in sums)
    info.update({"partitions": len(sums), "bytes": total, "problems": problems, "system": system_info(img)})
    if problems:
        open(os.path.join(out, INCOMPLETE), "w").write("\n".join(problems))
        die("备份有问题，不能用来还原：\n  " + "\n  ".join(problems))
    with open(os.path.join(out, DONE_MARK), "w") as fo:
        json.dump(info, fo, ensure_ascii=False, indent=2)
    msg = "备份完成：%d 个分区，共 %s，用时 %d 分钟" % (len(sums), human(total), info["seconds"] // 60)
    if info["system"]["pending_update"]:
        msg += ("\n⚠ 备份时 %s 有没完成的系统更新（还在等待合并）。这份备份能用，但最好让它正常开机、"
                "等更新完成后再备份一次。" % DEV.short)
    if GUI:
        emit("result", ok=True, msg=msg, path=out)
        return
    say("\n✓ " + msg)
    say("  位置：%s" % out)
    say("  里面有这台 %s 的 IMEI 和校准数据，别发给别人。" % DEV.short)


def check(out, final=False):
    """不连设备，只校验备份文件有没有坏。final=True：这是 check 命令本身，App 要一个结果事件"""
    if not os.path.exists(os.path.join(out, DONE_MARK)):
        die("%s 不是完整的备份（没有 %s）" % (out, DONE_MARK))
    stage("check", "校验备份文件")
    bad = []
    lines = open(os.path.join(out, "SHA256SUMS")).read().split("\n")
    lines = [l for l in lines if l.strip()]
    for i, line in enumerate(lines, 1):
        want, rel = line.split("  ", 1)
        f = os.path.join(out, rel)
        if GUI:
            progress(i=i, n=len(lines), part=rel[4:-4])
        else:
            sys.stdout.write("\r校验 %d/%d %-30s" % (i, len(lines), rel[4:]))
            sys.stdout.flush()
        if not os.path.exists(f) or sha256(f) != want:
            bad.append(rel)
    if not GUI:
        say("")
    if bad:
        die("这些文件坏了或丢了：" + " ".join(bad))
    if final and GUI:
        emit("result", ok=True, msg="备份文件完好：%d 个" % len(lines), path=out)
    else:
        say("✓ 备份文件完好：%d 个" % len(lines))
    return dict(l.split("  ", 1)[::-1] for l in lines)


# ---------------------------------------------------------------- 还原
def restore_order(names):
    """写入顺序：设备数据 → B 槽 → A 槽 → 设备配置的 restore_last（F50：super、metadata、userdata、splloader、misc）。
    有的机器下载模式写 X_a 会顺带改 X_b（F50 有人实测到），所以 A 放在 B 后面，最后整体读回核对。"""
    late = DEV.restore_last
    body = [n for n in names if n not in late]
    data = [n for n in body if not n.endswith(("_a", "_b"))]
    b = [n for n in body if n.endswith("_b")]
    a = [n for n in body if n.endswith("_a")]
    return data + b + a + [n for n in late if n in names]


def precheck_restore(s, tmp, img, restore_data):
    """认完机器、写任何东西之前的检查：设备上有没有没完成的系统更新、备份的 misc 有没有待执行的
    recovery 命令、备份的系统是不是比设备现在的旧。用户不输入“继续”就停，什么都不写"""
    def read_dev(n):
        s.cmd("r " + n)
        return os.path.join(tmp, n + ".bin")

    f = read_dev(DEV.misc)
    cur = read_misc(f)
    os.remove(f)
    if update_pending(cur):
        if ask("%s 上有没完成的系统更新（%s）。现在还原会和更新的快照冲突，可能开不了机。\n"
               "建议先让它正常开机、等更新完成后再还原。仍要继续请输入 继续：" % (DEV.short, VAB_STATUS.get(cur["merge_status"])),
               "pending_update").strip() != "继续":
            raise SpdError("已取消，什么都没写。")
    bak = read_misc(os.path.join(img, DEV.misc + ".bin"))
    if bak.get("command"):
        if ask("备份里的 misc 带着一条待执行的命令（%s %s）：还原后开机会执行它，可能会清空数据。\n"
               "确定继续请输入 继续：" % (bak["command"], bak.get("recovery", "").replace("\n", " ")),
               "backup_command").strip() != "继续":
            raise SpdError("已取消，什么都没写。")
    slot = cur.get("slot", "_a")
    f = read_dev(DEV.boot + slot)
    dv = boot_version(f)
    os.remove(f)
    bv = boot_version(os.path.join(img, DEV.boot + bak.get("slot", "_a") + ".bin"))
    if older(bv, dv):
        if restore_data:
            why = ("备份的系统（安全补丁 %s）比 %s 现在的（%s）旧。\n系统能还原回去；但如果这期间升级过，"
                   "芯片可能已经作废了旧的数据钥匙，开机时可能提示清除数据。" % (patch_text(bv), DEV.short, patch_text(dv)))
        else:
            why = ("备份的系统（安全补丁 %s）比 %s 现在的（%s）旧，而这次不还原 userdata。\n"
                   "系统降级后，现在的数据很可能解不开，开机会提示清除数据。建议勾选“连 userdata 一起还原”，或者取消。"
                   % (patch_text(bv), DEV.short, patch_text(dv)))
        if ask(why + "\n确定继续请输入 继续：", "older_system", backup=patch_text(bv), device=patch_text(dv)).strip() != "继续":
            raise SpdError("已取消，什么都没写。")


def restore(out, mode, want_userdata, dry_run, want_dev=None):
    global DEV
    sums = check(out)
    info = json.load(open(os.path.join(out, DONE_MARK)))
    if not isinstance(info.get("device"), str):
        die("备份里没有记录是哪种设备：%s" % out)
    if want_dev and want_dev != info["device"]:
        die("这个备份是 %s 的，不是 %s" % (info["device"], want_dev))
    DEV = pick_device(info["device"])
    img = os.path.join(out, "img")
    names = [rel[4:-4] for rel in sums]
    # 数据组（userdata + metadata）要么一起还原，要么都不动：解开 userdata 的钥匙、系统更新和 checkpoint 的状态
    # 都在 metadata 里，只还原其中一个，数据可能解不开
    restore_data = want_userdata and bool(info.get("userdata"))
    held = [] if restore_data else [n for n in names if n in DEV.data_group]
    names = [n for n in names if n not in held]
    skipped = [n for n in names if n in DEV.never_write]
    names = [n for n in names if n not in DEV.never_write]
    order = restore_order(names)
    props = info.get("props", {})
    say("\n备份：%s（%s，%s，%s）" % (out, DEV.name, props.get("ro.build.display.id", "版本未知"),
                                    props.get("ro.serialno", "序列号未知")))
    say("会核对并按需写回 %d 个分区%s。" % (len(order), "（含 userdata）" if "userdata" in order else ""))
    say("不会写：%s（刷机工具对它们是跳过/擦除，开机会自己重建）" % "、".join(skipped))
    others = [n for n in held if n != "userdata"]
    if others:
        say("不还原 userdata，所以 %s 也不还原：解开数据的钥匙和系统更新状态在里面，必须和 userdata 一起还原。"
            % "、".join(others))
    if dry_run:
        say("\n[演练] 写入顺序：\n  " + " ".join(order))
        if GUI:
            emit("result", ok=True, msg="演练：会核对 %d 个分区" % len(order), order=order, held=held)
        return
    if ask("\n确认还原请输入 还原 两个字：", "confirm_restore").strip() != "还原":
        die("已取消")

    # 备份在不能写的磁盘上（比如 Mac 默认只读的 NTFS）也能还原：临时文件和日志放到别处
    if os.access(out, os.W_OK):
        tmp, logdir = os.path.join(out, ".restore-tmp"), out
    else:
        tmp, logdir = tempfile.mkdtemp(prefix="dyrestore"), LOG_DIR
        os.makedirs(logdir, exist_ok=True)
        say("备份所在的位置不能写入，日志放在 %s" % logdir)
    shutil.rmtree(tmp, ignore_errors=True)
    os.makedirs(tmp)
    at, ai = spd_alias(tmp), spd_alias(img)     # 给 spd_dump 的路径：没有空格、足够短
    s = connect(mode, os.path.join(logdir, "restore-%s.log" % time.strftime("%Y%m%d-%H%M%S")))
    report = {"same": [], "written": [], "mismatch": [], "held": held}
    global WRITING
    try:
        stage("identify", "核对分区表，确认是同一台 " + DEV.short)
        s.cmd("path " + at)
        cur_xml = os.path.join(tmp, "partition.xml")
        s.cmd("partition_list partition.xml", timeout=120)
        if parse_xml(cur_xml) != parse_xml(os.path.join(out, "partition.xml")):
            raise SpdError("这台设备的分区表和备份里的不一样，停止（不是同一型号/布局？）。什么都没写。")
        # 认机器：设备专属分区和备份不一样，多半不是同一台
        for n in DEV.identity:
            s.cmd("r " + n)
            if sha256(os.path.join(tmp, n + ".bin")) != sums["img/%s.bin" % n]:
                say("\n⚠ %s 和备份不一样：这个备份可能不是这台 %s 的，或者它本身坏了。" % (n, DEV.short))
                if ask("%s 和备份不一样：这个备份可能不是这台 %s 的，或者它本身坏了。\n"
                       "确定还要继续写入，请输入 继续：" % (n, DEV.short), "identity", part=n).strip() != "继续":
                    raise SpdError("已取消，什么都没写。")
                break
        precheck_restore(s, tmp, img, restore_data)

        def same(n):
            if n == "userdata":
                return False
            s.cmd("r " + n)
            f = os.path.join(tmp, n + ".bin")
            ok = sha256(f) == sums["img/%s.bin" % n]
            os.remove(f)
            return ok

        WRITING = True
        stage("write", "逐个比对，不一样的写回")
        for i, n in enumerate(order, 1):
            check_stop()
            progress(i=i, n=len(order), part=n, step="compare")
            if not GUI:
                say("\n[%d/%d] %s" % (i, len(order), n))
            if same(n):
                report["same"].append(n)
                if not GUI:
                    say("  和备份一样，跳过")
                continue
            check_stop()
            progress(i=i, n=len(order), part=n, step="write")
            report["in_progress"] = n
            s.cmd("w %s %s" % (n, os.path.join(ai, n + ".bin")), timeout=6 * 3600)
            del report["in_progress"]
            report["written"].append(n)
            say("%s 已写入" % n)

        # 读回核对。按同样的顺序（B 在 A 前）把不一致的重写一次；如果这台机器写一个槽会带上另一个槽，
        # 这样最后留下的是 A 槽（平时启动的那个）正确。重写过的话再整体核对一遍，只报告不再写。
        stage("verify", "全部读回核对")
        rewrote = False
        for i, n in enumerate(order, 1):
            check_stop()
            progress(i=i, n=len(order), part=n, step="verify")
            if n != "userdata" and not same(n):
                say("%s 不一致，重写一次" % n)
                report["in_progress"] = n
                s.cmd("w %s %s" % (n, os.path.join(ai, n + ".bin")), timeout=3600)
                del report["in_progress"]
                rewrote = True
        if rewrote:
            stage("verify2", "重写过，再整体核对一遍")
            for i, n in enumerate(order, 1):
                check_stop()
                progress(i=i, n=len(order), part=n, step="verify")
                if n != "userdata" and not same(n):
                    report["mismatch"].append(n)
        if "userdata" in order:
            say("userdata 抽查头、中、尾各 64 MiB")
            f = os.path.join(img, "userdata.bin")
            size = os.path.getsize(f)
            n = min(64 << 20, size)
            for off in sorted({0, (size // 2) & ~0xFFFFF, size - n}):
                check_stop()
                part = os.path.join(tmp, "ud.bin")
                s.cmd("read_part userdata %d %d ud.bin" % (off, n), confirm=True)
                if sha256(part) != sha256_range(f, off, n):
                    report["mismatch"].append("userdata@%d" % off)
                os.remove(part)
    except StopRequested:
        # 停在两个分区之间：没有写了一半的分区。不自动重启，设备现在是部分还原的状态
        WRITING = False
        s.kill()
        shutil.rmtree(tmp, ignore_errors=True)
        report["cancelled"] = True
        json.dump(report, open(os.path.join(logdir, "restore-report.json"), "w"), ensure_ascii=False, indent=2)
        summary = "写入 %d 个：%s" % (len(report["written"]), " ".join(report["written"]) or "无")
        msg = ("已停止，停在两个分区之间，没有只写了一半的分区。\n%s现在是部分还原的状态，可能开不了机；"
               "重新还原就行，已经一样的分区会自动跳过。" % ("" if not report["written"] else DEV.short + " "))
        if GUI:
            emit("result", ok=False, cancelled=True, msg=msg, summary=summary, report=report, code=130)
        else:
            say("\n本次：" + summary)
            say(msg)
        sys.exit(130)
    except (SpdError, KeyboardInterrupt) as e:
        WRITING = False
        s.kill()
        shutil.rmtree(tmp, ignore_errors=True)
        half = report.pop("in_progress", None)
        if half:
            report["interrupted"] = half
        json.dump(report, open(os.path.join(logdir, "restore-report.json"), "w"), ensure_ascii=False, indent=2)
        if isinstance(e, KeyboardInterrupt):
            why = "强制停止。" if (report["written"] or half) else "已取消，什么都没写。"
        else:
            why = "还原中断：%s" % e
        if half:
            why += "\n写 %s 的时候中断了，它可能只写了一半。" % half
        if report["written"] or half:
            why += "\n%s 可能停在半刷状态。不要慌：重新还原，已经一样的分区会自动跳过，写了一半的会重新写。" % DEV.short
        if isinstance(e, KeyboardInterrupt):
            if GUI:
                emit("result", ok=False, cancelled=True, msg=why, report=report, code=130)
            else:
                say("\n" + why)
            sys.exit(130)
        die(why)
    WRITING = False
    s.reset()
    shutil.rmtree(tmp, ignore_errors=True)
    json.dump(report, open(os.path.join(logdir, "restore-report.json"), "w"), ensure_ascii=False, indent=2)
    summary = "一样跳过 %d 个，写入 %d 个：%s" % (len(report["same"]), len(report["written"]),
                                          " ".join(report["written"]) or "无")
    if report["mismatch"]:
        msg = "读回和备份不一致：%s" % " ".join(report["mismatch"])
        if all(m.endswith("_b") for m in report["mismatch"]):
            hint = ("都是 B 槽：这台机器的下载模式写一个槽会顺带改另一个槽，B 槽成了 A 槽的副本。"
                    "平时从 A 槽启动，不受影响。")
        else:
            hint = "再还原一次（和备份一样的分区会自动跳过）；还不行就别再试，把备份目录里的 restore-*.log 留着排查。"
        if GUI:
            emit("result", ok=False, msg=msg + "\n" + hint, summary=summary, report=report, code=2)
        else:
            say("\n本次：" + summary)
            say("✗ " + msg)
            say("  " + hint)
        sys.exit(2)
    if GUI:
        emit("result", ok=True, msg="还原完成，全部和备份一致。%s 正在重启。" % DEV.short, summary=summary, report=report)
    else:
        say("\n本次：" + summary)
        say("✓ 还原完成，全部和备份一致。%s 正在重启。" % DEV.short)


# ---------------------------------------------------------------- 设备列表、下载引导文件
def list_devices():
    for d in load_devices().values():
        modes = "、".join(MODE_NAME.get(m, m) for m in d.connect)
        say("%-12s %s（%s）  连接方式：%s" % (d.id, d.name, d.raw.get("soc", ""), modes))


def fetch(devs):
    """下载设备配置里列出的文件（BootROM 模式要用），核对 SHA256；已经有而且校验对的跳过"""
    curl = shutil.which("curl") or "/usr/bin/curl"
    bad = 0
    for d in devs:
        for f in d.files():
            dst = os.path.join(d.vendor, f["name"])
            label = "vendor/%s/%s" % (d.id, f["name"])
            if os.path.exists(dst) and sha256(dst) == f["sha256"]:
                say("✓ %s 已有" % label)
                continue
            os.makedirs(d.vendor, exist_ok=True)
            tmp = dst + ".tmp"
            r = subprocess.run([curl, "-fsSL", "-o", tmp, f["url"]])
            got = sha256(tmp) if r.returncode == 0 and os.path.exists(tmp) else None
            if got != f["sha256"]:
                if os.path.exists(tmp):
                    os.remove(tmp)
                say("✗ %s：%s" % (label, "下载失败" if got is None else "校验值不对（%s），不用它" % got))
                bad += 1
                continue
            os.replace(tmp, dst)
            say("✓ %s 下载好了，校验通过" % label)
    if bad:
        die("有 %d 个文件没下载好" % bad)


# ---------------------------------------------------------------- 入口
def main(argv):
    global GUI, DEV
    if len(argv) < 2 or argv[1] not in ("backup", "restore", "check", "devices", "fetch"):
        say(__doc__)
        sys.exit(1)
    args = argv[2:]

    def take(name):
        """取出 "--名字 值"：没写返回 None，写了但没给值返回空字符串"""
        if name not in args:
            return None
        i = args.index(name)
        v = args[i + 1] if i + 1 < len(args) else ""
        del args[i:i + 2]
        return v
    want_dev = take("--device")
    flags = [a for a in args if a.startswith("--")]
    pos = [a for a in args if not a.startswith("--")]
    GUI = "--gui" in flags
    if want_dev == "":
        die("--device 后面要写设备 ID（python3 dockyard.py devices 查看）")
    for f in flags:
        if f not in ("--brom", "--no-userdata", "--dry-run", "--gui"):
            die("不认识的选项：" + f)
    mode = "brom" if "--brom" in flags else "direct"
    want_userdata = "--no-userdata" not in flags
    cmd = argv[1]
    if cmd == "devices":
        list_devices()
    elif cmd == "fetch":
        fetch([pick_device(want_dev)] if want_dev else list(load_devices().values()))
    elif cmd == "check":
        if not pos:
            die("要指定备份目录")
        check(pos[0], final=True)
    elif cmd == "backup":
        DEV = pick_device(want_dev)
        keep_awake()
        backup(mode, want_userdata)
    else:
        if not pos:
            die("要指定备份目录")
        if "--dry-run" not in flags:
            keep_awake()
        restore(pos[0], mode, want_userdata, "--dry-run" in flags, want_dev)


if __name__ == "__main__":
    try:
        main(sys.argv)
    except KeyboardInterrupt:
        _cleanup()
        if GUI:
            try:
                emit("result", ok=False, msg="已取消", cancelled=True)
            except Exception:
                pass
        else:
            say("\n已中止。")
        sys.exit(130)
