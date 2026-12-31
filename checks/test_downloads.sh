#!/bin/bash
# Pause, resume, dropped connections and damaged files, against a local stand-in for Hugging Face.
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/build/module-cache"
mkdir -p build
swiftc -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library Models.swift Hub.swift Downloads.swift checks/DownloadTests.swift -o build/download-tests
python3 - <<'PY'
import subprocess, sys
server = subprocess.Popen([sys.executable, "checks/hub_server.py"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
try:
    code = subprocess.run(["build/download-tests", server.stdout.readline().strip()], timeout=60).returncode
finally:
    server.kill()
sys.exit(code)
PY
