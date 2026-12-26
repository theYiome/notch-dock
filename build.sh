#!/bin/zsh
# Runs the placement tests and builds "build/Notch Dock.app".
set -e
cd "${0:a:h}"; mkdir -p build
A="build/Notch Dock.app/Contents"; mkdir -p "$A/MacOS" "$A/Resources"; cp Icon/AppIcon.icns "$A/Resources/"
swiftc Sources/{Layout,SkyLight,Windows,DockPins,Files}.swift Tests/main.swift -o build/tests & t=$!
swiftc -O -swift-version 5 Sources/*.swift -o "$A/MacOS/NotchDock" & b=$!
wait $t; wait $b
./build/tests
cat > "$A/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.notchdock</string>
<key>CFBundleName</key><string>Notch Dock</string>
<key>CFBundleExecutable</key><string>NotchDock</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.11</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSDownloadsFolderUsageDescription</key><string>Shows your downloads and saves files you drop on the Downloads icon.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Shows a folder you pinned.</string>
<key>NSDesktopFolderUsageDescription</key><string>Shows a folder you pinned.</string>
<key>NSRemovableVolumesUsageDescription</key><string>Shows a folder you pinned.</string>
<key>NSNetworkVolumesUsageDescription</key><string>Shows a folder you pinned.</string>
<key>NSAppleEventsUsageDescription</key><string>Asks Finder to empty the Trash when you choose Empty Trash.</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign - "build/Notch Dock.app"
echo built
