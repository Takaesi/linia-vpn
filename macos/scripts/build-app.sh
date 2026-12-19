#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
destination="${1:-"$project/build"}"
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
stage="$(mktemp -d /private/tmp/linia-build.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT

export CLANG_MODULE_CACHE_PATH="$project/.cache/clang"
export SWIFT_MODULECACHE_PATH="$project/.cache/swift"
build="$(swift build --disable-sandbox --package-path "$project" -c release --show-bin-path)"
swift build --disable-sandbox --package-path "$project" -c release

app="$stage/Линия VPN.app"
engine="${LINIA_MIHOMO_DIR:-"$project/.cache/mihomo"}"
/bin/bash "$project/scripts/fetch-engine.sh" "$engine"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources/Mihomo"
cp -X "$build/Linia" "$app/Contents/MacOS/Linia"
cp -X "$build/LiniaTunnel" "$app/Contents/Helpers/LiniaTunnel"
/usr/bin/gzip -dc "$engine/mihomo-darwin-arm64-go122-v1.19.33.gz" >"$app/Contents/Helpers/Mihomo"
chmod 755 "$app/Contents/Helpers/Mihomo"
cp -X "$engine/Mihomo-LICENSE.txt" "$engine/mihomo-v1.19.33-source.tar.gz" "$app/Contents/Resources/Mihomo/"
cp -X "$project/scripts/Info.plist" "$app/Contents/Info.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
archive="Linia-VPN-$version.zip"
printf 'APPL????' >"$app/Contents/PkgInfo"
if [[ -f "$project/scripts/Linia.icns" ]]; then
    cp -X "$project/scripts/Linia.icns" "$app/Contents/Resources/Linia.icns"
fi

/usr/bin/xattr -cr "$app"
signing=(--force --sign "${LINIA_SIGN_IDENTITY:--}")
if [[ -n "${LINIA_SIGN_IDENTITY:-}" && "$LINIA_SIGN_IDENTITY" != "-" ]]; then
    signing+=(--options runtime --timestamp)
fi
/usr/bin/codesign "${signing[@]}" "$app/Contents/Helpers/LiniaTunnel"
/usr/bin/codesign "${signing[@]}" --identifier local.linia.vpn.engine "$app/Contents/Helpers/Mihomo"
/usr/bin/codesign "${signing[@]}" "$app"
/usr/bin/codesign --verify --deep --strict "$app"
/usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/$archive"

image="$stage/Linia-VPN-$version.dmg"
mkdir "$stage/image"
mv "$app" "$stage/image/"
ln -s /Applications "$stage/image/Applications"
/usr/bin/hdiutil create -quiet -volname "Линия VPN" -fs HFS+ -format UDZO -srcfolder "$stage/image" "$image"
if [[ -n "${LINIA_SIGN_IDENTITY:-}" && "$LINIA_SIGN_IDENTITY" != "-" ]]; then
    /usr/bin/codesign --force --sign "$LINIA_SIGN_IDENTITY" --timestamp "$image"
fi
/usr/bin/hdiutil verify -quiet "$image"
mv -f "$stage/$archive" "$destination/$archive"
mv -f "$image" "$destination/"
printf '%s\n' "$destination/$(basename "$image")" "$destination/$archive"
