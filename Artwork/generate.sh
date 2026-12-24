#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build/AppIcon.iconset assets
swift Artwork/Icon.swift
iconutil -c icns .build/AppIcon.iconset -o assets/AppIcon.icns
