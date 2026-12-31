#!/bin/bash
# Build and start the separate test copy. It has its own settings and chats.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -f build/dev.pid ] && ps -p "$(cat build/dev.pid)" -o comm= 2>/dev/null | grep -q "Local Models Dev"; then kill "$(cat build/dev.pid)"; sleep 1; fi
DEV=1 ./build.sh 2>&1 | grep -E "error|warning:" || true
"build/Local Models Dev.app/Contents/MacOS/LocalModels" "$@" > build/dev.log 2>&1 &
echo $! > build/dev.pid
sleep 2
ps -p "$(cat build/dev.pid)" -o pid=,comm=
