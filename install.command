#!/bin/zsh
# 命令行版第一次用之前双击运行一次：在这台 Mac 上编译 spd_dump 到 bin/，下载 BootROM 模式用的引导文件。不碰设备。
# 只用 App 的话不需要这个，运行 zsh build-app.sh 就行。
cd "${0:A:h}" || exit 1
set -eu

# spd_dump：TomKing062/spreadtrum_flash，固定在中兴 F50 + Mac 实测编译通过的那个提交
SPD_REPO=https://github.com/TomKing062/spreadtrum_flash.git
SPD_COMMIT=d24c21a0c93a545c0130668caa1826d59ceebe48

pause() { [[ -t 0 ]] && { echo; read -k1 "?按任意键关闭窗口"; echo; }; return 0; }
trap 'echo "\n✗ 安装失败（上面是出错的地方）"; pause' ERR

xcode-select -p >/dev/null 2>&1 || { echo "需要 Xcode 命令行工具：在终端运行 xcode-select --install，装好后再双击本文件"; pause; exit 1; }
command -v brew >/dev/null || { echo "需要 Homebrew：https://brew.sh"; pause; exit 1; }
brew list libusb >/dev/null 2>&1 || { echo "安装 libusb……"; brew install libusb; }

mkdir -p src bin
if [[ ! -d src/spreadtrum_flash/.git ]]; then
  echo "下载 spd_dump 源码……"
  git clone -q "$SPD_REPO" src/spreadtrum_flash
fi
git -C src/spreadtrum_flash checkout -q "$SPD_COMMIT"
echo "编译 spd_dump（$SPD_COMMIT）……"
B=$(brew --prefix)
make -s -C src/spreadtrum_flash all \
  CFLAGS="-O2 -Wall -std=c99 -Wno-unused -DUSE_LIBUSB=1 -I$B/include" \
  LIBS="-L$B/lib -lusb-1.0 -lm -lpthread"
cp src/spreadtrum_flash/spd_dump bin/spd_dump
chmod +x bin/spd_dump

echo "下载 BootROM 模式的引导文件……"
/usr/bin/python3 dockyard.py fetch

chmod +x backup.command restore.command
echo
bin/spd_dump --help 2>&1 | head -3
echo "\n✓ 装好了。以后直接双击 backup.command / restore.command。"
pause
