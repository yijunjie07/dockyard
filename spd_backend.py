# -*- coding: utf-8 -*-
"""spd_dump 后端：dockyard.py 和展锐下载模式之间唯一的接口。

dockyard.py 只通过 SpdBackend 的这几个动作读写设备：start（连接）、partition_table、read_all、
read_userdata、read、read_range、write、reset、kill。以后支持别的芯片（比如高通用 edl），
再写一个提供同样动作的后端，备份、比对、核对、写前检查这些安全逻辑不用改。

同时兼容 spd_dump 的两个版本（详见 知识库/10-spd_dump升级评估.md）：
  旧版 d24c21a（2025-08，默认）：读出的文件叫 分区名.bin，签名镜像读整个分区。
  新版（2026）：文件名不带 .bin；开头是 DHTB（展锐签名头）的分区自动截到镜像真实长度；
               r all 往工作目录写 partition.xml，partition_list 多写一个 sprdpart；
               短接模式（exec_addr）会自动打开 g_w_force——写 A/B 分区时临时改写分区表，
               这里一律关掉；NV 文件结构坏了会截断照写，这里写之前先检查。
不管哪个版本，读出来的文件都统一成 分区名.bin。

只依赖 macOS 自带的 python3（3.9）。
"""
import os
import re
import shutil
import struct
import subprocess
import tempfile
import threading
import time

PROMPT = b"FDL2 >"
CONFIRM = b'to confirm the "'
ERROR_RE = re.compile(r"(failed|timeout reached|unexpected|part not exist|blacklist|broken NV|"
                      r"Partition table not available|FDL NOT READY|incompatible)", re.I)
SIGNED = b"DHTB"           # 展锐签名镜像（splloader、uboot、sml、trustos、teecfg）的文件头
NV_MAGIC = 0x4E56          # NV 文件可能带的 0x200 字节头


class SpdError(Exception):
    pass


# ---------------------------------------------------------------- 清理
_live = set()              # 正在跑的 spd_dump：不管怎么退出都要关掉，否则它读到标准输入结束会空转占满一个 CPU 核
_tmpdirs = []              # 短路径链接、工作目录


def cleanup():
    for b in list(_live):
        b.kill()
    for d in _tmpdirs:
        shutil.rmtree(d, ignore_errors=True)
    del _tmpdirs[:]


def _mkdtemp(prefix):
    base = tempfile.mkdtemp(prefix=prefix)
    if re.search(r"\s", base) or len(base) > 200:
        shutil.rmtree(base, ignore_errors=True)
        base = tempfile.mkdtemp(prefix=prefix, dir="/tmp")
    _tmpdirs.append(base)
    return base


def short_path(real):
    """给 spd_dump 用的路径。它的命令按空格分词、每个参数最长 383 字节，移动硬盘的路径常带空格、
    中文一个字又占 3 字节，所以在临时目录里建一个没有空格的短符号链接，指向真正的目录"""
    link = os.path.join(_mkdtemp("dy"), "d")
    os.symlink(os.path.abspath(real), link)
    return link


# ---------------------------------------------------------------- 文件内容判断（dockyard.py 也用）
def is_signed_image(path):
    try:
        with open(path, "rb") as f:
            return f.read(4) == SIGNED
    except OSError:
        return False


def nv_problem(path):
    """按 spd_dump 写 NV 时的解析方式检查 NV 文件：一条条“编号 + 长度 + 内容”，4 字节对齐，0xffff 结束。
    没问题返回 None；有问题返回说明（这时不能写：新版会截断照写，旧版解析不查边界）"""
    with open(path, "rb") as f:
        mem = f.read()
    pos = 0x200 if len(mem) >= 4 and struct.unpack("<I", mem[:4])[0] == NV_MAGIC else 0
    pos += 4
    count = 0
    while True:
        if pos + 4 > len(mem):
            return "读到文件末尾也没找到结束标记"
        typ, length = struct.unpack("<HH", mem[pos:pos + 4])
        if length == 0:
            return "第 %d 条（编号 %#x）长度是 0" % (count + 1, typ)
        if pos + 4 + length > len(mem):
            return "第 %d 条（编号 %#x）超出了文件" % (count + 1, typ)
        pos = (pos + 4 + length + 3) & ~3
        count += 1
        if pos + 2 <= len(mem) and struct.unpack("<H", mem[pos:pos + 2])[0] == 0xFFFF:
            return None


def writes_as_nv(name):
    """spd_dump 对这些分区走 NV 专用写法（解析条目、重算校验值），其余分区原样写"""
    return "fixnv1" in name or "downloadnv" in name


_features = {}


def features(spd):
    """看 spd_dump 的帮助认出版本差异：新版帮助里有 g_w_force"""
    if spd not in _features:
        try:
            r = subprocess.run([spd, "--help"], capture_output=True, timeout=15, stdin=subprocess.DEVNULL)
            text = (r.stdout + r.stderr).decode("utf-8", "replace")
        except (OSError, subprocess.TimeoutExpired):
            text = ""
        _features[spd] = {"w_force": "g_w_force" in text}
    return _features[spd]


# ---------------------------------------------------------------- 会话
class SpdBackend:
    """一个 spd_dump 交互会话。命令发出去之后，等下一个 "FDL2 >" 出现就算这条做完了。
    下载模式下 FDL2 只能连一次，所以一次备份/还原的所有命令都在同一个会话里发"""

    KEEP = 1 << 20   # 只留最近 1 MiB 输出在内存里，完整的在日志文件
    name = "spd_dump"

    def __init__(self, spd, args, cwd_files, log_path, on_output=None):
        self.spd, self.args, self.cwd_files = spd, args, cwd_files
        self.log = open(log_path, "ab")
        self.on_output = on_output
        self.buf = bytearray()
        self.total = 0           # 从开始到现在一共收到多少字节（buf 是它的末尾）
        self.prompts = 0
        self.confirms = 0
        self.lock = threading.Condition()
        self.proc = None
        self.stuck = False
        self._path = None        # 当前设置的保存目录（真实路径）
        self._links = {}         # 真实目录 → 短路径

    # ---- 连接
    def start(self):
        """启动 spd_dump 等设备进下载模式；连不上抛 SpdError。连上后统一设置：写入不问确认、关掉强制写入"""
        # 工作目录用临时目录：新版 r all 会往这里写 partition.xml，不能写进 App 包；
        # 短接模式有的文件 spd_dump 按名字从当前目录找，所以复制进来
        cwd = _mkdtemp("dycwd")
        for f in self.cwd_files:
            shutil.copy2(f, cwd)
        self.proc = subprocess.Popen([self.spd] + self.args, cwd=cwd, stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=0)
        _live.add(self)
        threading.Thread(target=self._reader, daemon=True).start()
        # --wait 300：等设备插上最多 5 分钟，再给加载 FDL 留一分钟
        if not self._wait_prompt(1, 400):
            out = self.tail()
            self.kill()
            raise SpdError("没有连上下载模式。\n--- spd_dump 最后的输出 ---\n" + out)
        self.cmd("skip_confirm 1", soft=True)
        if features(self.spd)["w_force"]:
            self.cmd("g_w_force 0", soft=True)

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
            if self.on_output:
                self.on_output(b)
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

    def _since(self, start):
        first = self.total - len(self.buf)
        return bytes(self.buf[max(0, start - first):]).decode("utf-8", "replace")

    def _wait_prompt(self, target, timeout):
        end = time.time() + timeout
        with self.lock:
            while self.prompts < target:
                if self.stuck:
                    return False
                if self.proc.poll() is not None and self.prompts < target:
                    self.lock.wait(0.3)        # 进程已经退出；把管道里剩下的读完再判断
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
        """发一条命令，等它做完。confirm=True：遇到 y/n 确认自动答 y（读 userdata 会问）。
        soft=True：输出里有报错也不中止（r all 读不了某个分区时继续读别的，事后按文件核对）"""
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
            out = self._since(start)
        if ERROR_RE.search(out) and not soft:
            raise SpdError("命令出错：%s\n%s" % (line, out[-1500:]))
        return out

    # ---- 路径和文件名
    def _short(self, real):
        real = os.path.abspath(real)
        if real not in self._links:
            self._links[real] = short_path(real)
        return self._links[real]

    def _cd(self, real):
        """设置保存目录：之后读出的文件都只取文件名、放进这个目录"""
        if self._path != os.path.abspath(real):
            self.cmd("path " + self._short(real))
            self._path = os.path.abspath(real)

    @staticmethod
    def _bin(folder, names=None):
        """新版读出的文件不带 .bin：统一改成 分区名.bin。names=None：目录里所有没有扩展名的文件"""
        if names is None:
            names = [n for n in os.listdir(folder) if "." not in n]
        for n in names:
            src = os.path.join(folder, n)
            if os.path.isfile(src):              # 刚读出来的，覆盖同名的旧 .bin（比如读 super 时顺带读出的 metadata）
                os.replace(src, os.path.join(folder, n + ".bin"))

    # ---- 对外的动作
    def partition_table(self, folder):
        """读分区表：在 folder 里写 partition.xml，返回 spd_dump 打印的分区列表（每行“序号 名字 大小MB”）"""
        self._cd(folder)
        out = self.cmd("partition_list partition.xml", timeout=120)
        extra = os.path.join(folder, "sprdpart")       # 新版顺带写的，用不上
        if os.path.exists(extra):
            os.remove(extra)
        return out

    def read_all(self, folder):
        """读全部分区（不含 blackbox、cache、userdata）。个别分区读不了也读完别的，事后由调用方按文件核对"""
        self._cd(folder)
        self.cmd("r all", soft=True)
        self._bin(folder)

    def read_userdata(self, folder):
        self._cd(folder)
        self.cmd("r userdata", confirm=True, timeout=6 * 3600)
        self._bin(folder, ["userdata"])

    def read(self, name, folder, timeout=7200):
        """读一个分区，返回 folder/名字.bin（读 super 时 spd_dump 顺带读出 metadata）"""
        self._cd(folder)
        self.cmd("r " + name, timeout=timeout)
        self._bin(folder, [name, "metadata"] if name == "super" else [name])
        return os.path.join(folder, name + ".bin")

    def read_range(self, name, offset, size, folder, filename):
        """读分区的一段，存成 folder/filename"""
        self._cd(folder)
        self.cmd("read_part %s %d %d %s" % (name, offset, size, filename), confirm=name.startswith("userdata"))
        return os.path.join(folder, filename)

    def write(self, name, path, timeout=6 * 3600):
        """把文件写进分区。走 NV 写法的分区先检查文件结构，有问题就不写"""
        if writes_as_nv(name):
            problem = nv_problem(path)
            if problem:
                raise SpdError("%s 的 NV 文件结构有问题（%s），不写：写进去会是一份缺条目的 NV。" % (name, problem))
        self.cmd("w %s %s" % (name, os.path.join(self._short(os.path.dirname(path)), os.path.basename(path))),
                 timeout=timeout)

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
        _live.discard(self)
        if self.proc and self.proc.poll() is None:
            self.proc.kill()
            try:
                self.proc.wait(timeout=5)
            except Exception:
                pass
        try:
            self.log.flush()
        except Exception:
            pass
