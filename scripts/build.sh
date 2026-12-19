#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="CleanBar"
BUNDLE_ID="me.vancats.cleanbar"
VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

MAKE_ZIP=0
MAKE_DMG=0
RUN_TESTS=0
for arg in "$@"; do
  case "$arg" in
    --zip) MAKE_ZIP=1 ;;
    --dmg) MAKE_DMG=1 ;;
    --self-test) RUN_TESTS=1 ;;
  esac
done

rm -rf "$BUILD_DIR" "$APP_BUNDLE"
mkdir -p "$BUILD_DIR" "$MACOS_DIR" "$RESOURCES_DIR"

if [[ "$RUN_TESTS" == "1" ]]; then
  echo "[0/5] Running unit tests..."
  swiftc \
    -parse-as-library \
    -framework AppKit \
    -framework ApplicationServices \
    "$ROOT_DIR/Sources/Models.swift" \
    "$ROOT_DIR/Sources/AppSettings.swift" \
    "$ROOT_DIR/Sources/MenuBarEventWatcher.swift" \
    "$ROOT_DIR/Sources/MenuBarControlEngine.swift" \
    "$ROOT_DIR/Sources/LiveActivityEngine.swift" \
    "$ROOT_DIR/Sources/UpdateManager.swift" \
    "$ROOT_DIR/Tests/run_tests.swift" \
    -o "$BUILD_DIR/run_tests"
  "$BUILD_DIR/run_tests"
fi

echo "[1/5] Compiling Swift sources (v${VERSION})..."
swiftc \
  -O \
  -parse-as-library \
  -framework AppKit \
  -framework ApplicationServices \
  -framework SwiftUI \
  "$ROOT_DIR/Sources/Models.swift" \
  "$ROOT_DIR/Sources/AppSettings.swift" \
  "$ROOT_DIR/Sources/MenuBarEventWatcher.swift" \
  "$ROOT_DIR/Sources/MenuBarControlEngine.swift" \
  "$ROOT_DIR/Sources/LiveActivityEngine.swift" \
  "$ROOT_DIR/Sources/UpdateManager.swift" \
  "$ROOT_DIR/Sources/PreferencesView.swift" \
  "$ROOT_DIR/Sources/AppDelegate.swift" \
  -o "$MACOS_DIR/$APP_NAME"

echo "[2/5] Generating native AppIcon.icns..."
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import CoreGraphics

let outDir = CommandLine.arguments[1]
let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, size) in specs {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let inset = s * 0.08
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: s * 0.225, yRadius: s * 0.225)
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.11, green: 0.26, blue: 0.56, alpha: 1.0),
        NSColor(calibratedRed: 0.08, green: 0.16, blue: 0.34, alpha: 1.0),
        NSColor(calibratedRed: 0.05, green: 0.09, blue: 0.19, alpha: 1.0),
    ])!
    gradient.draw(in: bgPath, angle: -55)

    NSGraphicsContext.saveGraphicsState()
    bgPath.addClip()
    let glowRect = NSRect(x: s * 0.08, y: s * 0.50, width: s * 0.84, height: s * 0.48)
    let glow = NSGradient(
        starting: NSColor(calibratedRed: 0.35, green: 0.80, blue: 1.0, alpha: 0.24),
        ending: NSColor(calibratedRed: 0.35, green: 0.80, blue: 1.0, alpha: 0.0)
    )!
    glow.draw(in: NSBezierPath(ovalIn: glowRect), relativeCenterPosition: .zero)
    NSGraphicsContext.restoreGraphicsState()

    NSColor.white.withAlphaComponent(0.22).setStroke()
    bgPath.lineWidth = max(1, s * 0.016)
    bgPath.stroke()

    // Stylized macOS menu bar strip at upper half
    let barX = s * 0.19
    let barW = s * 0.62
    let barH = s * 0.16
    let barY = s * 0.60
    let barRect = NSRect(x: barX, y: barY, width: barW, height: barH)
    let barPath = NSBezierPath(roundedRect: barRect, xRadius: barH * 0.46, yRadius: barH * 0.46)
    NSColor.white.withAlphaComponent(0.92).setFill()
    barPath.fill()

    // Right-side menu bar status dots (two faded hidden, one active sky-blue)
    let dotR = s * 0.032
    let dotY = barY + barH * 0.5
    let dotPositions: [(CGFloat, NSColor)] = [
        (barX + barW * 0.56, NSColor(calibratedRed: 0.55, green: 0.64, blue: 0.78, alpha: 0.35)),
        (barX + barW * 0.71, NSColor(calibratedRed: 0.55, green: 0.64, blue: 0.78, alpha: 0.55)),
        (barX + barW * 0.86, NSColor(calibratedRed: 0.14, green: 0.62, blue: 0.98, alpha: 1.0)),
    ]
    for (cx, color) in dotPositions {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2)).fill()
    }

    // Lower toggle pill representing free hide/show control
    let pillW = s * 0.50
    let pillH = s * 0.22
    let pillX = (s - pillW) * 0.5
    let pillY = s * 0.25
    let pillRect = NSRect(x: pillX, y: pillY, width: pillW, height: pillH)
    let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH * 0.5, yRadius: pillH * 0.5)
    NSGradient(
        starting: NSColor(calibratedRed: 0.28, green: 0.82, blue: 1.0, alpha: 0.98),
        ending: NSColor(calibratedRed: 0.10, green: 0.54, blue: 0.96, alpha: 0.98)
    )!.draw(in: pillPath, angle: -40)

    let knobD = pillH * 0.76
    let knobInset = (pillH - knobD) * 0.5
    let knobRect = NSRect(x: pillRect.maxX - knobD - knobInset, y: pillY + knobInset, width: knobD, height: knobD)
    NSColor.white.setFill()
    NSBezierPath(ovalIn: knobRect).fill()

    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}
SWIFT
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"

echo "[3/5] Writing Info.plist & PkgInfo..."
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"
cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "[4/5] Signing app bundle..."
SIGN_ID="${SIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"VanCats Local Sign"'; then
    SIGN_ID="VanCats Local Sign"
  elif security find-identity -p codesigning 2>/dev/null | grep -q '"VanCats Local Sign"'; then
    SIGN_ID="VanCats Local Sign"
  else
    SIGN_ID="-"
  fi
fi
echo "Using signing identity: $SIGN_ID"
codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "[5/5] Finalizing artifacts..."
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true

if [[ "$MAKE_ZIP" == "1" ]]; then
  ZIP_PATH="$DIST_DIR/${APP_NAME}.zip"
  rm -f "$ZIP_PATH" "${ZIP_PATH}.sha256"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
  shasum -a 256 "$ZIP_PATH" > "${ZIP_PATH}.sha256"
  echo "Created $ZIP_PATH"
fi

if [[ "$MAKE_DMG" == "1" ]]; then
  DMG_PATH="$DIST_DIR/${APP_NAME}.dmg"
  rm -f "$DMG_PATH"
  hdiutil create -volname "$APP_NAME" -srcfolder "$APP_BUNDLE" -ov -format UDZO "$DMG_PATH" >/dev/null
  echo "Created $DMG_PATH"
fi

echo "Build complete: $APP_BUNDLE"
