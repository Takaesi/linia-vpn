#!/bin/bash
set -euo pipefail

destination="$1"
mkdir -p "$destination"

fetch() {
    local file="$1" digest="$2" url="$3" actual
    if [[ -f "$destination/$file" ]]; then
        actual="$(/usr/bin/shasum -a 256 "$destination/$file")"
        if [[ "${actual%% *}" == "$digest" ]]; then return; fi
    fi
    /usr/bin/curl -fLsS --retry 2 --max-time 120 "$url" -o "$destination/$file.part"
    actual="$(/usr/bin/shasum -a 256 "$destination/$file.part")"
    if [[ "${actual%% *}" != "$digest" ]]; then
        rm -f "$destination/$file.part"
        printf 'SHA-256 mismatch for %s\n' "$file" >&2
        return 1
    fi
    mv -f "$destination/$file.part" "$destination/$file"
}

fetch mihomo-darwin-arm64-go122-v1.19.33.gz acb27fc14d1f31e0894c1727bf28e60ca5dc72db5626cc3a8067ec4d49d4e773 \
    https://github.com/MetaCubeX/mihomo/releases/download/v1.19.33/mihomo-darwin-arm64-go122-v1.19.33.gz
fetch Mihomo-LICENSE.txt 3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986 \
    https://raw.githubusercontent.com/MetaCubeX/mihomo/v1.19.33/LICENSE
fetch mihomo-v1.19.33-source.tar.gz e7c596b37ff27ec487d19b1920f73e0c97a78067ea35766530ee9659ade72711 \
    https://codeload.github.com/MetaCubeX/mihomo/tar.gz/refs/tags/v1.19.33
