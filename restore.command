#!/bin/zsh
# 双击：把设备刷回到某次备份的样子（和备份一样的分区会跳过，写完全部读回核对）
cd "${0:A:h}" || exit 1
echo "Dockyard 刷回"
echo "-------------"
read "a?连 userdata 一起刷回吗？会把设备上的设置和数据恢复成备份那天的样子 [Y/n] "
opts=()
[[ $a == [nN]* ]] && opts+=(--no-userdata)
read "b?用短接（BootROM）模式吗？（直连连不上、已经变砖时才用）[y/N] "
[[ $b == [yY]* ]] && opts+=(--brom)
/usr/bin/python3 dockyard.py restore "${opts[@]}"
[[ -t 0 ]] && { echo; read -k1 "?按任意键关闭窗口"; echo; }
