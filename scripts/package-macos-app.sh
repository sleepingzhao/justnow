#!/usr/bin/env bash
# Archive the built app without altering its signature or user settings.
set -euo pipefail
cd "$(dirname "$0")/.."
app=dist/JustNow.app
plist=$app/Contents/Info.plist
version=$(plutil -extract CFBundleShortVersionString raw -o - "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
arch=$(lipo -archs "$app/Contents/MacOS/JustNow")
[[ "$arch" = arm64 ]] || { echo "Refusing to label '$arch' Apple Silicon" >&2; exit 2; }
zip="JustNow-macOS-arm64-$version.zip"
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
