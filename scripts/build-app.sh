#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
dist_dir="$repo_root/dist"
app="$dist_dir/刷新率开关.app"
arch="$(uname -m)"

mkdir -p "$dist_dir"
if [[ -d "$app" ]]; then
    rm -rf -- "$app"
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

xcrun --sdk macosx swiftc \
    -O \
    -swift-version 5 \
    -target "${arch}-apple-macos14.0" \
    -framework AppKit \
    -framework CoreGraphics \
    -framework CoreVideo \
    "$repo_root/Sources/RefreshSwitch/main.swift" \
    -o "$app/Contents/MacOS/RefreshSwitch"

cp "$repo_root/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$repo_root/LICENSE" "$app/Contents/Resources/LICENSE.txt"
printf 'APPL????' > "$app/Contents/PkgInfo"

plutil -lint "$app/Contents/Info.plist" >/dev/null
codesign --force --deep --sign - --timestamp=none "$app" >/dev/null
codesign --verify --deep --strict "$app"
touch "$app"

print -r -- "Built: $app"
print -r -- "SHA-256: $(shasum -a 256 "$app/Contents/MacOS/RefreshSwitch" | awk '{print $1}')"
