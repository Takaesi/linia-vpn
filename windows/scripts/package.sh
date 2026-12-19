#!/bin/bash
set -euo pipefail

output="${1:-"$PWD/build"}"
cd "$(dirname "$0")/.."
project="$PWD"
cache="${LINIA_WINDOWS_CACHE:-"$project/.cache"}"
go="${LINIA_GO:-go}"
nsis="${LINIA_MAKENSIS:-makensis}"
mkdir -p "$output" "$cache"
output="$(cd "$output" && pwd)"
cache="$(cd "$cache" && pwd)"
stage="$(mktemp -d "$cache/package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

fetch() {
    local file="$1" digest="$2" url="$3" actual
    if [[ -f "$cache/$file" ]]; then
        actual="$(shasum -a 256 "$cache/$file")"
        if [[ "${actual%% *}" == "$digest" ]]; then return; fi
    fi
    curl -fLsS --retry 2 --max-time 120 "$url" -o "$cache/$file.part"
    actual="$(shasum -a 256 "$cache/$file.part")"
    if [[ "${actual%% *}" != "$digest" ]]; then
        rm -f "$cache/$file.part"
        printf 'SHA-256 mismatch for %s\n' "$file" >&2
        return 1
    fi
    mv -f "$cache/$file.part" "$cache/$file"
}

fetch mihomo.zip 7aaf636a4f2172dcd8ec34ac4f52797b059195e5afd6409508c963e545f8864d \
    https://github.com/MetaCubeX/mihomo/releases/download/v1.19.33/mihomo-windows-amd64-compatible-v1.19.33.zip
fetch wintun.zip 07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51 \
    https://www.wintun.net/builds/wintun-0.14.1.zip
fetch Mihomo-LICENSE.txt 3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986 \
    https://raw.githubusercontent.com/MetaCubeX/mihomo/v1.19.33/LICENSE
fetch mihomo-v1.19.33-source.tar.gz e7c596b37ff27ec487d19b1920f73e0c97a78067ea35766530ee9659ade72711 \
    https://codeload.github.com/MetaCubeX/mihomo/tar.gz/refs/tags/v1.19.33

mkdir "$stage/Licenses"
cp "$cache/Mihomo-LICENSE.txt" "$cache/mihomo-v1.19.33-source.tar.gz" "$stage/Licenses/"
unzip -p "$cache/mihomo.zip" mihomo-windows-amd64-compatible.exe > "$stage/mihomo.exe"
unzip -p "$cache/wintun.zip" wintun/bin/amd64/wintun.dll > "$stage/wintun.dll"
unzip -p "$cache/wintun.zip" wintun/LICENSE.txt > "$stage/Licenses/Wintun-LICENSE.txt"
cp "$project/scripts/Linia.ico" "$stage/Linia.ico"
export GOOS=windows GOARCH=amd64 CGO_ENABLED=0
"$go" build -mod=readonly -tags production,webview2runtime.download -trimpath -ldflags '-H=windowsgui' -o "$stage/Linia.exe" .
"$go" build -mod=readonly -trimpath -ldflags '-H=windowsgui' -o "$stage/LiniaService.exe" ./cmd/service

installer="Linia-VPN-0.1.0-Windows-11-x64-Setup.exe"
"$nsis" -V2 -INPUTCHARSET UTF8 "-DPACKAGE_DIR=$stage" "-DOUTPUT_FILE=$stage/$installer" "$project/scripts/setup.nsi"
mv -f "$stage/$installer" "$output/"
printf '%s\n' "$output/$installer"
