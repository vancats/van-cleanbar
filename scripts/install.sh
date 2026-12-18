#!/usr/bin/env bash
set -euo pipefail

REPO="vancats/van-cleanbar"
APP_NAME="CleanBar"
BUNDLE_ID="me.vancats.cleanbar"
MANIFEST_URL="https://github.com/${REPO}/releases/latest/download/latest.json"
TARGET_APP="/Applications/${APP_NAME}.app"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> 获取 ${APP_NAME} 最新版本信息..."
curl -fsSL "$MANIFEST_URL" -o "$TMP_DIR/latest.json"

read -r VERSION ZIP_URL EXPECTED_SHA < <(python3 - "$TMP_DIR/latest.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
print(d["version"], d["zipUrl"], d.get("sha256", "").lower())
PY
)

echo "==> 下载 ${APP_NAME} v${VERSION}..."
ZIP_PATH="$TMP_DIR/${APP_NAME}.zip"
curl -fL --progress-bar "$ZIP_URL" -o "$ZIP_PATH"

if [[ -n "$EXPECTED_SHA" ]]; then
  ACTUAL_SHA="$(shasum -a 256 "$ZIP_PATH" | awk '{print tolower($1)}')"
  if [[ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]]; then
    echo "ERROR: SHA256 校验失败 (expected=$EXPECTED_SHA actual=$ACTUAL_SHA)" >&2
    exit 1
  fi
fi

echo "==> 解压并校验安装包..."
mkdir -p "$TMP_DIR/extracted"
ditto -xk "$ZIP_PATH" "$TMP_DIR/extracted"
NEW_APP="$TMP_DIR/extracted/${APP_NAME}.app"
[[ -d "$NEW_APP" ]] || { echo "ERROR: 未找到 ${APP_NAME}.app" >&2; exit 1; }

codesign --verify --deep --strict "$NEW_APP"
ACTUAL_BID="$(defaults read "$NEW_APP/Contents/Info.plist" CFBundleIdentifier)"
[[ "$ACTUAL_BID" == "$BUNDLE_ID" ]] || { echo "ERROR: Bundle ID 不匹配 ($ACTUAL_BID)" >&2; exit 1; }

echo "==> 安装到 ${TARGET_APP}..."
pkill -x "$APP_NAME" 2>/dev/null || true
sleep 1
rm -rf "$TARGET_APP"
ditto "$NEW_APP" "$TARGET_APP"
xattr -cr "$TARGET_APP" 2>/dev/null || true
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET_APP" >/dev/null 2>&1 || true
mdimport "$TARGET_APP" >/dev/null 2>&1 || true

echo "==> 启动 ${APP_NAME}..."
open -n "$TARGET_APP"
echo "安装完成！首次使用请在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中勾选 CleanBar。"
