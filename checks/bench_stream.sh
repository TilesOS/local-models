#!/bin/bash
# Time the reply view as a long answer streams in. Give a folder to also save pictures of the result.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/checks
swiftc -O -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library Markdown.swift checks/StreamBench.swift -o build/checks/stream
build/checks/stream "$@"
