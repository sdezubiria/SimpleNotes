#!/bin/zsh
# Builds SimpleNotes.app next to this script. Usage: ./build.sh [--install]
set -e
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
cd "$(dirname "$0")"
APP=SimpleNotes.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# icon: Assets/AppIcon.icon (new macOS format, white tile + note traced from Assets/sketch.png)
# compiled to Assets.car + AppIcon.icns; falls back to Assets/icon.png on older Xcode
# (actool's icon exporter can't write into Desktop/Documents, so compile in a temp dir and copy)
ICONTMP=$(mktemp -d); cp -R Assets/AppIcon.icon "$ICONTMP/"
if xcrun actool "$ICONTMP/AppIcon.icon" --compile "$ICONTMP" --app-icon AppIcon --platform macosx \
     --minimum-deployment-target 13.0 --output-partial-info-plist "$ICONTMP/partial.plist" >/dev/null 2>&1 \
   && [[ -f "$ICONTMP/Assets.car" ]]; then
  cp "$ICONTMP/Assets.car" "$ICONTMP/AppIcon.icns" "$APP/Contents/Resources/"
else
  ICONSET=$(mktemp -d)/AppIcon.iconset; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s Assets/icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) Assets/icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi
xcrun swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/SimpleNotes" Sources/main.swift
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>SimpleNotes</string>
  <key>CFBundleIdentifier</key><string>local.simplenotes</string>
  <key>CFBundleExecutable</key><string>SimpleNotes</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
EOF
codesign --force -s - "$APP" >/dev/null 2>&1 || true
if [[ "$1" == "--install" ]]; then
  rm -rf "/Applications/$APP" && cp -R "$APP" /Applications/ && echo "Installed to /Applications/$APP"
fi
echo "Built $PWD/$APP"
