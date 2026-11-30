#!/bin/zsh
# 双击：整机备份到 ~/DockyardBackups/<设备ID>/<时间>/（命令行版，和 App 做的事一样）
cd "${0:A:h}" || exit 1
echo "Dockyard 整机备份"
echo "-----------------"
opts=()
devs=(${(f)"$(/usr/bin/python3 dockyard.py devices)"})
if (( ${#devs} > 1 )); then
  print -l "支持的设备：" "  "${^devs}
  read "d?输入设备 ID："
  opts+=(--device "$d")
fi
read "a?备份 userdata 吗？里面是设备上的设置、插件、模块等，比较大，多花 20 分钟左右 [Y/n] "
[[ $a == [nN]* ]] && opts+=(--no-userdata)
read "b?用短接（BootROM）模式吗？（只有直连多次失败、或者已经变砖时才用）[y/N] "
[[ $b == [yY]* ]] && opts+=(--brom)
/usr/bin/python3 dockyard.py backup "${opts[@]}"
[[ -t 0 ]] && { echo; read -k1 "?按任意键关闭窗口"; echo; }
