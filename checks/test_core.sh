#!/bin/bash
# Compile and run the data and Markdown checks.
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/build/module-cache"
mkdir -p build
swiftc -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library Models.swift Markdown.swift Hub.swift checks/CoreTests.swift -o build/core-tests
build/core-tests "$PWD/models.json"
