#!/bin/zsh
# Builds a universal Release app using the supplied icon.icns.
set -euo pipefail
cd "$(dirname "$0")/.."

icon_work=$(mktemp -d)
trap 'rm -rf "$icon_work"' EXIT
iconutil --convert iconset icon.icns --output "$icon_work/AppIcon.iconset"
icon_assets="ActionReplay/Assets.xcassets/AppIcon.appiconset"
for size in 16 32 128 256 512; do
  cp "$icon_work/AppIcon.iconset/icon_${size}x${size}.png" "$icon_assets/icon_${size}.png"
done
cp "$icon_work/AppIcon.iconset/icon_32x32@2x.png" "$icon_assets/icon_64.png"
cp "$icon_work/AppIcon.iconset/icon_512x512@2x.png" "$icon_assets/icon_1024.png"

xcodegen generate --quiet
xcodebuild -project ActionReplay.xcodeproj -scheme ActionReplay -configuration Release \
  -derivedDataPath .derived -destination 'generic/platform=macOS' \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build -quiet
mkdir -p build
rm -rf "build/Action Replay.app"
ditto ".derived/Build/Products/Release/Action Replay.app" "build/Action Replay.app"
# Keep the original ICNS intact in the final bundle, including its small-size artwork.
cp icon.icns "build/Action Replay.app/Contents/Resources/AppIcon.icns"
# Finder metadata on a supplied icon is not part of the artwork and prevents signing.
xattr -cr "build/Action Replay.app"
signing_identity="${SIGNING_IDENTITY:--}"
mcp_helper="build/Action Replay.app/Contents/MacOS/action-replay-mcp"
# Sign the nested MCP server first; signing the app seals it.
if [[ "$signing_identity" == "-" ]]; then
  codesign --force --sign - "$mcp_helper"
  codesign --force --sign - "build/Action Replay.app"
else
  codesign --force --options runtime --timestamp --sign "$signing_identity" "$mcp_helper"
  codesign --force --options runtime --timestamp --sign "$signing_identity" "build/Action Replay.app"
fi
codesign --verify --deep --strict "build/Action Replay.app"
echo "Built: $(pwd)/build/Action Replay.app"
