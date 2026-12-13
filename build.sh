#!/bin/zsh
# Builds "build/ESEC.app": the SwiftUI app, the C++ engine (JUCE) it links, and the hidden
# plugin-scanner helper inside it. Also builds the headless tests. Needs only the Command Line Tools + CMake.
set -e
cd "$(dirname "$0")"

APP="build/ESEC.app"
VERSION=$(cat VERSION)

[[ -f third_party/JUCE/CMakeLists.txt ]] || { echo "JUCE is missing: run  git submodule update --init"; exit 1; }

# 1. C++: engine library, scanner helper, tests.
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 > /dev/null
cmake --build build

# 2. Swift app, linked against the engine library. It exports only main: plugins must never see the app's
#    own JUCE symbols (see the visibility note in CMakeLists.txt).
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 \
    -import-objc-header App/Sources/Bridging.h \
    App/Sources/*.swift \
    build/libESECCore.a -lc++ \
    -framework AVFoundation -framework Accelerate -framework AudioToolbox -framework Cocoa \
    -framework CoreAudio -framework CoreAudioKit -framework CoreMIDI -framework Foundation \
    -framework IOKit -framework QuartzCore -framework Security -framework WebKit \
    -Xlinker -weak_framework -Xlinker Metal -Xlinker -weak_framework -Xlinker MetalKit \
    -Xlinker -exported_symbol -Xlinker _main \
    -o build/ESEC

# Core test: the engine core through its C interface, headless (./build/CoreTest).
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 \
    -import-objc-header App/Sources/Bridging.h \
    Tests/CoreTest.swift \
    build/libESECCore.a -lc++ \
    -framework AVFoundation -framework Accelerate -framework AudioToolbox -framework Cocoa \
    -framework CoreAudio -framework CoreAudioKit -framework CoreMIDI -framework Foundation \
    -framework IOKit -framework QuartzCore -framework Security -framework WebKit \
    -Xlinker -weak_framework -Xlinker Metal -Xlinker -weak_framework -Xlinker MetalKit \
    -o build/CoreTest

# 3. App icon (drawn by a script, so there's no binary to keep in the repo).
if [[ ! -f build/AppIcon.icns || Tools/make-icon.swift -nt build/AppIcon.icns ]]; then
  ICONSET=build/AppIcon.iconset
  rm -rf $ICONSET && mkdir -p $ICONSET
  swift Tools/make-icon.swift build/icon-1024.png > /dev/null
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon-1024.png --out $ICONSET/icon_${s}x${s}.png > /dev/null
    sips -z $((s * 2)) $((s * 2)) build/icon-1024.png --out $ICONSET/icon_${s}x${s}@2x.png > /dev/null
  done
  iconutil -c icns $ICONSET -o build/AppIcon.icns
fi

# 4. Bundle.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp build/ESEC "$APP/Contents/MacOS/ESEC"
cp build/AppIcon.icns "$APP/Contents/Resources/"
cp -R "build/ESECScanner_artefacts/Release/ESEC Scanner.app" "$APP/Contents/Helpers/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ESEC</string>
  <key>CFBundleDisplayName</key><string>ESEC</string>
  <key>CFBundleIdentifier</key><string>io.github.megadummitick.esec</string>
  <key>CFBundleExecutable</key><string>ESEC</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>ESEC sends the artist's voice from the interface through the plugin chain to their headphones.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature (not notarized): helper first, then the app around it.
codesign --force --sign - "$APP/Contents/Helpers/ESEC Scanner.app"
codesign --force --sign - "$APP"

echo "\nApp: $(pwd)/$APP"
