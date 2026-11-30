#!/usr/bin/env python3
"""测试用的假 spd_dump：按 TomKing062/spreadtrum_flash d24c21a 的行为模拟 F50 的 FDL2 会话。
设备状态在 $FAKE_DEV 目录：layout.json（[[名字, MiB], ...] 按 GPT 顺序）+ 每个分区一个 <名字>.img
环境变量：
  FAKE_FAIL=N        前 N 次连接失败（计数存在 $FAKE_DEV/.fails）
  FAKE_PAIRED=1      写 X_a 时 X_b 也被写成同样内容（博客里 F50 的现象）
  FAKE_BADWRITE=名字  这个分区写入后内容是坏的（模拟写入失败）
  FAKE_NEW=1         模拟新版 spd_dump（2026）：读出的文件不带 .bin；开头是 DHTB 的分区截到镜像长度；
                     r all 往工作目录写 partition.xml；partition_list 多写 sprdpart；帮助里有 g_w_force；
                     短接模式（exec_addr）默认打开 w_force：写 A/B 分区时记到 $FAKE_DEV/.wforce
"""
import json, os, struct, sys, time

DEV = os.environ["FAKE_DEV"]
out = sys.stderr
def log(s): out.write(s); out.flush()

layout = json.load(open(os.path.join(DEV, "layout.json")))
sizes = {n: m * 1048576 for n, m in layout}
sizes["splloader"] = 256 * 1024
def pf(n): return os.path.join(DEV, n + ".img")

args = sys.argv[1:]
NEW = bool(os.environ.get("FAKE_NEW"))
if args and ("help" in args[0] or args[0] in ("-h", "-?")):
    log("Usage\n\tspd_dump [OPTIONS] [COMMANDS] [EXIT COMMANDS]\n\tskip_confirm {0,1}\n")
    if NEW:
        log("\tg_w_force {0,1,2}\n")
    sys.exit(0)
w_force = 1 if NEW and "exec_addr" in args else 0
log("spd_dump fake\n")
if "--kickto" in args: log("Waiting for boot_diag/cali_diag/dl_diag connection (300s)\n")
else: log("Waiting for dl_diag connection (300s)\n")
cnt = os.path.join(DEV, ".fails")
fails = int(open(cnt).read()) if os.path.exists(cnt) else 0
if fails < int(os.environ.get("FAKE_FAIL", "0")):
    open(cnt, "w").write(str(fails + 1))
    time.sleep(0.2); log("Error writing to serial port\n"); sys.exit(1)
if "exec_addr" in args:
    for i, a in enumerate(args):
        if a == "fdl" and not os.path.exists(args[i + 1]): log("fopen failed\n"); sys.exit(1)
    if not os.path.exists("custom_exec_no_verify_65012f48.bin"): log("no exec file\n"); sys.exit(1)
time.sleep(0.2)
if os.environ.get("FAKE_STUCK"):
    log("FDL1 >"); sys.stdin.readline(); sys.exit(1)
log("FDL1 connected\nFDL2 connected\n")
savepath = ""

def my_path(fn):
    return os.path.join(savepath, os.path.basename(fn)) if savepath else fn

def out_name(n):
    """r / r all 存的文件名：旧版 分区名.bin，新版不带 .bin"""
    return n if NEW else n + ".bin"

def confirm(name):
    log('Answer "y" to confirm the "%s" command: ' % name)
    line = sys.stdin.readline()
    return line.strip().lower().startswith("y")

def dump(name, start, length, fn):
    if os.environ.get("FAKE_SLOW"): time.sleep(float(os.environ["FAKE_SLOW"]))
    if name == "super": dump("metadata", 0, sizes["metadata"], out_name("metadata"))
    elif name.startswith("userdata"):
        if not confirm("read userdata"): return
    elif "nv1" in name:
        name = name[::-1].replace("1", "2", 1)[::-1]; start = 512
        if length > 512: length -= 512
    with open(pf(name), "rb") as f:
        f.seek(start); data = f.read(length)
    if NEW and start == 0 and data[:4] == b"DHTB":
        data = data[:0x200 + struct.unpack("<I", data[48:52])[0]]
        log("chsize bsp image: 0x%x\n" % len(data))
    open(my_path(fn), "wb").write(data)
    log("\nRead Part Done: %s+0x%x, target: 0x%x, read: 0x%x\n" % (name, start, length, len(data)))

def write(name, fn):
    if os.environ.get("FAKE_SLOW"): time.sleep(float(os.environ["FAKE_SLOW"]))
    data = open(fn, "rb").read()
    log("file size : 0x%x\n" % len(data))
    if "runtimenv" in name:
        open(pf(name), "wb").write(b"\xff" * sizes[name]); log("Erase Part Done: %s\n" % name); return
    if name == "calinv": return
    if "fixnv1" in name:   # NV 写入：头 512 字节保留，内容写进 nv1 和 nv2
        for n in (name, name[::-1].replace("1", "2", 1)[::-1]):
            b = bytearray(open(pf(n), "rb").read()); b[512:512 + len(data)] = data
            open(pf(n), "wb").write(bytes(b))
        log("Write NV_Part Done: %s\n" % name); return
    if len(data) > sizes[name]: log("file too big, failed\n"); return
    if w_force and name.endswith(("_a", "_b")):
        open(os.path.join(DEV, ".wforce"), "a").write(name + "\n")
    b = bytearray(open(pf(name), "rb").read()); b[:len(data)] = data
    if os.environ.get("FAKE_BADWRITE") == name: b[0] ^= 0xFF
    open(pf(name), "wb").write(bytes(b))
    pair = os.environ.get("FAKE_PAIRED")
    if pair in ("1", "2") and name.endswith("_a") and (name[:-2] + "_b") in sizes:
        open(pf(name[:-2] + "_b"), "wb").write(bytes(b))
    if pair == "2" and name.endswith("_b") and (name[:-2] + "_a") in sizes:
        open(pf(name[:-2] + "_a"), "wb").write(bytes(b))
    log("Write Part Done: %s\n" % name)

while True:
    log("FDL2 >")
    line = sys.stdin.readline()
    if not line: sys.exit(3)        # 真的 spd_dump 这里会死循环；测试里直接退出
    w = line.split()
    if not w: continue
    c = w[0]
    if c == "path": savepath = w[1]; log("save dir is %s\n" % savepath)
    elif c == "partition_list":
        log("  0 %36s     256KB\n" % "splloader")
        for i, (n, m) in enumerate(layout):
            log("%3d %36s %7dMB\n" % (i + 1, n, m))
        if NEW: open(my_path("sprdpart"), "wb").write(b"\0" * 16)
        with open(my_path(w[1]), "w") as fo:
            fo.write("<Partitions>\n")
            for i, (n, m) in enumerate(layout):
                fo.write('    <Partition id="%s" size="%s"/>\n' % (n, "0xffffffff" if i == len(layout) - 1 else m))
            fo.write("</Partitions>")
    elif c == "r":
        n = w[1]
        if n == "all":
            if NEW: open("partition.xml", "w").write("<Partitions/>\n")      # 新版：写到工作目录
            dump("splloader", 0, sizes["splloader"], out_name("splloader"))
            for p, _ in layout:
                if p.startswith(("blackbox", "cache", "userdata")): continue
                if p == os.environ.get("FAKE_UNREADABLE"): log("unexpected response (0x0001)\n"); continue
                dump(p, 0, sizes[p], out_name(p))
        elif n not in sizes: log("part not exist\n")
        else: dump(n, 0, sizes[n], out_name(n))
    elif c == "read_part": dump(w[1], int(w[2]), int(w[3]), w[4])
    elif c == "w":
        if w[1] not in sizes: log("part not exist\n")
        else: write(w[1], w[2])
    elif c == "reset": log("reset\n"); sys.exit(0)
    elif c == "skip_confirm": pass
    elif c == "g_w_force" and NEW: w_force = int(w[1])
    else: log("unknown command\n")
