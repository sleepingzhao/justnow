#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
bash macos/build.sh --demo "$@" 2>&1 | tee dist/macos-build.log
