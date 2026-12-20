#!/usr/bin/env bash
# Build Zip Quick Look, install it in ~/Applications, and register the Quick Look extension.
# The result is signed ad hoc, for this Mac; release.sh makes the version to distribute.
# Needs Xcode. Installs XcodeGen into ~/.local if it isn't already on PATH.
set -euo pipefail
cd "$(dirname "$0")"

APP=ZipQuickLook.app
DEST="$HOME/Applications"
BUILT="build/Build/Products/Release/$APP"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

xcodegen_bin() {
    if command -v xcodegen >/dev/null; then command -v xcodegen; return; fi
    local home="$HOME/.local/share/xcodegen"
    if [[ ! -x "$home/bin/xcodegen" ]]; then
        echo "==> Installing XcodeGen into $home" >&2
        local tmp; tmp=$(mktemp -d)
        curl -fsSL -o "$tmp/xcodegen.zip" \
            https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip
        unzip -q "$tmp/xcodegen.zip" -d "$tmp"
        mkdir -p "$home" "$HOME/.local/bin"
        cp -R "$tmp/xcodegen/." "$home/"
        # A wrapper, not a symlink: run through a symlink, XcodeGen can't find its SettingPresets.
        rm -f "$HOME/.local/bin/xcodegen"
        printf '#!/bin/sh\nexec "%s" "$@"\n' "$home/bin/xcodegen" > "$HOME/.local/bin/xcodegen"
        chmod +x "$HOME/.local/bin/xcodegen"
        rm -rf "$tmp"
    fi
    echo "$home/bin/xcodegen"
}

echo "==> Generating Xcode project"
"$(xcodegen_bin)" generate --quiet

echo "==> Building"
xcodebuild -project ZipQuickLook.xcodeproj -scheme ZipQuickLook -configuration Release \
    -destination generic/platform=macOS \
    -derivedDataPath build -quiet build

echo "==> Installing into $DEST"
mkdir -p "$DEST"
rm -rf "${DEST:?}/$APP"
ditto "$BUILT" "$DEST/$APP"
# xcodebuild registers its own copy, which would win over the installed one, so drop it.
pluginkit -r "$BUILT/Contents/PlugIns/ZipPreview.appex" || true
"$LSREGISTER" -u "$PWD/$BUILT" || true
rm -rf "${BUILT:?}"

echo "==> Registering the extension"
"$LSREGISTER" -f "$DEST/$APP"
pluginkit -a "$DEST/$APP/Contents/PlugIns/ZipPreview.appex"
pluginkit -e use -i io.github.mindthump.zipquicklook.preview || true
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true

echo "==> Registered Quick Look extensions for this app:"
pluginkit -mv -p com.apple.quicklook.preview | grep -i zipquicklook || echo "   (not listed yet; open $DEST/$APP once)"
echo "Done. Select a .zip in Finder and press Space, or run: qlmanage -p some.zip"
