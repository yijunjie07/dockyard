#!/bin/bash
# 在假设备（照 F50 的分区造的）上把 dockyard.py 的备份/刷回全部场景跑一遍。不碰真设备，也不碰本目录里的 vendor/、备份。
# 用法：bash test/run_all.sh
S=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/dockyardtest.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p $T/tool && cp -R $S/dockyard.py $S/devices $T/tool/
TOOL=$T/tool/dockyard.py
python3 -I $S/test/mkdev.py $T/dev >/dev/null
printf '#!/bin/sh\nexec python3 -I %s/test/fake_spd_dump.py "$@"\n' "$S" > $T/spd; chmod +x $T/spd
export DOCKYARD_SPD=$T/spd DOCKYARD_BACKUPS=$T/backups DOCKYARD_MIN_FREE_GIB=0 FAKE_DEV=$T/dev
unset FAKE_FAIL FAKE_PAIRED FAKE_BADWRITE FAKE_STUCK FAKE_UNREADABLE
TO=""; command -v timeout >/dev/null && TO="timeout 120"; command -v gtimeout >/dev/null && TO="gtimeout 120"
pass=0; fail=0
n() { tr -d ' '; }
ok() { if [ "$1" = "$2" ]; then pass=$((pass+1)); echo "  PASS $3"; else fail=$((fail+1)); echo "  FAIL $3 (got '$1' want '$2')"; fi; }
corrupt() { python3 -I -c 'import os,sys
for n in sys.argv[2:]:
    p=os.path.join(sys.argv[1],n+".img"); b=bytearray(open(p,"rb").read()); b[10:20]=os.urandom(10); open(p,"wb").write(bytes(b))' $T/dev "$@"; }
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
ok "$(devdiff)" "" "备份和设备逐字节一致"
ok "$(grep -c '次尝试' $T/last.out)" 2 "重试了两次"
echo "2 check 子命令"; rc=$(run '' check "$B"); ok $rc 0 "备份文件校验"
echo "3 备份文件坏了要被发现"; cp $B/img/boot_a.bin $T/k; printf 'x' | dd of=$B/img/boot_a.bin bs=1 seek=5 conv=notrunc 2>/dev/null
rc=$(run '刷回\n\n' restore "$B"); ok $rc 1 "拒绝用坏备份"; cp $T/k $B/img/boot_a.bin
echo "4 没变化"; rc=$(run '刷回\n\n' restore "$B" --no-userdata); ok $rc 0 "刷回"; ok "$(grep -o '写入 0 个' $T/last.out)" "写入 0 个" "什么都不写"
echo "5 修复"; corrupt boot_a misc splloader super uboot_b userdata nr_fixnv2_a
rc=$(run '刷回\n\n' restore "$B"); ok $rc 0 "刷回"; ok "$(devdiff)" "" "设备恢复到备份"
echo "6 单向成对写入"; corrupt boot_a boot_b; rc=$(FAKE_PAIRED=1 run '刷回\n\n' restore "$B" --no-userdata); ok $rc 0 "刷回"; ok "$(devdiff)" "" "A、B 都对"
echo "7 双向成对写入（备份里 A≠B）"; corrupt boot_a; rc=$(FAKE_PAIRED=2 run '刷回\n\n' restore "$B" --no-userdata); ok $rc 2 "报告不一致"
ok "$(devdiff)" "boot_b" "只有 B 槽不同，A 槽正确"; ok "$(grep -c '都是 B 槽' $T/last.out)" 1 "提示是 B 槽"
rc=$(run '刷回\n\n' restore "$B" --no-userdata); ok "$(devdiff)" "" "不成对时再刷一次全好"
echo "8 不是同一台"; cp $T/dev/prodnv.img $T/p; corrupt prodnv boot_a
rc=$(run '刷回\n\nno\n' restore "$B" --no-userdata); ok $rc 1 "取消"; ok "$(devdiff)" "boot_a prodnv" "什么都没写"
rc=$(run '刷回\n\n继续\n' restore "$B" --no-userdata); ok $rc 0 "确认后继续"; ok "$(devdiff)" "" "写回"
echo "9 分区表不同"; cp $T/dev/layout.json $T/l; python3 -c 'import json,sys;l=json.load(open(sys.argv[1]));l[3][1]=2;json.dump(l,open(sys.argv[1],"w"))' $T/dev/layout.json
corrupt boot_a; rc=$(run '刷回\n\n' restore "$B" --no-userdata); ok $rc 1 "停止"; ok "$(devdiff)" "boot_a" "什么都没写"; cp $T/l $T/dev/layout.json
echo "10 写入总失败"; rc=$(FAKE_BADWRITE=boot_a run '刷回\n\n' restore "$B" --no-userdata); ok $rc 2 "报告失败"
rc=$(run '刷回\n\n' restore "$B" --no-userdata); ok $rc 0 "正常后再刷成功"
echo "11 没输入 刷回 两字"; corrupt boot_a; rc=$(run '好\n' restore "$B"); ok $rc 1 "取消"; ok "$(devdiff)" "boot_a" "没写"
echo "12 短接模式缺文件 / 有文件"; rc=$(run '\n' backup --brom --no-userdata); ok $rc 1 "缺 vendor 文件时拒绝"
mkdir -p $T/tool/vendor/zte-f50; for f in fdl1-dl.bin fdl2-dl.bin custom_exec_no_verify_65012f48.bin; do echo x > $T/tool/vendor/zte-f50/$f; done
rc=$(run '\n' backup --brom --no-userdata); ok $rc 0 "短接模式备份"; rm -rf $T/tool/vendor
echo "13 连不上时按 q 退出，不留空目录"; n0=$(ls $T/backups/zte-f50 | wc -l | n); rc=$(FAKE_FAIL=99 run '\nq\n' backup --no-userdata); rm -f $T/dev/.fails; ok $rc 1 "退出"; ok "$(ls $T/backups/zte-f50 | wc -l | n)" "$n0" "没有多出目录"
echo "14 选备份菜单"; rc=$(run '1\n刷回\n\n' restore --no-userdata); ok $rc 0 "从菜单选第 1 个（最新）"
echo "15 卡在 FDL1"; t0=$(date +%s); rc=$(FAKE_STUCK=1 run '\nq\n' backup --no-userdata); ok $rc 1 "退出"; ok $(( $(date +%s) - t0 < 20 )) 1 "很快判定失败，不白等"
echo "16 有分区读不了"; rc=$(FAKE_UNREADABLE=isedata run '\n' backup --no-userdata); ok $rc 1 "标为未完成"
D=$(ls -dt $T/backups/zte-f50/*/ | head -1); ok "$(grep -c isedata $D/INCOMPLETE.txt)" 1 "列出缺的 isedata"; ok "$(ls $D/img | wc -l | n)" 72 "其他分区都留着"; ok "$(ls $D | grep -c backup.json)" 0 "不算完整备份"
echo "17 设备配置"
python3 $TOOL devices > $T/last.out 2>&1; ok "$(grep -c '^zte-f50 ' $T/last.out)" 1 "devices 列出 zte-f50"
ok "$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["device"])' $B/backup.json)" zte-f50 "backup.json 记下是哪种设备"
rc=$(run '\n' backup --device nope --no-userdata); ok $rc 1 "不认识的设备"
rc=$(run '刷回\n\n' restore "$B" --device other --no-userdata); ok $rc 1 "备份和 --device 对不上时拒绝"
rc=$(DOCKYARD_BACKUPS="$T/a b" run '\n' backup --no-userdata); ok $rc 1 "备份路径有空格时拒绝"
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
echo "通过 $pass 个，失败 $fail 个"
[ $fail = 0 ]
