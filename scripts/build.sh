#!/usr/bin/env bash
# Run under WSL with the Windows GNU target installed.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -f "$HOME/.cargo/env" ]]; then source "$HOME/.cargo/env"; fi
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$HOME/.cache/justnow-target}"
target=x86_64-pc-windows-gnu
cargo build --release --locked --target "$target"
mkdir -p dist
cp "$CARGO_TARGET_DIR/$target/release/justnow.exe" dist/JustNow.exe
echo "Built dist/JustNow.exe"
