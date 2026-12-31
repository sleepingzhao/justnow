#!/usr/bin/env bash
# Archive the built app without altering its signature or user settings.
set -euo pipefail
cd "$(dirname "$0")/.."
app=dist/JustNow.app
plist=$app/Contents/Info.plist
version=$(plutil -extract CFBundleShortVersionString raw -o - "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
arch=$(lipo -archs "$app/Contents/MacOS/JustNow")
case "$arch" in
    "arm64 x86_64"|"x86_64 arm64") arch=universal ;;
    arm64|x86_64) ;;
    *) echo "Unsupported architecture '$arch'" >&2; exit 2 ;;
esac
zip="JustNow-macOS-$arch-$version.zip"
stage=$(mktemp -d dist/.justnow-zip.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
codesign --verify --deep --strict "$app"
[[ -s "$app/Contents/Resources/LICENSE" || -s "$app/Contents/Resources/LICENSE.txt" ]]
ditto -c -k --keepParent --norsrc --noextattr "$app" "$stage/$zip"
mkdir "$stage/unpacked"
ditto -x -k "$stage/$zip" "$stage/unpacked"
restored="$stage/unpacked/JustNow.app"
codesign --verify --deep --strict "$restored"
cmp "$app/Contents/MacOS/JustNow" "$restored/Contents/MacOS/JustNow"
"$restored/Contents/MacOS/JustNow" --self-test
(cd "$stage" && shasum -a 256 "$zip" > "$zip.sha256")
mv "$stage/$zip" "$stage/$zip.sha256" dist/
printf 'Ready: %s\n' "dist/$zip"
