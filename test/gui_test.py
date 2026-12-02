#!/usr/bin/env python3
"""测 dockyard.py --gui 的 JSON 事件协议（App 就是靠它工作的）。用法：python3 test/gui_test.py"""
import json, os, shutil, signal, subprocess, sys, tempfile, time

S = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
T = tempfile.mkdtemp(prefix="dockyardgui.")
os.makedirs(T + "/tool")
shutil.copy(S + "/dockyard.py", T + "/tool/")
shutil.copy(S + "/spd_backend.py", T + "/tool/")
shutil.copytree(S + "/devices", T + "/tool/devices")
subprocess.check_call([sys.executable, "-I", S + "/test/mkdev.py", T + "/dev"], stdout=subprocess.DEVNULL)
with open(T + "/spd", "w") as f:
    f.write('#!/bin/sh\nexec %s -I %s/test/fake_spd_dump.py "$@"\n' % (sys.executable, S))
os.chmod(T + "/spd", 0o755)
ENV = dict(os.environ, DOCKYARD_SPD=T + "/spd", DOCKYARD_BACKUPS=T + "/backups", DOCKYARD_MIN_FREE_GIB="0", FAKE_DEV=T + "/dev",
           DOCKYARD_CONFIG=T + "/config.json", DOCKYARD_LOGS=T + "/logs")
for k in ("FAKE_FAIL", "FAKE_PAIRED", "FAKE_BADWRITE", "FAKE_STUCK", "FAKE_UNREADABLE", "FAKE_SLOW"):
    ENV.pop(k, None)
passed = failed = 0


def ok(cond, name):
    global passed, failed
    if cond:
        passed += 1
        print("  PASS", name)
    else:
        failed += 1
        print("  FAIL", name)


def run(args, answers, env=None, on_event=None):
    """跑一次，按 ask 的 id 回答；answers 是 {id: [回答…]}。返回 (事件列表, 退出码, 非 JSON 行)"""
    p = subprocess.Popen([sys.executable, T + "/tool/dockyard.py"] + args + ["--gui"],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         env=dict(ENV, **(env or {})), text=True)
    evs, junk = [], []
    queues = {k: list(v) for k, v in answers.items()}
    for line in p.stdout:
        try:
            e = json.loads(line)
        except ValueError:
            junk.append(line)
            continue
        evs.append(e)
        if on_event:
            on_event(p, e)
        if e["ev"] == "ask":
            q = queues.get(e["id"], [])
            a = q.pop(0) if q else ""
            p.stdin.write(a + "\n")
            p.stdin.flush()
    rc = p.wait()
    return evs, rc, junk + p.stderr.read().splitlines()


def result(evs):
    r = [e for e in evs if e["ev"] == "result"]
    return r[-1] if r else {}


print("1 备份")
evs, rc, junk = run(["backup"], {"plug": [""]})
ok(rc == 0 and result(evs).get("ok"), "成功，有 result ok")
ok(not junk, "标准输出全是 JSON，标准错误为空")
ok([e["id"] for e in evs if e["ev"] == "stage"][:5] == ["plug", "wait", "read", "userdata", "recheck"], "阶段顺序")
ok(any(e["ev"] == "log" for e in evs), "spd_dump 输出作为 log 事件")
ok(any(e["ev"] == "progress" and e.get("part") for e in evs), "有进度事件")
B = result(evs).get("path", "")
ok(os.path.exists(os.path.join(B, "backup.json")), "备份目录完整")
ok(os.path.basename(os.path.dirname(B)) == "zte-f50", "放在设备自己的目录")
ok(any(e["ev"] == "ask" and e["id"] == "plug" and "F50" in e["msg"] for e in evs), "提示里用设备名")

print("2 连不上：重试后成功 / 放弃")
evs, rc, _ = run(["backup", "--no-userdata"], {"plug": ["", ""], "retry": [""]}, {"FAKE_FAIL": "1"})
os.remove(T + "/dev/.fails")
ok(rc == 0 and [e["id"] for e in evs if e["ev"] == "ask"] == ["plug", "retry", "plug"], "plug→retry→plug→成功")
evs, rc, _ = run(["backup", "--no-userdata"], {"retry": ["q"]}, {"FAKE_FAIL": "9"})
os.remove(T + "/dev/.fails")
ok(rc == 1 and result(evs).get("ok") is False, "选放弃：result ok=false")
r = [e for e in evs if e["ev"] == "ask" and e["id"] == "retry"]
ok(r and "detail" in r[0] and r[0].get("attempt") == 1, "retry 带 attempt 和 detail")

print("3 校验")
evs, rc, _ = run(["check", B], {})
ok(rc == 0 and result(evs).get("ok") and any(e["ev"] == "progress" for e in evs), "check 有进度和 result")

print("4 还原")
p = os.path.join(T, "dev", "boot_a.img")
b = bytearray(open(p, "rb").read()); b[5] ^= 0xFF; open(p, "wb").write(bytes(b))
evs, rc, _ = run(["restore", B, "--no-userdata"], {"confirm_restore": ["还原"], "plug": [""]})
r = result(evs)
ok(rc == 0 and r.get("ok") and r.get("report", {}).get("written") == ["boot_a"], "只写了 boot_a")
ok([e["id"] for e in evs if e["ev"] == "stage"][-3:] == ["identify", "write", "verify"], "还原阶段")
ok(any(e["ev"] == "progress" and e.get("step") == "write" and e.get("part") == "boot_a" for e in evs), "写入进度")
evs, rc, _ = run(["restore", B], {"confirm_restore": ["不"]})
ok(rc == 1 and result(evs).get("ok") is False, "没确认就不刷")

print("5 不是同一台")
p = os.path.join(T, "dev", "prodnv.img"); keep = open(p, "rb").read()
open(p, "wb").write(b"\0" + keep[1:])
evs, rc, _ = run(["restore", B, "--no-userdata"], {"confirm_restore": ["还原"], "identity": ["no"]})
ok(rc == 1 and any(e["ev"] == "ask" and e["id"] == "identity" and e.get("part") == "prodnv" for e in evs), "问 identity，取消")
open(p, "wb").write(keep)

print("6 不一致（写入总坏）")
evs, rc, _ = run(["restore", B, "--no-userdata"], {"confirm_restore": ["还原"]}, {"FAKE_BADWRITE": "boot_a"})
p = os.path.join(T, "dev", "boot_a.img"); b = bytearray(open(p, "rb").read()); b[100] ^= 1; open(p, "wb").write(bytes(b))
evs, rc, _ = run(["restore", B, "--no-userdata"], {"confirm_restore": ["还原"]}, {"FAKE_BADWRITE": "boot_a"})
ok(rc == 2 and result(evs).get("code") == 2 and "boot_a" in result(evs).get("msg", ""), "result code=2 列出 boot_a")
run(["restore", B, "--no-userdata"], {"confirm_restore": ["还原"]})

print("7 App 取消（SIGTERM）：不留 spd_dump 子进程")
def cancel_once(p, e, state={"done": False}):
    if e["ev"] == "stage" and e["id"] == "read" and not state["done"]:
        state["done"] = True
        time.sleep(0.5)
        p.send_signal(signal.SIGTERM)
evs, rc, _ = run(["backup", "--no-userdata"], {}, {"FAKE_SLOW": "0.2"}, cancel_once)
time.sleep(0.5)
left = subprocess.run(["pgrep", "-f", T + "/dev"], capture_output=True, text=True).stdout.strip()
left = left or subprocess.run(["pgrep", "-f", "fake_spd_dump"], capture_output=True, text=True).stdout.strip()
ok(rc == 130 and result(evs).get("cancelled"), "result cancelled，退出码 130")
ok(not left, "没有残留的 spd_dump 进程")

print("8 演练")
evs, rc, _ = run(["restore", B, "--dry-run"], {})
ok(rc == 0 and result(evs).get("ok") and result(evs).get("order", [])[-1] == "misc", "演练返回写入顺序")

def flip(n, off=4096):
    p = os.path.join(T, "dev", n + ".img")
    b = bytearray(open(p, "rb").read()); b[off] ^= 0xFF; open(p, "wb").write(bytes(b))


def same_as_backup(n):
    return open(os.path.join(T, "dev", n + ".img"), "rb").read() == open(os.path.join(B, "img", n + ".bin"), "rb").read()


def no_fake_left():
    time.sleep(0.5)
    return not subprocess.run(["pgrep", "-f", "fake_spd_dump"], capture_output=True, text=True).stdout.strip()


print("9 还原时取消：等当前分区写完再停")
run(["restore", B, "--no-userdata"], {"confirm_restore": ["还原"]})      # 先让设备和备份一致
flip("uboot_log"); flip("fbootlogo")
st = {"part": None}
def stop_on_write(p, e):
    if e["ev"] == "progress" and e.get("step") == "write" and not st["part"]:
        st["part"] = e["part"]
        p.send_signal(signal.SIGTERM)
evs, rc, _ = run(["restore", B, "--no-userdata"], {"confirm_restore": ["还原"]}, {"FAKE_SLOW": "0.3"}, stop_on_write)
r = result(evs); rep = r.get("report", {})
ok(rc == 130 and r.get("cancelled") and rep.get("cancelled"), "结果是“已停止”，退出码 130")
ok(rep.get("written") == [st["part"]] and same_as_backup(st["part"]), "正在写的 %s 写完了才停" % st["part"])
ok("interrupted" not in rep and "in_progress" not in rep and "分区之间" in r.get("msg", ""), "没有写了一半的分区")
ok(no_fake_left(), "没有残留的 spd_dump 进程")

print("10 再取消一次：强制停止")
st2 = {"part": None}
def force(p, e):
    if e["ev"] == "progress" and e.get("step") == "write" and not st2["part"]:
        st2["part"] = e["part"]
        p.send_signal(signal.SIGTERM); time.sleep(0.3); p.send_signal(signal.SIGTERM)
evs, rc, _ = run(["restore", B, "--no-userdata"], {"confirm_restore": ["还原"]}, {"FAKE_SLOW": "1.5"}, force)
r = result(evs); rep = r.get("report", {})
ok(rc == 130 and r.get("cancelled") and rep.get("interrupted") == st2["part"], "强制停止，报告写明 %s 可能只写了一半" % st2["part"])
ok("只写了一半" in r.get("msg", ""), "提示里也写了")
ok(no_fake_left(), "没有残留的 spd_dump 进程")

print("11 新版 spd_dump（模拟）")
evs, rc, junk = run(["backup", "--no-userdata"], {"plug": [""]}, {"FAKE_NEW": "1"})
ok(rc == 0 and result(evs).get("ok"), "备份成功：%s" % result(evs).get("msg", ""))
ok(not junk, "标准输出照样全是 JSON，标准错误为空")

print("12 别的工具做的 zip 备份")
subprocess.check_call([sys.executable, "-I", S + "/test/mkzip.py", T + "/dev", T + "/ufi.zip"], stdout=subprocess.DEVNULL)
evs, rc, junk = run(["check", T + "/ufi.zip"], {})
ok(rc == 0 and result(evs).get("ok") and any(e["ev"] == "progress" for e in evs), "校验 zip：有进度、有结果")
flip("boot_a")
evs, rc, junk = run(["restore", T + "/ufi.zip", "--no-userdata"], {"confirm_restore": ["还原"], "plug": [""]})
ok(rc == 0 and result(evs).get("report", {}).get("written") == ["boot_a"], "从 zip 还原，只写了 boot_a：%s" % result(evs).get("summary"))
ok(not junk, "标准输出照样全是 JSON")

print("13 别的工具的备份解压出来的文件夹")
import zipfile
zipfile.ZipFile(T + "/ufi.zip").extractall(T + "/unz")
F = T + "/unz/backup_1234"
evs, rc, junk = run(["check", F], {})
ok(rc == 0 and "没有校验值" in result(evs).get("msg", ""), "检查文件夹：结果里说明没有校验值")
flip("boot_a")
evs, rc, junk = run(["restore", F, "--no-userdata"], {"confirm_restore": ["还原"], "plug": [""]})
ok(rc == 0 and result(evs).get("report", {}).get("written") == ["boot_a"], "从文件夹还原，只写了 boot_a：%s" % result(evs).get("summary"))

print("14 备份里全零的关键分区，设备上不是：问 zero_parts")
shutil.copytree(F, T + "/zero")
n = os.path.getsize(T + "/zero/persist.bin")
open(T + "/zero/persist.bin", "wb").write(bytes(n))
evs, rc, junk = run(["restore", T + "/zero", "--no-userdata"], {"confirm_restore": ["还原"], "plug": [""], "zero_parts": ["no"]})
ok(rc == 1 and any(e["ev"] == "ask" and e.get("id") == "zero_parts" and e.get("parts") == ["persist"] for e in evs),
   "问了 zero_parts（parts = persist），回答不是“继续”就停")
ok(not junk, "标准输出照样全是 JSON")

shutil.rmtree(T, ignore_errors=True)
print("通过 %d 个，失败 %d 个" % (passed, failed))
sys.exit(1 if failed else 0)
