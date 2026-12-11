#!/bin/zsh
# Build PhotoFerry.app. A stable signing identity keeps the Photos / Full Disk Access grants across rebuilds.
set -e
cd "$(dirname "$0")"
APP=build/PhotoFerry.app
rm -rf $APP; mkdir -p $APP/Contents/MacOS
cat > $APP/Contents/Info.plist <<'PL'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.m2919.photoferry</string><key>CFBundleName</key><string>PhotoFerry</string>
<key>CFBundleExecutable</key><string>PhotoFerry</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string><key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPhotoLibraryUsageDescription</key><string>PhotoFerry imports photos from your SD card into Photos and checks what is already in your library.</string>
<key>NSRemovableVolumesUsageDescription</key><string>PhotoFerry reads photos on your SD card.</string>
<key>NSHighResolutionCapable</key><true/></dict></plist>
PL
swiftc -swift-version 5 -O -o $APP/Contents/MacOS/PhotoFerry Sources/*.swift -framework Photos -framework SwiftUI -lsqlite3
# Signing identity: CODESIGN_ID env var, else the first Apple Development identity in the keychain, else ad-hoc.
ID=${CODESIGN_ID:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}
codesign --force --sign "${ID:--}" $APP
echo built $APP

# Optional: ./build.sh --install copies the app to /Applications
if [ "$1" = "--install" ]; then
  pkill -x PhotoFerry 2>/dev/null || true
  rm -rf /Applications/PhotoFerry.app && cp -R $APP /Applications/PhotoFerry.app
  echo installed /Applications/PhotoFerry.app
fi
