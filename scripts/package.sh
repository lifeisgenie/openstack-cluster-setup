#!/bin/bash
# dist/OpenStack-Cluster-Setup-<버전>.dmg 를 만든다. Apple Silicon과 Intel 모두 지원한다.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-0.1.0}"
APP="OpenStack Cluster Setup"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
pids=()
for a in arm64 x86_64; do
  swift build -c release --product ClusterSetup --triple "$a-apple-macosx14.0" --scratch-path ".build/release-$a" >"$W/$a.log" 2>&1 & pids+=($!)
done
mkdir "$W/icon.iconset" "$W/root"
swift scripts/icon.swift "$W/icon.iconset"
for p in "${pids[@]}"; do wait "$p" || { cat "$W"/*.log; exit 1; }; done
C="$W/root/$APP.app/Contents"
mkdir -p "$C/MacOS" "$C/Resources"
lipo -create .build/release-{arm64,x86_64}/release/ClusterSetup -output "$C/MacOS/ClusterSetup"
iconutil -c icns "$W/icon.iconset" -o "$C/Resources/AppIcon.icns"
cat > "$C/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ClusterSetup</string>
<key>CFBundleIdentifier</key><string>io.github.lifeisgenie.openstack-cluster-setup</string>
<key>CFBundleName</key><string>$APP</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>CFBundleDevelopmentRegion</key><string>ko</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>사내 물리 서버와 VM에 SSH로 접속합니다.</string>
</dict></plist>
P
# 개발자 인증서가 있으면 SIGN_ID로 넘긴다. 없으면 임시 서명한다.
codesign --force --sign "${SIGN_ID:--}" "$W/root/$APP.app"
ln -s /Applications "$W/root/Applications"
mkdir -p dist
hdiutil create -quiet -ov -volname "$APP" -srcfolder "$W/root" -format UDZO "dist/OpenStack-Cluster-Setup-$VERSION.dmg"
ls -lh dist/*.dmg
