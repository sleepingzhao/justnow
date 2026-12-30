#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -f "$HOME/.cargo/env" ]]; then source "$HOME/.cargo/env"; fi
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$HOME/.cache/justnow-target}"
target=x86_64-pc-windows-gnu
cargo fmt --all --check
cargo clippy --workspace --locked --target "$target" --all-targets -- -D warnings
cargo test --workspace --locked --target "$target"
