#!/bin/bash
# 在假设备（照 F50 的分区造的）上把 dockyard.py 的备份/还原全部场景跑一遍。不碰真设备，也不碰本目录里的 vendor/、备份。
# 用法：bash test/run_all.sh
S=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/dockyardtest.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p $T/tool && cp -R $S/dockyard.py $S/spd_backend.py $S/devices $T/tool/
TOOL=$T/tool/dockyard.py
python3 -I $S/test/mkdev.py $T/dev >/dev/null
printf '#!/bin/sh\nexec python3 -I %s/test/fake_spd_dump.py "$@"\n' "$S" > $T/spd; chmod +x $T/spd
export DOCKYARD_SPD=$T/spd DOCKYARD_BACKUPS=$T/backups DOCKYARD_MIN_FREE_GIB=0 FAKE_DEV=$T/dev
export DOCKYARD_CONFIG=$T/config.json DOCKYARD_LOGS=$T/logs   # 不碰真实的设置和日志目录
unset FAKE_FAIL FAKE_PAIRED FAKE_BADWRITE FAKE_STUCK FAKE_UNREADABLE
TO=""; command -v timeout >/dev/null && TO="timeout 120"; command -v gtimeout >/dev/null && TO="gtimeout 120"
pass=0; fail=0
n() { tr -d ' '; }
ok() { if [ "$1" = "$2" ]; then pass=$((pass+1)); echo "  PASS $3"; else fail=$((fail+1)); echo "  FAIL $3 (got '$1' want '$2')"; fi; }
corrupt() { python3 -I -c 'import os,sys
for n in sys.argv[2:]:
    p=os.path.join(sys.argv[1],n+".img"); b=bytearray(open(p,"rb").read()); b[4096:4106]=os.urandom(10); open(p,"wb").write(bytes(b))' $T/dev "$@"; }
devdiff() { python3 -I - "$B" $T/dev <<'PY'
import os,sys
b,d=sys.argv[1],sys.argv[2]; bad=[]
for f in sorted(os.listdir(b+"/img")):
    n=f[:-4]
    if n in ("calinv","nr_runtimenv1","nr_runtimenv2"): continue
    data=open(b+"/img/"+f,"rb").read()
    src=open(d+"/"+(n[::-1].replace("1","2",1)[::-1] if "nv1" in n else n)+".img","rb").read()
    if "nv1" in n: src=src[512:]
    if data!=src: bad.append(n)
print(" ".join(bad))
PY
}
run() { local input=$1; shift; printf "$input" | $TO python3 $TOOL "$@" > $T/last.out 2>&1; echo $?; }

echo "1 备份（前两次连不上）"
rc=$(FAKE_FAIL=2 run '\n\n\n\n\n\n' backup); ok $rc 0 "备份成功"
B=$(ls -d $T/backups/zte-f50/*/ | head -1); B=${B%/}
ok "$([ -s $B/spd_dump.log ] && echo 有 || echo 没有)" 有 "成功的备份：连接日志在备份目录里"
ok "$(devdiff)" "" "备份和设备逐字节一致"
ok "$(grep -c '次尝试' $T/last.out)" 2 "重试了两次"
echo "2 check 子命令"; rc=$(run '' check "$B"); ok $rc 0 "备份文件校验"
echo "3 备份文件坏了要被发现"; cp $B/img/boot_a.bin $T/k; printf 'x' | dd of=$B/img/boot_a.bin bs=1 seek=5 conv=notrunc 2>/dev/null
rc=$(run '还原\n\n' restore "$B"); ok $rc 1 "拒绝用坏备份"; cp $T/k $B/img/boot_a.bin
echo "4 没变化"; rc=$(run '还原\n\n' restore "$B" --no-userdata); ok $rc 0 "还原"; ok "$(grep -o '写入 0 个' $T/last.out)" "写入 0 个" "什么都不写"
echo "5 修复"; corrupt boot_a misc splloader super uboot_b userdata nr_fixnv2_a
rc=$(run '还原\n\n' restore "$B"); ok $rc 0 "还原"; ok "$(devdiff)" "" "设备恢复到备份"
echo "6 单向成对写入"; corrupt boot_a boot_b; rc=$(FAKE_PAIRED=1 run '还原\n\n' restore "$B" --no-userdata); ok $rc 0 "还原"; ok "$(devdiff)" "" "A、B 都对"
echo "7 双向成对写入（备份里 A≠B）"; corrupt boot_a; rc=$(FAKE_PAIRED=2 run '还原\n\n' restore "$B" --no-userdata); ok $rc 2 "报告不一致"
ok "$(devdiff)" "boot_b" "只有 B 槽不同，A 槽正确"; ok "$(grep -c '都是 B 槽' $T/last.out)" 1 "提示是 B 槽"
rc=$(run '还原\n\n' restore "$B" --no-userdata); ok "$(devdiff)" "" "不成对时再刷一次全好"
echo "8 不是同一台"; cp $T/dev/prodnv.img $T/p; corrupt prodnv boot_a
rc=$(run '还原\n\nno\n' restore "$B" --no-userdata); ok $rc 1 "取消"; ok "$(devdiff)" "boot_a prodnv" "什么都没写"
rc=$(run '还原\n\n继续\n' restore "$B" --no-userdata); ok $rc 0 "确认后继续"; ok "$(devdiff)" "" "写回"
echo "9 分区表不同"; cp $T/dev/layout.json $T/l; python3 -c 'import json,sys;l=json.load(open(sys.argv[1]));l[3][1]=2;json.dump(l,open(sys.argv[1],"w"))' $T/dev/layout.json
corrupt boot_a; rc=$(run '还原\n\n' restore "$B" --no-userdata); ok $rc 1 "停止"; ok "$(devdiff)" "boot_a" "什么都没写"; cp $T/l $T/dev/layout.json
echo "10 写入总失败"; rc=$(FAKE_BADWRITE=boot_a run '还原\n\n' restore "$B" --no-userdata); ok $rc 2 "报告失败"
rc=$(run '还原\n\n' restore "$B" --no-userdata); ok $rc 0 "正常后再刷成功"
echo "11 没输入 还原 两字"; corrupt boot_a; rc=$(run '好\n' restore "$B"); ok $rc 1 "取消"; ok "$(devdiff)" "boot_a" "没写"
echo "12 短接模式缺文件 / 有文件"; rc=$(run '\n' backup --brom --no-userdata); ok $rc 1 "缺 vendor 文件时拒绝"
mkdir -p $T/tool/vendor/zte-f50; for f in fdl1-dl.bin fdl2-dl.bin custom_exec_no_verify_65012f48.bin; do echo x > $T/tool/vendor/zte-f50/$f; done
rc=$(run '\n' backup --brom --no-userdata); ok $rc 0 "短接模式备份"; rm -rf $T/tool/vendor
echo "13 连不上时按 q 退出，不留空目录"; n0=$(ls $T/backups/zte-f50 | wc -l | n); rc=$(FAKE_FAIL=99 run '\nq\n' backup --no-userdata); rm -f $T/dev/.fails; ok $rc 1 "退出"; ok "$(ls $T/backups/zte-f50 | wc -l | n)" "$n0" "没有多出目录"
L=$(grep -o '连接日志：.*' $T/last.out | head -1 | sed 's/^连接日志：//')
ok "$([ -n "$L" ] && [ -s "$L" ] && echo 留着 || echo 没了)" 留着 "连不上时连接日志留下来了，提示里写了位置"
echo "14 没给备份目录"; rc=$(run '' restore --no-userdata); ok $rc 1 "要指定备份目录"
echo "15 卡在 FDL1"; t0=$(date +%s); rc=$(FAKE_STUCK=1 run '\nq\n' backup --no-userdata); ok $rc 1 "退出"; ok $(( $(date +%s) - t0 < 20 )) 1 "很快判定失败，不白等"
echo "16 有分区读不了"; rc=$(FAKE_UNREADABLE=isedata run '\n' backup --no-userdata); ok $rc 1 "标为未完成"
D=$(ls -dt $T/backups/zte-f50/*/ | head -1); ok "$(grep -c isedata $D/INCOMPLETE.txt)" 1 "列出缺的 isedata"; ok "$(ls $D/img | wc -l | n)" 72 "其他分区都留着"; ok "$(ls $D | grep -c backup.json)" 0 "不算完整备份"
echo "17 设备配置"
python3 $TOOL devices > $T/last.out 2>&1; ok "$(grep -c '^zte-f50 ' $T/last.out)" 1 "devices 列出 zte-f50"
ok "$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["device"])' $B/backup.json)" zte-f50 "backup.json 记下是哪种设备"
rc=$(run '\n' backup --device nope --no-userdata); ok $rc 1 "不认识的设备"
rc=$(run '还原\n\n' restore "$B" --device other --no-userdata); ok $rc 1 "备份和 --device 对不上时拒绝"
echo "18 多种设备"
prof() { python3 -I - "$T" "$1" <<'PY2'
import hashlib, json, os, sys
T, kind = sys.argv[1], sys.argv[2]
d = json.load(open(T + "/tool/devices/zte-f50.json"))
d["id"], d["name"], d["short_name"] = "test-dev", "Test Device", "TD"
del d["connect"]["brom"]
if kind != "direct-only":
    os.makedirs(T + "/src", exist_ok=True)
    open(T + "/src/a.bin", "wb").write(b"hello")
    good = hashlib.sha256(b"hello").hexdigest()
    d["connect"]["brom"] = {"args": ["--wait", "1", "exec"],
                            "files": [{"name": "a.bin", "url": "file://" + T + "/src/a.bin",
                                       "sha256": good if kind == "good" else "0" * 64}]}
json.dump(d, open(T + "/tool/devices/test-dev.json", "w"))
PY2
}
prof direct-only
rc=$(run '\n' backup --no-userdata); ok $rc 1 "多种设备时没写 --device 拒绝"
rc=$(run '\n' backup --device test-dev --no-userdata); ok $rc 0 "--device 选另一种设备"
ok "$(ls $T/backups/test-dev | wc -l | n)" 1 "备份放在这种设备自己的目录"
ok "$(grep -c '连接 TD' $T/last.out)" 1 "提示里用这种设备的名字"
rc=$(run '\n' backup --device test-dev --brom --no-userdata); ok $rc 1 "设备不支持的连接方式"
echo "19 fetch 下载并校验"
prof good; rc=$(run '' fetch --device test-dev); ok $rc 0 "下载成功"
ok "$(cat $T/tool/vendor/test-dev/a.bin)" hello "文件到位"
rc=$(run '' fetch --device test-dev); ok "$(grep -c '已有' $T/last.out)" 1 "已经有的跳过"
prof bad; rc=$(run '' fetch --device test-dev); ok $rc 1 "校验值不对时报错"
ok "$(ls $T/tool/vendor/test-dev | grep -c tmp)" 0 "不留下载到一半的文件"
echo "20 备份位置"
rm -f $T/tool/devices/test-dev.json   # 18、19 加的第二种设备，这里不要
printf '{"backup_root": "%s"}' "$T/有 空格/备份" > $T/config.json
rc=$(run '\n' backup --no-userdata); ok $rc 0 "按 App 里选的位置备份（路径带空格、中文）"
S2=$(ls -d "$T/有 空格/备份/zte-f50/"*/ | head -1); S2=${S2%/}
ok "$(ls "$S2" | grep -c backup.json)" 1 "备份放进了设置里的位置"
corrupt boot_a; rc=$(run '还原\n\n' restore "$S2" --no-userdata); ok $rc 0 "从带空格的路径还原"
ok "$(grep -o '写入 1 个：boot_a' $T/last.out)" "写入 1 个：boot_a" "只写回改坏的 boot_a"
printf '{"backup_root": "/Volumes/DockyardNoSuchDisk/x"}' > $T/config.json
rc=$(run '\n' backup --no-userdata); ok $rc 1 "磁盘没连接时拒绝"
ok "$(grep -c '磁盘没有连接' $T/last.out)" 1 "提示磁盘没连接"
ok "$([ -e /Volumes/DockyardNoSuchDisk ] && echo 建了 || echo 没建)" 没建 "没往系统盘的 /Volumes 里写"
rm -f $T/config.json
fsck() { python3 - "$T" "$1" <<'PY2'
import sys
sys.path.insert(0, sys.argv[1] + "/tool")
import dockyard as d
d.volume_of = lambda p: ("/Volumes/USB", sys.argv[2])
try:
    d.check_target(sys.argv[1] + "/fs-test/x")
    print("ok")
except SystemExit:
    print("refused")
PY2
}
ok "$(fsck msdos | tail -1)" refused "FAT32 拒绝"
ok "$(fsck exfat | tail -1)" ok "exFAT 可以"
ok "$(python3 -c 'import sys;sys.path.insert(0,sys.argv[1]+"/tool");import dockyard as d;print(d.volume_of(sys.argv[1])[1])' "$T")" apfs "认出本机磁盘是 APFS"
echo "21 备份在不能写的位置也能还原"
mkdir -p $T/ro && cp -R "$S2" $T/ro/20990101-000000 && chmod -R a-w $T/ro
corrupt boot_a; rc=$(run '还原\n\n' restore $T/ro/20990101-000000 --no-userdata); ok $rc 0 "还原成功"
ok "$(ls $T/logs | grep -c '^restore-.*\.log$')" 1 "日志写到了别处"
ok "$(ls $T/logs | grep -c '^restore-report.json$')" 1 "还原报告也在那里"
chmod -R u+w $T/ro
echo "22 数据组：不还原 userdata 时 metadata 也不写"
rm -f $T/config.json
rc=$(run '\n' backup); ok $rc 0 "做一份新备份（含 userdata）"
B4=$(ls -dt $T/backups/zte-f50/*/ | head -1); B4=${B4%/}; BSAVE=$B; B=$B4
ok "$(python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["system"]; print(s["slot"], s["boot_patch"], s["pending_update"])' $B4/backup.json)" "_a 2025-01 False" "backup.json 记下槽位、boot 补丁、没有未完成的更新"
corrupt metadata boot_a
rc=$(run '还原\n\n' restore "$B4" --no-userdata); ok $rc 0 "不还原 userdata"
ok "$(devdiff)" "metadata" "boot_a 写回了，metadata 没动"
ok "$(grep -c 'metadata 也不还原' $T/last.out)" 1 "说明了原因"
rc=$(run '还原\n\n' restore "$B4"); ok $rc 0 "连 userdata 一起还原"; ok "$(devdiff)" "" "metadata 也写回了"
setmerge() { python3 -I -c 'import sys; p=sys.argv[1]+"/misc.img"; b=bytearray(open(p,"rb").read()); b[0x8005]=int(sys.argv[2]); open(p,"wb").write(bytes(b))' $T/dev "$1"; }
setboot() { python3 -I -c 'import struct,sys; p=sys.argv[1]+"/boot_a.img"; b=bytearray(open(p,"rb").read()); b[16:20]=struct.pack("<I",(13<<25)|((int(sys.argv[2])-2000)<<4)|int(sys.argv[3])); open(p,"wb").write(bytes(b))' $T/dev "$1" "$2"; }
echo "23 设备上有没完成的系统更新"
setmerge 3; corrupt boot_a
rc=$(run '还原\n\nno\n' restore "$B4" --no-userdata); ok $rc 1 "停下来问，回答 no 就停"
ok "$(devdiff)" "boot_a misc" "什么都没写"
rc=$(run '还原\n\n继续\n' restore "$B4" --no-userdata); ok $rc 0 "确认后继续"; ok "$(devdiff)" "" "写回了（misc 也回到没有更新的状态）"
echo "24 备份的系统比设备现在的旧"
setboot 2025 6
rc=$(run '还原\n\nno\n' restore "$B4" --no-userdata); ok $rc 1 "停下来问"
ok "$(grep -c '很可能解不开' $T/last.out)" 1 "说明不还原 userdata 时数据会解不开"
rc=$(run '还原\n\nno\n' restore "$B4"); ok $rc 1 "连 userdata 还原也问"
ok "$(grep -c '开机时可能提示清除数据' $T/last.out)" 1 "提示不一样"
rc=$(run '还原\n\n继续\n' restore "$B4" --no-userdata); ok $rc 0 "确认后继续"; ok "$(devdiff)" "" "boot 回到备份的版本"
echo "25 有没完成的系统更新也能备份，但会提醒"
setmerge 2; rc=$(run '\n' backup --no-userdata); ok $rc 0 "备份成功"
ok "$(grep -c '没完成的系统更新' $T/last.out)" 1 "提醒最好等更新完成再备份一次"
B5=$(ls -dt $T/backups/zte-f50/*/ | head -1)
ok "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]+"/backup.json"))["system"]["pending_update"])' $B5)" True "backup.json 记下了"
setmerge 0; B=$BSAVE
echo "26 新版 spd_dump（模拟）：文件名不带 .bin、签名镜像截短"
rc=$(FAKE_NEW=1 run '\n' backup --no-userdata); ok $rc 0 "新版也能备份"
BN=$(ls -dt $T/backups/zte-f50/*/ | head -1); BN=${BN%/}
ok "$(ls $BN/img | grep -c -v '\.bin$')" 0 "读出的文件统一成 .bin"
ok "$(python3 -I -c 'import os,sys; print(os.path.getsize(sys.argv[1]+"/img/uboot_a.bin") < 1048576)' $BN)" True "签名镜像被截短，备份照样算完整"
ok "$([ -e $BN/sprdpart ] && echo 有 || echo 没有)" 没有 "没留下 sprdpart"
ok "$(ls $T/tool | grep -c partition.xml)" 0 "没往程序目录里写 partition.xml"
rc=$(FAKE_NEW=1 run '还原\n\n' restore "$B4" --no-userdata); ok $rc 0 "新版还原旧备份"
ok "$(grep -o '写入 0 个' $T/last.out)" "写入 0 个" "签名镜像只比前面那段：一样，什么都没写"
corrupt uboot_a; rc=$(run '还原\n\n' restore "$BN" --no-userdata); ok $rc 0 "旧版还原新备份"
ok "$(grep -o '写入 1 个：uboot_a' $T/last.out)" "写入 1 个：uboot_a" "只写回改坏的 uboot_a"
echo "27 NV 文件结构坏了就不写"
mkdir -p $T/nvbad && cp -R "$BN" $T/nvbad/20990202-000000; NB=$T/nvbad/20990202-000000
python3 -I - "$NB" <<'PY2'
import hashlib, struct, sys
d = sys.argv[1]; f = d + "/img/nr_fixnv1_a.bin"
b = bytearray(open(f, "rb").read()); b[6:8] = struct.pack("<H", 0)      # 第一条的长度改成 0
open(f, "wb").write(bytes(b))
h = hashlib.sha256(bytes(b)).hexdigest()
out = ["%s  img/nr_fixnv1_a.bin" % h if l.endswith("img/nr_fixnv1_a.bin") else l for l in open(d + "/SHA256SUMS").read().splitlines()]
open(d + "/SHA256SUMS", "w").write("\n".join(out) + "\n")
PY2
corrupt nr_fixnv2_a
rc=$(run '还原\n\n' restore "$NB" --no-userdata); ok $rc 1 "停下来"
ok "$(grep -c 'NV 文件结构有问题' $T/last.out)" 1 "说明原因"
ok "$(python3 -I -c 'import sys; a=open(sys.argv[1]+"/nr_fixnv2_a.img","rb").read()[512:]; b=open(sys.argv[2]+"/img/nr_fixnv1_a.bin","rb").read(); print("没写" if a[:len(b)]!=b else "写了")' $T/dev $BN)" 没写 "设备上的 NV 没被动过"
rc=$(run '还原\n\n' restore "$BN" --no-userdata); ok $rc 0 "用好的备份还原就正常"
echo "28 短接模式下新版默认打开强制写入：Dockyard 要关掉"
mkdir -p $T/tool/vendor/zte-f50; for f in fdl1-dl.bin fdl2-dl.bin custom_exec_no_verify_65012f48.bin; do echo x > $T/tool/vendor/zte-f50/$f; done
rm -f $T/dev/.wforce; corrupt boot_a
rc=$(FAKE_NEW=1 run '还原\n\n' restore "$BN" --brom --no-userdata); ok $rc 0 "短接模式还原"
ok "$(grep -o '写入 1 个：boot_a' $T/last.out)" "写入 1 个：boot_a" "确实写了 A 槽分区"
ok "$([ -e $T/dev/.wforce ] && echo 用了 || echo 没用)" 没用 "没有用“改分区表”的强制写入"
# 对照：同样的写入如果不发 g_w_force 0，模拟的新版会用强制写入（证明上面这项测得到）
mkdir -p $T/ctl && echo x > $T/ctl/custom_exec_no_verify_65012f48.bin
ok "$(cd $T/ctl && printf 'g_w_force 1\nw boot_a %s\nreset\n' "$BN/img/boot_a.bin" | FAKE_NEW=1 python3 -I $S/test/fake_spd_dump.py exec_addr 0x1 exec >/dev/null 2>&1; [ -e $T/dev/.wforce ] && echo 用了 || echo 没用)" 用了 "对照组：不关就会用"
rm -f $T/dev/.wforce
rm -rf $T/tool/vendor
echo "29 连上后核对设备型号"
python3 -I - $T <<'PY2'
import json, sys
T = sys.argv[1]
d = json.load(open(T + "/tool/devices/zte-f50.json"))
d["id"], d["name"], d["short_name"] = "other-dev", "Other Device", "OD"
d["partitions"]["critical"] = d["partitions"]["critical"] + ["no_such_part"]
json.dump(d, open(T + "/tool/devices/other-dev.json", "w"))
PY2
rc=$(run '\n' backup --device other-dev --no-userdata); ok $rc 1 "缺分区就停"
ok "$(grep -c '配置对不上' $T/last.out)" 1 "提示可能选错了设备"
ok "$(ls $T/backups/other-dev 2>/dev/null | wc -l | n)" 0 "没留下备份"
rm -f $T/tool/devices/other-dev.json
echo "30 别的工具做的 zip 备份（格式照 UFI-TOOLS）"
python3 -I $S/test/mkzip.py $T/dev $T/ufi.zip >/dev/null
ok "$(python3 $TOOL inspect $T/ufi.zip | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d["device"], d["partitions"], d["has_userdata"], d["problem"])')" "zte-f50 73 False None" "认出是 F50 的备份，73 个分区"
rc=$(run '' check $T/ufi.zip); ok $rc 0 "校验 zip"; ok "$(grep -c '备份文件完好：73 个' $T/last.out)" 1 "73 个都完好"
rc=$(run '还原\n\n' restore $T/ufi.zip); ok $rc 0 "从 zip 还原"
ok "$(grep -o '写入 0 个' $T/last.out)" "写入 0 个" "设备和 zip 一样（签名镜像、NV 都比对正确），什么都没写"
ok "$(grep -c 'metadata 也不还原' $T/last.out)" 1 "zip 没有 userdata，metadata 也不写"
corrupt boot_a uboot_a nr_fixnv2_a
rc=$(run '还原\n\n' restore $T/ufi.zip); ok $rc 0 "改坏 3 个分区后从 zip 还原"
line=$(grep '本次：' $T/last.out)
ok "$(echo "$line" | grep -c 'uboot_a') $(echo "$line" | grep -c -E ' boot_a( |$)')" "1 1" "写回了 uboot_a 和 boot_a"
rc=$(run '还原\n\n' restore $T/ufi.zip); ok "$(grep -o '写入 0 个' $T/last.out)" "写入 0 个" "再还原一次：全部一样"
echo "31 zip 坏了、缺关键分区、和设备对不上"
cp $T/ufi.zip $T/bad.zip
python3 -I -c 'import sys; p=sys.argv[1]; b=bytearray(open(p,"rb").read()); i=len(b)//2; b[i]^=0xFF; b[i+1]^=0xFF; open(p,"wb").write(bytes(b))' $T/bad.zip
rc=$(run '' check $T/bad.zip); ok $rc 1 "zip 里的文件坏了能查出来"
python3 -I $S/test/mkzip.py $T/dev $T/noprod.zip --drop prodnv >/dev/null
ok "$(python3 $TOOL inspect $T/noprod.zip | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["device"])')" None "缺关键分区：认不出设备"
rc=$(run '还原\n\n' restore $T/noprod.zip); ok $rc 1 "缺关键分区的 zip 不能还原"
python3 -I $S/test/mkzip.py $T/dev $T/extra.zip --extra no_such_part >/dev/null
corrupt boot_a
rc=$(run '还原\n\n' restore $T/extra.zip); ok $rc 1 "多出设备上没有的分区：停止"
ok "$(grep -c '设备上没有这个分区' $T/last.out)" 1 "说明哪个分区对不上"
rc=$(run '还原\n\n' restore $T/ufi.zip); ok "$(grep -o '写入 1 个：boot_a' $T/last.out)" "写入 1 个：boot_a" "刚才确实什么都没写（boot_a 还是坏的，现在写回）"
python3 -I $S/test/mkzip.py $T/dev $T/ud.zip --with-userdata >/dev/null
rc=$(run '还原\n\n' restore $T/ud.zip); ok "$(grep -c 'userdata 暂不支持' $T/last.out)" 1 "zip 里的 userdata 跳过"
echo "32 别的工具的 zip 解压出来的文件夹"
python3 -I -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' $T/ufi.zip $T/unz
F=$T/unz/backup_1234
printf 'x' > "$F/._boot_a.bin"; printf 'x' > "$F/.DS_Store"     # 外置盘、访达会留下这种隐藏文件
ok "$(python3 $TOOL inspect $F | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d["kind"], d["device"], d["partitions"], d["problem"])')" "folder zte-f50 73 None" "认出是 F50 的备份文件夹，73 个分区（隐藏的 ._ 文件不算）"
rc=$(run '' check $F); ok $rc 0 "检查文件夹"; ok "$(grep -c '检查完 73 个文件.*没有校验值' $T/last.out)" 1 "说清楚没有校验值"
corrupt boot_a
rc=$(run '还原\n\n' restore $F); ok $rc 0 "从文件夹还原"
ok "$(grep -o '写入 1 个：boot_a' $T/last.out)" "写入 1 个：boot_a" "只写了改坏的 boot_a"
ok "$(ls $F/*.bin | wc -l | n)" 73 "文件夹里的文件一个没少（是用户的原文件，不能当临时文件删）"
echo "33 文件夹里有空文件、全零的分区"
cp -R $F $T/z; Z=$T/z
zero() { python3 -I -c 'import os,sys
for p in sys.argv[1:]:
    n = os.path.getsize(p); open(p,"wb").write(bytes(n))' "$@"; }
: > $Z/logo_a.bin
rc=$(run '' check $Z); ok $rc 1 "有空文件：不能用"; ok "$(grep -c '空的（0 字节）.*logo_a' $T/last.out)" 1 "说明是哪个"
cp $F/logo_a.bin $Z/logo_a.bin; zero $Z/prodnv.bin
rc=$(run '' check $Z); ok $rc 1 "存 IMEI 的分区全是 0：不能用"; ok "$(grep -c 'IMEI.*prodnv' $T/last.out)" 1 "说明原因"
cp $F/prodnv.bin $Z/prodnv.bin; zero $Z/persist.bin $Z/logo_a.bin
rc=$(run '' check $Z); ok $rc 0 "别的分区全是 0：只提示"; ok "$(grep -c '全是 0.*logo_a.*persist' $T/last.out)" 1 "列出全零的分区"
rc=$(run '还原\n\nno\n' restore $Z --no-userdata); ok $rc 1 "persist 设备上不是空的：要确认，不输入“继续”就停"
ok "$(grep -c '关键分区全是 0.*persist' $T/last.out)" 1 "问的时候说明是哪个"
iszero() { python3 -I -c 'import sys; print(set(open(sys.argv[1],"rb").read()) == {0})' "$1"; }
ok "$(iszero $T/dev/persist.img) $(iszero $T/dev/logo_a.img)" "False False" "什么都没写"
rc=$(run '还原\n\n继续\n' restore $Z --no-userdata); ok $rc 0 "输入“继续”后照写"
ok "$(iszero $T/dev/persist.img)" True "persist 写成了全 0"
rc=$(run '还原\n\n' restore $F); ok $rc 0 "用好的文件夹还原回来"; ok "$(iszero $T/dev/persist.img)" False "persist 回来了"
echo "34 压缩成 zip 的 Dockyard 备份（照访达“压缩”的做法，带 __MACOSX）"
xattr -w com.dockyard.test 1 $B/img/boot_a.bin
ditto -c -k --sequesterRsrc --keepParent $B $T/packed.zip
xattr -d com.dockyard.test $B/img/boot_a.bin
ok "$(unzip -l $T/packed.zip | grep -c '__MACOSX/.*/\._boot_a.bin')" 1 "zip 里确实有 __MACOSX/…/._boot_a.bin"
ok "$(python3 $TOOL inspect $T/packed.zip | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d["kind"], d["device"], d["has_userdata"], d["created"]==sys.argv[1], d["problem"])' "$(basename $B)")" "packed zte-f50 True True None" "认出是压缩的 Dockyard 备份（含 userdata，时间按备份记的）"
rc=$(run '' check $T/packed.zip); ok $rc 0 "校验：zip 的 CRC 加备份里的 SHA256"
corrupt boot_a
rc=$(run '还原\n\n' restore $T/packed.zip); ok $rc 0 "从压缩的备份还原"
ok "$(grep -c 'userdata 不能直接还原' $T/last.out)" 1 "说明 userdata 要先解压"
ok "$(grep -c '写入 .*boot_a' $T/last.out)" 1 "写回了 boot_a"
cp $T/dev/layout.json $T/l; python3 -c 'import json,sys;l=json.load(open(sys.argv[1]));l[3][1]=2;json.dump(l,open(sys.argv[1],"w"))' $T/dev/layout.json
corrupt boot_a; rc=$(run '还原\n\n' restore $T/packed.zip); ok $rc 1 "分区表和备份里的不一样：停止"
ok "$(grep -c '分区表和备份里的不一样' $T/last.out)" 1 "照样按 partition.xml 核对"; cp $T/l $T/dev/layout.json
python3 -I - $T/packed.zip $T/tampered.zip <<'PY'
import sys, zipfile
src, dst = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2], "w")
for zi in src.infolist():
    data = src.read(zi)
    if zi.filename.endswith("/img/boot_a.bin"):
        data = data[:100] + bytes([data[100] ^ 0xFF]) + data[101:]     # CRC 重新算，只有 SHA256SUMS 能查出来
    dst.writestr(zi, data)
dst.close()
PY
rc=$(run '' check $T/tampered.zip); ok $rc 1 "文件和备份时算的 SHA256 不一样：查得出来"
ok "$(grep -c 'boot_a（和备份时算的 SHA256 不一样）' $T/last.out)" 1 "说明是哪个文件"
python3 -I -c 'import sys,zipfile
with zipfile.ZipFile(sys.argv[1],"w") as z:
    z.writestr("20990101-000000/INCOMPLETE.txt","isedata：读取失败"); z.writestr("20990101-000000/img/prodnv.bin",b"x"*4096)' $T/inc.zip
ok "$(python3 $TOOL inspect $T/inc.zip | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["problem"])')" "这是没做完的 Dockyard 备份，不能用来还原" "压缩的未完成备份：不能用"
rc=$(run '还原\n\n' restore $T/packed.zip); ok $rc 0 "最后还原回来"
echo "通过 $pass 个，失败 $fail 个"
[ $fail = 0 ]
