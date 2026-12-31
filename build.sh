#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export CLANG_MODULE_CACHE_PATH="$PWD/build/module-cache"
# DEV=1 builds a separate app with its own settings and chats for testing.
name="Local Models${DEV:+ Dev}"
app="$PWD/build/$name.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
if [ -d "$app/Resources/__pycache__" ]; then
    mv "$app/Resources/__pycache__" "$(mktemp -d "$PWD/build/cache.XXXXXX")/old"
fi
cp Info.plist "$app/"
if [ -n "${DEV:-}" ]; then
    plutil -replace CFBundleIdentifier -string local.tyler.LocalModels.dev "$app/Info.plist"
    plutil -replace CFBundleName -string "$name" "$app/Info.plist"
    plutil -insert LMSupport -string "$name" "$app/Info.plist"
fi
cp models.json pi worker.py recall.py api.py manage.py catalog.py "$app/Resources/"
swiftc -O -whole-module-optimization -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library App.swift Models.swift Worker.swift Library.swift Markdown.swift Sidebar.swift Conversation.swift Settings.swift Hub.swift Downloads.swift Discover.swift -o "$app/MacOS/LocalModels"
if [ ! -e "$app/Resources/AppIcon.icns" ] || [ Icon.swift -nt "$app/Resources/AppIcon.icns" ]; then
    mkdir -p build/AppIcon.iconset
    swift Icon.swift
    iconutil -c icns build/AppIcon.iconset -o "$app/Resources/AppIcon.icns"
fi
codesign --force --sign - "$app/.."
codesign --verify --strict "$app/.."
