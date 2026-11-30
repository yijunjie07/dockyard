#!/usr/bin/env python3
"""造一台假 F50：分区名和顺序照真机（/dev/block/by-name），大小缩成 1~4 MiB 方便测试"""
import json, os, sys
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
print(dev, len(layout), "partitions")
