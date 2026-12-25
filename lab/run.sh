#!/bin/bash
# สร้างแอปทดลองแบบไม่ใช้โปรเจกต์ Xcode แล้วรันทีละแบบในตัวจำลองที่เปิดอยู่: lab/run.sh <udid> <out>
D=$1; O=$2; cd "$(dirname "$0")"; mkdir -p Lab.app "$O"
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library -O -target $(uname -m)-apple-ios18.0-simulator -sdk "$SDK" lab.swift -o Lab.app/Lab > "$O/lab-build.txt" 2>&1 || { cat "$O/lab-build.txt"; exit 1; }
cat > Lab.app/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.tonnamlevelup.lab</string><key>CFBundleExecutable</key><string>Lab</string><key>CFBundleName</key><string>Lab</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>1</string><key>CFBundleVersion</key><string>1</string><key>MinimumOSVersion</key><string>18.0</string><key>UILaunchScreen</key><dict/><key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict><key>NSCameraUsageDescription</key><string>lab</string></dict></plist>
P
codesign -s - --force Lab.app; xcrun simctl install "$D" Lab.app
for m in late early second secondlate offwindow used renderer; do
  SIMCTL_CHILD_LAB=$m xcrun simctl launch --terminate-running-process --console-pty "$D" com.tonnamlevelup.lab > "$O/lab-$m.log" 2>&1 & sleep 9
  echo "== $m"; grep -a "LAB\|atal\|rror" "$O/lab-$m.log" | head -12
done > "$O/lab.txt" 2>&1
xcrun simctl terminate "$D" com.tonnamlevelup.lab 2>/dev/null; cat "$O/lab.txt"
