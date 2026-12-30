#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ -f "$HOME/.cargo/env" ]]; then source "$HOME/.cargo/env"; fi
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/target}"
export MACOSX_DEPLOYMENT_TARGET=13.0
cargo test --locked -p justnow-core --features ffi
cargo build --locked -p justnow-core --features ffi
mkdir -p "$CARGO_TARGET_DIR/justnow-tests"
swiftc -swift-version 5 -parse-as-library -I crates/justnow-core/include \
    macos/Sources/Shared/*.swift macos/Sources/Automation/*.swift \
    macos/Tests/PortableTests.swift macos/Tests/AccessibilityTests.swift \
    "$CARGO_TARGET_DIR/debug/libjustnow_core.a" -o "$CARGO_TARGET_DIR/justnow-tests/portable"
"$CARGO_TARGET_DIR/justnow-tests/portable"
