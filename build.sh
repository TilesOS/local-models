#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export CLANG_MODULE_CACHE_PATH="$PWD/build/module-cache"
app="$PWD/build/Local Models.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
if [ -d "$app/Resources/__pycache__" ]; then
    mv "$app/Resources/__pycache__" "$(mktemp -d "$PWD/build/cache.XXXXXX")/old"
fi
cp Info.plist "$app/"
cp models.json pi worker.py manage.py "$app/Resources/"
swiftc -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library App.swift Library.swift Settings.swift -o "$app/MacOS/LocalModels"
if [ ! -e "$app/Resources/AppIcon.icns" ] || [ Icon.swift -nt "$app/Resources/AppIcon.icns" ]; then
    mkdir -p build/AppIcon.iconset
    swift Icon.swift
    iconutil -c icns build/AppIcon.iconset -o "$app/Resources/AppIcon.icns"
fi
codesign --force --sign - "$app/.."
codesign --verify --strict "$app/.."
