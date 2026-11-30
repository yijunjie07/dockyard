#!/bin/zsh
# 从源码编译 Dockyard.app：spd_dump（C，静态链接 libusb）+ 界面（SwiftUI）+ dockyard.py + 设备配置和引导文件
#   zsh build-app.sh            编译到本目录的 Dockyard.app
#   zsh build-app.sh --test     先跑全部测试再编译
# 需要：Xcode 命令行工具、Homebrew 的 libusb。第三方的东西不进仓库，编译时下载并固定版本：
#   src/spreadtrum_flash   spd_dump 源码（git clone 固定提交）
#   vendor/<设备ID>/        BootROM 模式的引导文件（python3 dockyard.py fetch，按设备配置核对 SHA256）
set -euo pipefail
cd "${0:A:h}"
ROOT=$PWD
NAME=Dockyard
VERSION=0.1.0
BUNDLE_ID=${DOCKYARD_BUNDLE_ID:-local.dockyard}
SPD_REPO=https://github.com/TomKing062/spreadtrum_flash.git
# spd_dump 的版本。默认是测过的 d24c21a；新版本要先看 知识库/10 的评估。
#   DOCKYARD_SPD_COMMIT=67304bc zsh build-app.sh    用别的版本编译（dockyard 两个版本都兼容）
SPD_COMMIT=${DOCKYARD_SPD_COMMIT:-d24c21a0c93a545c0130668caa1826d59ceebe48}
APP="$ROOT/$NAME.app"
B="$ROOT/build"
BREW=$(brew --prefix)
LIBUSB_A="$BREW/opt/libusb/lib/libusb-1.0.a"
# 最低系统版本跟这台 Mac 一致（Homebrew 的 libusb 静态库就是按本机系统编的）
MINOS="$(sw_vers -productVersion | cut -d. -f1).0"

say() { print -P "%B==> $*%b"; }

if [[ ${1:-} == --test ]]; then
  say "测试"
  /bin/bash test/run_all.sh | tail -1
  /usr/bin/python3 test/gui_test.py | tail -1
  zsh test/runner_test.sh | tail -1
fi

[[ -f $LIBUSB_A ]] || { echo "缺少 $LIBUSB_A：brew install libusb"; exit 1; }

say "引导文件（按设备配置下载，核对 SHA256）"
/usr/bin/python3 dockyard.py fetch

say "spd_dump 源码"
[[ -d src/spreadtrum_flash/.git ]] || git clone -q "$SPD_REPO" src/spreadtrum_flash
git -C src/spreadtrum_flash cat-file -e "$SPD_COMMIT^{commit}" 2>/dev/null || git -C src/spreadtrum_flash fetch -q origin
git -C src/spreadtrum_flash checkout -q "$SPD_COMMIT"
SPD_COMMIT=$(git -C src/spreadtrum_flash rev-parse HEAD)
# 新版（2026 起）用到 libxml2：macOS 系统自带，加上头文件路径和链接参数就行
XML_FLAGS=()
if grep -q 'libxml' src/spreadtrum_flash/common.h src/spreadtrum_flash/common.c 2>/dev/null; then
  XML_FLAGS=(-I"$(xcrun --show-sdk-path)/usr/include/libxml2" -lxml2)
fi

rm -rf "$B"; mkdir -p "$B/gen"
# 版本号写进源码目录（spd_dump.c 用 #include "GITVER.h"，会先找自己所在的目录；以前编译留下的旧文件要覆盖掉）
print "#define GIT_VER \"HEAD\"\n#define GIT_SHA1 \"$SPD_COMMIT\"" > src/spreadtrum_flash/GITVER.h

say "编译 spd_dump @ ${SPD_COMMIT[1,7]}（静态链接 libusb，App 不依赖 Homebrew）"
cc -O2 -std=c99 -Wall -Wno-unused -DUSE_LIBUSB=1 -I"$BREW/include" -I"$B/gen" \
   -mmacosx-version-min=$MINOS \
   -o "$B/spd_dump" src/spreadtrum_flash/spd_dump.c src/spreadtrum_flash/common.c \
   "$LIBUSB_A" "${XML_FLAGS[@]}" -framework IOKit -framework CoreFoundation -framework Security -lm -lpthread
otool -L "$B/spd_dump" | grep -q libusb && { echo "spd_dump 还在动态链接 libusb"; exit 1; }

say "编译界面（SwiftUI）"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos$MINOS \
  -o "$B/$NAME" app/*.swift

say "图标"
swift tools/make_icon.swift "$B/AppIcon.iconset"
iconutil -c icns "$B/AppIcon.iconset" -o "$B/AppIcon.icns"

say "打包 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$B/$NAME" "$B/spd_dump" "$APP/Contents/MacOS/"
cp dockyard.py spd_backend.py "$B/AppIcon.icns" "$APP/Contents/Resources/"
cp -R devices vendor "$APP/Contents/Resources/"
rm -f "$APP/Contents/Resources/devices/README.md"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>$MINOS</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>备份时通过 adb 读取设备的型号、固件版本和序列号，记在备份里（可选，不允许也能备份）。</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>NSHumanReadableCopyright</key><string>MIT License. spd_dump: TomKing062/spreadtrum_flash (Unlicense)</string>
  <key>DockyardSpdDumpCommit</key><string>$SPD_COMMIT</string>
</dict>
</plist>
PLIST

say "签名（本机自签）"
codesign --force -s - "$APP/Contents/MacOS/spd_dump"
codesign --force -s - "$APP"
codesign --verify --strict "$APP"

say "自检"
"$APP/Contents/MacOS/spd_dump" --help 2>&1 | head -1
/usr/bin/python3 -I "$APP/Contents/Resources/dockyard.py" devices
print "\n✓ 编译好了：$APP"
print "  可以直接双击，也可以拖到“应用程序”文件夹。"
