#!/usr/bin/env python3
"""从假设备造一个“别的工具做的”备份 zip，格式照 UFI-TOOLS（也就是新版 spd_dump 读出来的样子）：
一个 backup_1234/ 文件夹，每个分区一个 分区名.bin；名字带 nv1 的是 nv2 从第 512 字节起；开头是 DHTB 的截到镜像长度；
不含 blackbox、cache、userdata。
用法：python3 mkzip.py 设备目录 输出.zip [--drop 分区] [--extra 分区] [--with-userdata]"""
import json, os, struct, sys, zipfile

dev, out, opts = sys.argv[1], sys.argv[2], sys.argv[3:]
drop = {opts[i + 1] for i, a in enumerate(opts) if a == "--drop"}
extra = [opts[i + 1] for i, a in enumerate(opts) if a == "--extra"]
layout = json.load(open(os.path.join(dev, "layout.json")))


def data_of(n):
    src, start = n, 0
    if "nv1" in n:
        src, start = n[::-1].replace("1", "2", 1)[::-1], 512
    b = open(os.path.join(dev, src + ".img"), "rb").read()[start:]
    if b[:4] == b"DHTB":
        b = b[:0x200 + struct.unpack("<I", b[48:52])[0]]
    return b


names = ["splloader"] + [n for n, _ in layout if not n.startswith(("blackbox", "cache", "userdata"))]
if "--with-userdata" in opts:
    names.append("userdata")
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as z:
    for n in names:
        if n not in drop:
            z.writestr("backup_1234/%s.bin" % n, data_of(n))
    for n in extra:
        z.writestr("backup_1234/%s.bin" % n, os.urandom(4096))
print(out)
