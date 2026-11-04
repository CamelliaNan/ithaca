#!/bin/zsh
# 编译 → 装到模拟器 → 确保文稿库在当前数据目录里 → 启动
# 用法：scripts/simrun.sh [fresh] [编辑器设置 JSON]
# 模拟器默认用第一台可用的「iPhone 17 Pro」；要换一台：SIM_UDID=<UDID> scripts/simrun.sh
set -e
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO_DIR="$(dirname "$APP_DIR")"
UDID=${SIM_UDID:-$(xcrun simctl list devices available | grep -m1 "iPhone 17 Pro (" | grep -oE '[0-9A-F-]{36}' || true)}
if [ -z "$UDID" ]; then
  echo "没找到可用的 iPhone 17 Pro 模拟器；用 SIM_UDID=<UDID> 指定一台（xcrun simctl list devices available）" >&2
  exit 1
fi
xcrun simctl boot $UDID 2>/dev/null || true
cd "$APP_DIR"
xcodegen generate --quiet
# 临时签名（-）：完全不签的话快捷指令里的 App 快捷指令跑不起来（「无法运行 App 快捷指令」）
xcodebuild -project Folio.xcodeproj -scheme Folio -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
xcrun simctl terminate $UDID com.ethanys.folio 2>/dev/null || true
xcrun simctl install $UDID build/Build/Products/Debug-iphonesimulator/Ithaca.app
DATA=$(xcrun simctl get_app_container $UDID com.ethanys.folio data)
if [ ! -d "$DATA/Documents/Library" ] || [ "$1" = "fresh" ]; then
  rm -rf "$DATA/Documents/Library"; mkdir -p "$DATA/Documents"
  # 仓库根下有 import-preview/（本地自备的测试文稿库，不进仓库）就拷一份进去；没有就从空文稿库开始
  if [ -d "$REPO_DIR/import-preview" ]; then
    cp -Rp "$REPO_DIR/import-preview" "$DATA/Documents/Library"
  else
    mkdir -p "$DATA/Documents/Library"
  fi
fi
# 第二个参数：编辑器设置 JSON（可选），如 '{"highlight":"paragraph"}'
if [ -n "$2" ]; then
  xcrun simctl launch $UDID com.ethanys.folio -FolioLibraryPath "$DATA/Documents/Library" -FolioEditorSettings "$2" >/dev/null
else
  xcrun simctl launch $UDID com.ethanys.folio -FolioLibraryPath "$DATA/Documents/Library" >/dev/null
fi
echo "launched: $DATA/Documents/Library"
