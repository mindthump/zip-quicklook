#!/usr/bin/env bash
# Build, sign, notarize and package a release in dist/. Nothing is uploaded except to Apple's notary service.
# Needs a Developer ID Application certificate and a notarytool profile; see Releasing in README.md.
#   ./release.sh                   build, sign, submit, wait for Apple, staple, package
#   ./release.sh --resume <id>     wait for an earlier submission of the same build, then staple and package
set -euo pipefail
cd "$(dirname "$0")"

PROFILE=zip-quicklook
BUILD="$PWD/build/release"
APP="$BUILD/Build/Products/Release/ZipQuickLook.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

die() { echo "release.sh: $*" >&2; exit 1; }
# Runs a command, killing it after $1 seconds; macOS has no timeout(1).
limit() { perl -e 'alarm shift; exec @ARGV or die "$!\n"' "$@"; }

id=
case "${1:-}" in
    --resume) id=${2:-}; [[ -n $id ]] || die "usage: ./release.sh --resume <submission id>" ;;
    "") ;;
    *) die "usage: ./release.sh [--resume <submission id>]" ;;
esac

command -v xcodegen >/dev/null || die "XcodeGen isn't on your PATH. Run ./build.sh once to install it."

# A line looks like:   1) <SHA-1> "Developer ID Application: Name (TEAMID)"
identity=$(security find-identity -v -p codesigning | grep -m1 '"Developer ID Application: ' || true)
[[ $identity =~ ([0-9A-F]{40}).*\(([A-Z0-9]{10})\)\" ]] ||
    die "no Developer ID Application certificate. Create one in Xcode > Settings > Accounts > Manage Certificates."
hash=${BASH_REMATCH[1]} team=${BASH_REMATCH[2]}

xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null ||
    die "the notarytool profile '$PROFILE' doesn't work. Set it up with:
  xcrun notarytool store-credentials $PROFILE --apple-id <your Apple ID> --team-id $team"

tmp=$(mktemp -d)
cleanup() {
    rm -rf "${tmp:?}"
    # xcodebuild registers what it builds; don't let that copy replace the installed extension.
    # The build itself stays, so that --resume can staple it.
    pluginkit -r "$APP/Contents/PlugIns/ZipPreview.appex" 2>/dev/null || true
    "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
}
trap cleanup EXIT

if [[ -z $id ]]; then
echo "==> Building for Intel and Apple silicon"
xcodegen generate --quiet
rm -rf "${BUILD:?}"
xcodebuild -project ZipQuickLook.xcodeproj -scheme ZipQuickLook -configuration Release \
    -destination generic/platform=macOS -derivedDataPath "$BUILD" -quiet build \
    CODE_SIGN_IDENTITY="$hash" DEVELOPMENT_TEAM="$team" OTHER_CODE_SIGN_FLAGS=--timestamp

for binary in "$APP/Contents/MacOS/ZipQuickLook" "$APP/Contents/PlugIns/ZipPreview.appex/Contents/MacOS/ZipPreview"; do
    lipo "$binary" -verify_arch arm64 x86_64 || die "$binary isn't universal"
done
codesign --verify --deep --strict "$APP"

echo "==> Sending to Apple for notarization"
ditto -c -k --keepParent "$APP" "$tmp/submit.zip"
limit 1800 xcrun notarytool submit "$tmp/submit.zip" --keychain-profile "$PROFILE" --no-wait --output-format plist > "$tmp/submit.plist" ||
    { cat "$tmp/submit.plist" >&2; die "the upload failed"; }
id=$(plutil -extract id raw "$tmp/submit.plist")
else
    [[ -d $APP ]] || die "there's no build in $BUILD to resume. Run ./release.sh to make a new one."
fi

# notarytool's own --wait has stalled for 20 minutes after Apple had finished, so poll with limits instead.
echo "==> Waiting for Apple (submission $id, usually a few minutes)"
deadline=$((SECONDS + 1800))
while true; do
    status=$(limit 120 xcrun notarytool info "$id" --keychain-profile "$PROFILE" --output-format plist 2>/dev/null |
        plutil -extract status raw - 2>/dev/null || echo "unknown (no answer)")
    case $status in
        Accepted) break ;;
        Invalid | Rejected)
            limit 120 xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
            die "Apple didn't accept the app: $status" ;;
    esac
    ((SECONDS < deadline)) || die "still $status after 30 minutes. To carry on later: ./release.sh --resume $id"
    echo "    $status"
    sleep 30
done

# The ticket can take a moment to reach the stapling service. Stapling also fails if this build isn't the one submitted.
for attempt in 1 2 3 4 5; do
    limit 120 xcrun stapler staple "$APP" && break
    ((attempt < 5)) || die "couldn't staple the ticket. Try again later: ./release.sh --resume $id"
    sleep 20
done

echo "==> Packaging"
version=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
zip="dist/ZipQuickLook-$version.zip"
mkdir -p dist
rm -f "$zip"
# Without extended attributes, which would become "._" files and break the signature for some unzip tools.
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$tmp/release.zip"
# Check what people will actually unpack before putting it in dist/.
unzip -q "$tmp/release.zip" -d "$tmp/check"
codesign --verify --deep --strict "$tmp/check/ZipQuickLook.app"
spctl -a -vv -t exec "$tmp/check/ZipQuickLook.app" 2>&1 | tee /dev/stderr | grep -q "source=Notarized Developer ID" ||
    die "Gatekeeper doesn't accept the packaged app as notarized"
mv "$tmp/release.zip" "$zip"
rm -rf "${BUILD:?}"
shasum -a 256 "$zip"
