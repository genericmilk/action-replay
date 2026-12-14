#!/bin/zsh
# Builds a drag-to-Applications disk image. Finder must be available to save its layout.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" != "--skip-build" ]]; then
  ./scripts/build.sh
fi

app="$(pwd)/build/Action Replay.app"
[[ -d "$app" ]] || { echo "Build the app first." >&2; exit 1; }
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
output="$(pwd)/build/Action-Replay-${version}.dmg"
work=$(mktemp -d /private/tmp/action-replay-dmg.XXXXXX)
mount="$work/volume"
attached=false
cleanup() {
  if $attached; then
    hdiutil detach "$mount" -quiet || { echo "Temporary image remains mounted at $mount" >&2; return; }
  fi
  rm -rf "$work"
}
trap cleanup EXIT

mkdir -p packaging
swift scripts/make-dmg-background.swift "$(pwd)/packaging"
tiffutil -cathidpicheck packaging/dmg-background.png packaging/dmg-background@2x.png \
  -out packaging/dmg-background.tiff >/dev/null

mkdir -p "$work/staging/.background"
ditto "$app" "$work/staging/Action Replay.app"
ln -s /Applications "$work/staging/Applications"
cp packaging/dmg-background.tiff "$work/staging/.background/background.tiff"

hdiutil create -quiet -volname "Action Replay" -fs HFS+ -format UDRW \
  -srcfolder "$work/staging" "$work/layout.dmg"
hdiutil attach -quiet -readwrite -noverify -noautoopen -mountpoint "$mount" "$work/layout.dmg"
attached=true

osascript - "$mount" <<'APPLESCRIPT'
on run arguments
  set mountPath to item 1 of arguments
  tell application "Finder"
    set imageFolder to POSIX file mountPath as alias
    open imageFolder
    set imageWindow to container window of imageFolder
    set current view of imageWindow to icon view
    set toolbar visible of imageWindow to false
    set statusbar visible of imageWindow to false
    set sidebar width of imageWindow to 0
    set bounds of imageWindow to {180, 150, 900, 638}
    set options to icon view options of imageWindow
    set arrangement of options to not arranged
    set icon size of options to 128
    set text size of options to 13
    set background picture of options to file ".background:background.tiff" of imageFolder
    set position of item "Action Replay.app" of imageFolder to {205, 239}
    set position of item "Applications" of imageFolder to {515, 239}
    update imageFolder without registering applications
    delay 2
    try
      close container window of imageFolder
    end try
    delay 1
  end tell
end run
APPLESCRIPT

[[ -f "$mount/.DS_Store" ]] || { echo "Finder did not save the installer layout." >&2; exit 1; }
# Apply the volume icon after Finder saves its folder metadata.
cp -X icon.icns "$mount/.VolumeIcon.icns"
xcrun SetFile -a C "$mount"
sync
hdiutil detach -quiet "$mount"
attached=false
hdiutil convert -quiet "$work/layout.dmg" -format UDZO -imagekey zlib-level=9 -o "$output" -ov
if [[ "${SIGNING_IDENTITY:--}" != "-" ]]; then
  codesign --force --timestamp --sign "$SIGNING_IDENTITY" "$output"
fi
hdiutil verify "$output"
echo "Built: $output"
