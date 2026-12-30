#!/usr/bin/env bash
# Compatible with Apple's /bin/bash 3.2. All paths may contain spaces.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
die() { printf '\nJustNow: %s\n' "$*" >&2; exit 1; }

universal=0
source_build=0
checks=0
demo=0
fixture_requested=0
for arg in "$@"; do
    case "$arg" in
        --universal) universal=1 ;;
        --from-source) source_build=1 ;;
        --check) checks=1 ;;
        --demo) demo=1; fixture_requested=1; checks=1 ;;
        --fixture) fixture_requested=1; checks=1 ;;
        --help|-h)
            echo 'bash macos/build.sh [--check] [--fixture] [--demo] [--universal] [--from-source]'
            echo '  --check        Run the Swift/Rust integration tests on this Mac'
            echo '  --fixture      Also build the native dialog fixture without opening any windows'
            echo '  --demo         Also build and launch the native local test app'
            echo '  --universal    Build JustNow for arm64 and x86_64'
            echo '  --from-source  Rebuild the core with Rust and the locked Cargo dependencies'
            exit 0 ;;
        *) die "未知参数 $arg" ;;
    esac
done

[[ "$(uname -s)" == Darwin ]] || die '需要在 macOS 13 或更高版本上构建 AppKit 应用。'
host=$(uname -m)
case "$host" in arm64|x86_64) ;; *) die "不支持的架构 $host" ;; esac
if ! sdk=$(xcrun --sdk macosx --show-sdk-path 2>/dev/null) || ! xcrun --find swiftc >/dev/null 2>&1; then
    die '请先在终端运行 xcode-select --install，完成安装后重试。'
fi
major=$(sw_vers -productVersion | cut -d. -f1)
[[ "$major" -ge 13 ]] || die '需使用 macOS 13 或更高版本。'
export MACOSX_DEPLOYMENT_TARGET=13.0
identity=${JUSTNOW_SIGN_IDENTITY:--}
archs=("$host")
if [[ "$universal" == 1 ]]; then archs=(arm64 x86_64); fi
if [[ ! -f macos/prebuilt/SHA256SUMS ]]; then source_build=1; fi

printf 'JustNow %s  ·  macOS %s  ·  %s\n' "$(plutil -extract CFBundleShortVersionString raw -o - macos/Resources/Info.plist)" "$(sw_vers -productVersion)" "$host"
xcrun swiftc --version
if [[ "$source_build" == 0 ]]; then
    echo '正在核对 Rust 库和对应的源码…'
    shasum -a 256 -c macos/prebuilt/SHA256SUMS ||
        die '文件与打包时不一致。请重新解压，或安装 Rust 后使用 --from-source。'
else
    if [[ -f "$HOME/.cargo/env" ]]; then source "$HOME/.cargo/env"; fi
    command -v cargo >/dev/null || die '源码构建需要 Rust，请安装 rustup 或使用附带预编译库的完整包。'
    export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$root/target}
    cargo --version
fi

mkdir -p "$root/dist"
stage=$(mktemp -d "$root/dist/.justnow-build.XXXXXXXX")
cleanup() {
    if [[ "$stage" == "$root/dist/.justnow-build."* && -d "$stage" ]]; then
        rm -rf -- "$stage"
    fi
}
trap cleanup EXIT
common=(-swift-version 5 -parse-as-library -sdk "$sdk" -I "$root/crates/justnow-core/include")
frameworks=(-framework AppKit -framework SwiftUI -framework ApplicationServices
            -framework ServiceManagement -framework ImageIO -framework CoreGraphics)
app="$stage/JustNow.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp macos/Resources/Info.plist "$app/Contents/"
cp macos/Resources/JustNow.icns "$app/Contents/Resources/"
resources="$app/Contents/Resources"
cp LICENSE "$resources/LICENSE.txt"
if [[ "$source_build" == 1 ]]; then
    # Match the license notices to the locked dependencies and the actual toolchain.
    cp licenses/core-dependencies.txt "$resources/NOTICE.txt"
    sysroot=$(rustc --print sysroot)
    rust_notice="$sysroot/share/doc/rust/COPYRIGHT-library.html"
    if [[ ! -f "$rust_notice" ]]; then rust_notice="$sysroot/share/doc/rust/COPYRIGHT.html"; fi
    [[ -f "$rust_notice" ]] || die '请先安装当前 Rust 工具链的 rust-docs 组件，以打包匹配的标准库许可证。'
    cp "$rust_notice" "$resources/Rust-licenses.html"
else
    cp macos/prebuilt/NOTICE.txt macos/prebuilt/Rust-licenses.html "$resources/"
fi
plutil -lint "$app/Contents/Info.plist"
bins=()
for arch in "${archs[@]}"; do
    echo "正在构建 ${arch}…"
    triple=x86_64-apple-darwin
    if [[ "$arch" == arm64 ]]; then triple=aarch64-apple-darwin; fi
    lib="$root/macos/prebuilt/$arch/libjustnow_core.a"
    if [[ "$source_build" == 1 ]]; then
        cargo build --release --locked -p justnow-core --features ffi --target "$triple"
        lib="$CARGO_TARGET_DIR/$triple/release/libjustnow_core.a"
    fi
    [[ -f "$lib" ]] || die "找不到 $lib"
    xcrun lipo "$lib" -verify_arch "$arch"
    flags=("${common[@]}" -target "$arch-apple-macosx13.0")
    if [[ "$checks" == 1 && "$arch" == "$host" ]]; then
        echo '正在运行本机 Swift ↔ Rust 测试…'
        xcrun swiftc "${flags[@]}" macos/Sources/Shared/*.swift macos/Sources/Automation/*.swift \
            macos/Tests/PortableTests.swift macos/Tests/AccessibilityTests.swift \
            "$lib" -o "$stage/PortableTests"
        "$stage/PortableTests"
        xcrun swiftc "${flags[@]}" macos/Sources/Shared/Core.swift macos/Sources/Shared/{DialogPolicy,Selection}.swift \
            macos/Sources/JustNow/FolderAccess.swift macos/Sources/JustNow/ClipboardImage.swift \
            macos/Sources/JustNow/History.swift macos/Tests/NativeTests.swift "$lib" -framework AppKit -framework ImageIO \
            -framework CoreGraphics -o "$stage/NativeTests"
        "$stage/NativeTests"
    fi
    xcrun swiftc "${flags[@]}" -O -module-name JustNowApp -import-objc-header macos/Sources/JustNow/AppKitCompatibility.h \
        macos/Sources/Shared/*.swift macos/Sources/Automation/*.swift macos/Sources/JustNow/*.swift \
        "$lib" "${frameworks[@]}" -Xlinker -dead_strip -o "$stage/JustNow-$arch"
    bins+=("$stage/JustNow-$arch")
done
if [[ "$universal" == 1 ]]; then
    xcrun lipo -create "${bins[@]}" -output "$app/Contents/MacOS/JustNow"
else
    cp "${bins[0]}" "$app/Contents/MacOS/JustNow"
fi
chmod +x "$app/Contents/MacOS/JustNow"
xcrun lipo -archs "$app/Contents/MacOS/JustNow"

sign_bundle() {
    # The linker may retain N_OSO debug-map entries that contain absolute
    # paths to the Rust archive (and thus the developer's home directory).
    # Strip debug metadata before signing both release and fixture bundles.
    local executable
    executable=$(plutil -extract CFBundleExecutable raw -o - "$1/Contents/Info.plist")
    xcrun strip -S "$1/Contents/MacOS/$executable"
    codesign --force --options runtime --timestamp=none --sign "$identity" "$1"
    codesign --verify --strict --verbose=2 "$1"
}
publish_bundle() {
    local name=$1 expected=$2 out="$root/dist/$1.app"
    if [[ -e "$out" || -L "$out" ]]; then
        [[ -d "$out" && ! -L "$out" ]] || die "输出路径不是应用目录 $out"
        [[ "$(plutil -extract CFBundleIdentifier raw -o - "$out/Contents/Info.plist")" == "$expected" ]] ||
            die "已有同名的其他应用，未替换 $out"
        if pgrep -x "$name" >/dev/null; then die "请先退出正在运行的 ${name}，再重新构建。"; fi
        mv "$out" "$stage/previous-$name.app"
    fi
    if ! mv "$stage/$name.app" "$out"; then
        if [[ -d "$stage/previous-$name.app" ]]; then mv "$stage/previous-$name.app" "$out"; fi
        die "无法写入 $out"
    fi
    echo "已生成 $out"
}
sign_bundle "$app"
if [[ "$fixture_requested" == 1 ]]; then
    fixture="$stage/JustNowTest.app"
    mkdir -p "$fixture/Contents/MacOS"
    cp macos/Tests/Fixture.plist "$fixture/Contents/Info.plist"
    plutil -lint "$fixture/Contents/Info.plist"
    xcrun swiftc "${common[@]}" -target "$host-apple-macosx13.0" -O \
        macos/Tests/DialogFixture.swift -framework AppKit -framework SwiftUI \
        -o "$fixture/Contents/MacOS/JustNowTest"
    sign_bundle "$fixture"
    publish_bundle JustNowTest app.justnow.fixture
fi
publish_bundle JustNow app.justnow.macos
if [[ "$demo" == 1 ]]; then
    open "$root/dist/JustNowTest.app"
    open "$root/dist/JustNow.app"
    echo '在菜单栏打开 JustNow 设置。另可在浏览器打开 macos/Tests/upload.html 测试本地文件选择。'
fi
