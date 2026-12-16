#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=$(Scripts/version.sh)
source Scripts/swift-env.sh
options=(--disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security)
swift build "${options[@]}" --configuration release --product MacNetViewer
# Sign before Finder can add metadata to the bundle in a synced project folder.
stage="$(mktemp -d -t MacNetViewer)"
trap 'rm -rf "$stage"' EXIT
app="$stage/MacNetViewer.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
else
    mkdir -p .build/AppIcon.iconset
    swift Scripts/Icon.swift .build/AppIcon.iconset
    iconutil -c icns .build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
fi
cp Resources/Info.plist "$app/Contents/Info.plist"
install -m 755 .build/release/MacNetViewer "$app/Contents/MacOS/MacNetViewer"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
ditto --norsrc --noextattr "$app" "$PWD/MacNetViewer.app"
codesign --verify "$PWD/MacNetViewer.app"
echo "Built $PWD/MacNetViewer.app $version"
