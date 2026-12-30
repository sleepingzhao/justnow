#!/usr/bin/env bash
# SDK-free linkage sanity check for Linux release hosts. The native --check
# build is still required to resolve libSystem and run on a Mac.
set -euo pipefail
cd "$(dirname "$0")/../.."
shasum -a 256 -c macos/prebuilt/SHA256SUMS
ld="$(rustc --print sysroot)/lib/rustlib/$(rustc -vV | sed -n 's/^host: //p')/bin/rust-lld"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
for arch in arm64 x86_64; do
    lib="macos/prebuilt/$arch/libjustnow_core.a"
    clang -target "$arch-apple-macos13.0" -ffreestanding -Wall -Wextra -Werror \
        -I crates/justnow-core/include -x c -c -o "$work/api.o" - <<'C'
#include "JustNowCore.h"
int main(void) {
    JNRecent *scan = jn_recent_new();
    jn_recent_add(scan, "/nonexistent", "test");
    jn_string_free(jn_recent_label(scan, 0));
    jn_string_free(jn_recent_path(scan, 0));
    jn_string_free(jn_recent_age(scan, 0));
    size_t n = jn_recent_count(scan);
    jn_recent_free(scan);
    jn_string_free(jn_save_premultiplied_rgba(1, 1, NULL, 0));
    jn_cleanup();
    return n || jn_max_pixels() != 40000000;
}
C
    "$ld" -flavor darwin -arch "$arch" -platform_version macos 13.0 13.0 -dead_strip \
        -undefined dynamic_lookup "$work/api.o" "$lib" -o "$work/api"
    llvm-objdump --syms "$work/api" > "$work/symbols"
    grep -E ' [gG] +F __TEXT,__text _jn_' "$work/symbols" | awk '{print $NF}' | sort > "$work/resolved"
    grep -Eo 'jn_[a-z_0-9]+\(' crates/justnow-core/include/JustNowCore.h |
        sed 's/^/_/;s/($//' | sort -u > "$work/expected"
    diff -u "$work/expected" "$work/resolved"
    echo "PASS $arch · $(wc -l < "$work/resolved") C API symbols linked"
    file "$work/api"
done
