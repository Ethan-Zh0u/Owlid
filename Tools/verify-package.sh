#!/bin/zsh
# Release checks that do not need a MacBook, SMC, administrator or GUI.
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p .build
tmp=$(mktemp -d "$PWD/.build/package.XXXXXX")
file=dist/Owlid.app.zip
ditto -xk "$file" "$tmp"
app="$tmp/Owlid.app"
dir="$app/Contents"
codesign --verify --deep --strict "$app"
codesign --verify --strict "$dir/MacOS/smc"
plutil -lint "$dir/Info.plist"
python3 -m json.tool "$dir/Resources/DefaultPresets.json" >/dev/null
for name in smc LidControl; do
  [[ "$(lipo -archs "$dir/MacOS/$name")" == arm64 ]]
  [[ -x "$dir/MacOS/$name" && ! -u "$dir/MacOS/$name" ]]
  cmp "dist/Owlid.app/Contents/MacOS/$name" "$dir/MacOS/$name"
done
# Values must fail validation before privilege checking. Run only the
# unpacked, non-setuid binary and never issue a valid write request.
if (( EUID != 0 )); then
  for bad in invalid '' 0 -1 NaN Inf 1200abc 1200.5 30000; do
    if "$dir/MacOS/smc" -w F0Tg "$bad" >"$tmp/error" 2>&1; then exit 1; fi
    grep -qx "ERROR: invalid write value" "$tmp/error"
  done
  rm "$tmp/error"
fi
plutil -lint "$dir/Resources/zh-Hans.lproj/Localizable.strings"
for f in LICENSE NOTICE DefaultPresets.json zh-Hans.lproj/Localizable.strings; do cmp "$f" "$dir/Resources/$f"; done
[[ -s "$dir/Resources/AppIcon.icns" ]]
[[ "$(plutil -extract CFBundleIdentifier raw "$dir/Info.plist")" == local.ethan.LidControl ]]
[[ "$(plutil -extract LSMinimumSystemVersion raw "$dir/Info.plist")" == 13.0 ]]
frames=317
for size in compact regular; do
  for (( i=0; i<frames; i++ )); do [[ -s "$dir/Resources/OwlidV7/$size-$i.png" ]]; done
done
# Fail if stale or personal files slipped into the archive.
[[ "$(find "$tmp" -type f | wc -l | tr -d ' ')" == $((9+2*frames)) ]]
[[ -z "$(find "$tmp" -type l -print)" ]]
swiftc -typecheck LidSensor.swift Tools/LidProbe.swift
(cd dist && shasum -a 256 Owlid.app.zip > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt)
echo "PASS macOS arm64 package $(plutil -extract CFBundleShortVersionString raw "$dir/Info.plist")"
