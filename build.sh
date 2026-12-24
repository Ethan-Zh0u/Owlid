#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p dist
./Artwork/generate.sh
name=Owlid
stage=$(mktemp -d "$PWD/dist/.stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/$name.app"
dir="$app/Contents"
mkdir -p "$dir/MacOS" "$dir/Resources"
cp assets/AppIcon.icns LICENSE NOTICE DefaultPresets.json "$dir/Resources/"
cp -R zh-Hans.lproj "$dir/Resources/"
swift Artwork/Sprites.swift "$dir/Resources/OwlidV7"
clang -target arm64-apple-macos13.0 -Wall -Wextra -O2 smc.c -framework IOKit -framework CoreFoundation -o "$dir/MacOS/smc"
codesign -f -s - "$dir/MacOS/smc"
clang -target arm64-apple-macos13.0 -Wall -Wextra -Wno-deprecated-declarations -O2 -c AuthorizationBridge.c -o "$stage/AuthorizationBridge.o"
swiftc -target arm64-apple-macos13.0 -O Localization.swift Authorization.swift FanControl.swift Monitor.swift SettingsView.swift Desk.swift Backlight.swift LidGlass.swift LidSensor.swift VariableBlurLayer.swift Owl.swift "$stage/AuthorizationBridge.o" -framework Security -o "$dir/MacOS/LidControl"
cat > "$dir/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.ethan.LidControl</string>
<key>CFBundleExecutable</key><string>LidControl</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.7.1</string>
<key>CFBundleVersion</key><string>14</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>LSMultipleInstancesProhibited</key><true/>
</dict></plist>
PLIST
codesign --force -s - "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --keepParent "$app" "$app.zip"
if [[ -e "dist/$name.app" ]]; then mv "dist/$name.app" "$stage/previous.app"; fi
mv "$app" "dist/$name.app" || { mv "$stage/previous.app" "dist/$name.app"; exit 1; }
mv -f "$app.zip" "dist/$name.app.zip"
echo "dist/$name.app"
