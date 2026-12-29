#!/usr/bin/env bash
set -euo pipefail
[[ $# == 3 ]] || { echo 'Usage: package-webgl.sh <project> <ludork-artifact> <output>' >&2; exit 1; }
source "$(dirname "$0")/package-macos-common.sh"
init_package webgl "$@"

args=(--emsdk "$EMSDK" --dev --compile-lua --enable-virtual-joystick --enable-h5mota-api "$project" "$output")
"$ludork_toolchain" pack web-pack --check "${args[@]}"
"$ludork_toolchain" pack web-pack "${args[@]}"

packages=("$output"/*-webgl)
[[ ${#packages[@]} == 1 && -d "${packages[0]}" ]]
site=${packages[0]}
for name in index.html main.js project/floors.min.js LICENSE.md ThirdPartySource/FFmpeg-Build/build_web.sh; do
    test -s "$site/$name"
done
for ext in js data wasm; do
    matches=("$site"/Main.*."$ext")
    [[ ${#matches[@]} == 1 && -s "${matches[0]}" ]]
    hashed=$(basename "${matches[0]}")
    [[ "$hashed" =~ ^Main\.[0-9a-f]{12}\.${ext}$ ]]
    grep -Fq "\"Main.$ext\":\"$hashed\"" "$site/index.html"
    if [[ "$ext" == wasm ]]; then
        [[ "$(od -An -tx1 -N4 "${matches[0]}" | tr -d ' \n')" == 0061736d ]]
    fi
done
test -d "$site/Licenses"
sources=("$site"/ThirdPartySource/ffmpeg-*.tar.gz)
[[ ${#sources[@]} == 1 && -s "${sources[0]}" ]]
python3 "$ci" validate-webgl "$project/build-web/resources" "$site"
python3 "$ci" metadata "$project" "$site" webgl
printf 'site=%s\n' "$site" >> "$GITHUB_OUTPUT"
