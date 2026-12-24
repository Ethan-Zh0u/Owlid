#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build
tmp=$(mktemp -d "$PWD/.build/checks.XXXXXX")
export FANCONTROL_CONFIG_DIR="$tmp/config"
flags=()
case "$#" in
  0) ;;
  1) [[ "$1" == --mock ]] || exit 2; flags=(-D MOCK_HARDWARE) ;;
  *) exit 2 ;;
esac
[[ -s assets/AppIcon.icns ]] || ./Artwork/generate.sh
cp assets/AppIcon.icns DefaultPresets.json "$tmp/"
cp -R zh-Hans.lproj "$tmp/"
swift Artwork/Sprites.swift "$tmp/OwlidV7"
clang -O2 smc.c -framework IOKit -framework CoreFoundation -o "$tmp/smc"
swiftc -target arm64-apple-macos13.0 -D CHECKS "${flags[@]}" Localization.swift FanControl.swift Monitor.swift SettingsView.swift Desk.swift Backlight.swift LidGlass.swift LidSensor.swift VariableBlurLayer.swift Owl.swift Checks.swift -o "$tmp/Checks"
"$tmp/Checks"
