#!/bin/zsh
# Build LibraryLens.app. A stable signing identity keeps the Photos / Full Disk Access grants across rebuilds.
set -e
cd "$(dirname "$0")"
APP=build/LibraryLens.app
rm -rf $APP; mkdir -p $APP/Contents/MacOS
cat > $APP/Contents/Info.plist <<'PL'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.m2919.librarylens</string><key>CFBundleName</key><string>LibraryLens</string>
<key>CFBundleExecutable</key><string>LibraryLens</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string><key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPhotoLibraryUsageDescription</key><string>LibraryLens imports photos from your SD card into Photos and checks what is already in your library.</string>
<key>NSRemovableVolumesUsageDescription</key><string>LibraryLens reads photos on your SD card.</string>
<key>NSHighResolutionCapable</key><true/></dict></plist>
PL
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -O -o $APP/Contents/MacOS/LibraryLens Sources/*.swift -framework Photos -framework SwiftUI -lsqlite3
# Signing identity: CODESIGN_ID env var, else the first Apple Development identity in the keychain, else ad-hoc.
ID=${CODESIGN_ID:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}
codesign --force --sign "${ID:--}" $APP
echo built $APP

# Optional: ./build.sh --install copies the app to /Applications
if [ "$1" = "--install" ]; then
  pkill -x LibraryLens 2>/dev/null || true
  rm -rf /Applications/LibraryLens.app && cp -R $APP /Applications/LibraryLens.app
  echo installed /Applications/LibraryLens.app
fi
