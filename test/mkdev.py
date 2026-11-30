#!/usr/bin/env python3
"""造一台假 F50：分区名和顺序照真机（/dev/block/by-name），大小缩成 1~4 MiB 方便测试。
misc 和 boot 照真机的格式：misc 是 AOSP 布局（当前槽 _a、没有未完成的更新），boot 是 v4 镜像头（13.0.0，补丁 2025-01）；
fixnv 是真实的 NV 条目格式（nv1、nv2 一样）；splloader、uboot、sml、trustos、teecfg 开头是展锐签名头 DHTB（镜像 64 KiB，后面是填充）"""
import json, os, struct, sys
dev = sys.argv[1]
os.makedirs(dev, exist_ok=True)
names = ("prodnv miscdata misc trustos_a trustos_b sml_a sml_b uboot_a uboot_b uboot_log logo_a logo_b "
         "fbootlogo nr_fixnv1_a nr_fixnv1_b nr_fixnv2_a nr_fixnv2_b nr_runtimenv1 nr_runtimenv2 persist ztecfg "
         "ztepersist nr_modem_a nr_modem_b nr_deltanv_a nr_deltanv_b nr_phy_a nr_phy_b pm_sys_a pm_sys_b ch_sys_a "
         "ch_sys_b teecfg_a teecfg_b hypervsior_a hypervsior_b boot_a boot_b vendor_boot_a vendor_boot_b "
         "init_boot_a init_boot_b dtb_a dtb_b dtbo_a dtbo_b super cache blackbox vbmeta_a vbmeta_b metadata "
         "sysdumpdb fulldumpdb vbmeta_system_a vbmeta_system_b vbmeta_vendor_a vbmeta_vendor_b "
         "vbmeta_system_ext_a vbmeta_system_ext_b vbmeta_product_a vbmeta_product_b vbmeta_odm_a vbmeta_odm_b "
         "avbmeta_rs_a avbmeta_rs_b common_rs1_a common_rs1_b common_rs2_a common_rs2_b ise_a ise_b isedata "
         "calinv userdata").split()
layout = [[n, 4 if n in ("super", "userdata") else 1] for n in names]
json.dump(layout, open(os.path.join(dev, "layout.json"), "w"))
for i, (n, m) in enumerate(layout):
    open(os.path.join(dev, n + ".img"), "wb").write(os.urandom(m * 1048576))
open(os.path.join(dev, "splloader.img"), "wb").write(os.urandom(256 * 1024))
misc = bytearray(1048576)
misc[0x800:0x802] = b"_a"
misc[0x804:0x808] = b"BCAB"
misc[0x8000] = 2
misc[0x8001:0x8005] = struct.pack("<I", 0x56740AB0)
open(os.path.join(dev, "misc.img"), "wb").write(bytes(misc))
for n in ("boot_a", "boot_b"):
    b = bytearray(open(os.path.join(dev, n + ".img"), "rb").read())
    b[0:8] = b"ANDROID!"
    b[16:20] = struct.pack("<I", (13 << 25) | ((2025 - 2000) << 4) | 1)
    b[40:44] = struct.pack("<I", 4)
    open(os.path.join(dev, n + ".img"), "wb").write(bytes(b))
for n in ("splloader", "uboot_a", "uboot_b", "sml_a", "sml_b", "trustos_a", "trustos_b", "teecfg_a", "teecfg_b"):
    p = os.path.join(dev, n + ".img")
    b = bytearray(open(p, "rb").read())
    b[0:4] = b"DHTB"
    b[48:52] = struct.pack("<I", 64 * 1024)
    open(p, "wb").write(bytes(b))
for slot in ("_a", "_b"):
    body = bytearray(b"\0\0\0\0")
    for k in range(30):
        data = os.urandom(8 + k * 5)
        body += struct.pack("<HH", k + 1, len(data)) + data
        while len(body) % 4:
            body += b"\0"
    body += b"\xff\xff" + b"\0" * 6
    img = os.urandom(512) + bytes(body)
    img += b"\xff" * (1048576 - len(img))
    for n in ("nr_fixnv1" + slot, "nr_fixnv2" + slot):
        open(os.path.join(dev, n + ".img"), "wb").write(img)
print(dev, len(layout), "partitions")
