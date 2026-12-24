#!/bin/zsh
# Read-only. Do not use caffeinate during this check.
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p .build
tmp=$(mktemp -d "$PWD/.build/lid.XXXXXX")
app="${OWLID_APP:-/Applications/Owlid.app}"
[[ -x "$app/Contents/MacOS/smc" ]] || { echo "Owlid was not found at $app" >&2; exit 2; }
swiftc LidSensor.swift Tools/LidProbe.swift -o "$tmp/LidProbe"
echo "Writing samples to $tmp/live.csv" >&2
"$tmp/LidProbe" "$app" "${1:-120}" | tee "$tmp/live.csv"
