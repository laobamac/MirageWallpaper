#!/bin/bash
#
#  install_intel_ci_dependencies.sh
#  Mirage Wallpaper
#
#  Created by Codex on 2026/12/12.
#  Copyright © 2026 王孝慈. All rights reserved.
#

set -euo pipefail

[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted && "$(uname -m)" == x86_64 ]] || {
    echo "Intel dependency preparation requires a GitHub-hosted Intel runner." >&2
    exit 1
}
[[ "$(brew --prefix)" == /usr/local ]] || {
    echo "Intel bottles require the standard /usr/local Homebrew prefix." >&2
    exit 1
}

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_FROM_API=1 HOMEBREW_NO_INSTALL_CLEANUP=1

WORK="$(mktemp -d "${RUNNER_TEMP:?RUNNER_TEMP is required}/mirage-homebrew.XXXXXX")"
CORE="$(brew --repo homebrew/core)"
cleanup() {
    if [[ -L "$CORE" && "$(readlink "$CORE")" == "$WORK/core" ]]; then
        rm "$CORE"
    fi
    if [[ -e "$WORK/original-core" || -L "$WORK/original-core" ]]; then
        mv "$WORK/original-core" "$CORE"
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

curl -fsSL --retry 3 --connect-timeout 20 --max-time 120 \
    https://codeload.github.com/Homebrew/homebrew-core/tar.gz/a3cbab3db52ec5aee6649179bc555b2baecc08ad \
    -o "$WORK/core.tar.gz"
curl -fsSL --retry 3 --connect-timeout 20 --max-time 120 \
    https://raw.githubusercontent.com/Homebrew/homebrew-core/a30a67f18999f73920453d2e57e5c85c545c65c3/Formula/p/pkgconf.rb \
    -o "$WORK/pkgconf.rb"
printf '%s  %s\n' \
    0c70cdf1c8593cd7439d3d9b63d05231e61a3679e0a03e7f22ef5969c87b7dc6 "$WORK/core.tar.gz" \
    8db5060a087ff51f7166b3341fd152a094d4fb5a5b2d1edcd3e12a97a3df9332 "$WORK/pkgconf.rb" \
    | shasum -a 256 --check
mkdir "$WORK/core"
tar -xzf "$WORK/core.tar.gz" -C "$WORK/core" --strip-components=1
cp "$WORK/pkgconf.rb" "$WORK/core/Formula/p/pkgconf.rb"
mkdir -p "$(dirname "$CORE")"
if [[ -e "$CORE" || -L "$CORE" ]]; then
    mv "$CORE" "$WORK/original-core"
fi
ln -s "$WORK/core" "$CORE"

FORMULAE=(cmake ninja pkg-config llvm@22 vulkan-loader vulkan-headers glslang glfw freetype fontconfig lz4 ffmpeg dav1d nasm)
RUNTIME_DEPENDENCIES="$(brew deps --union "${FORMULAE[@]}")"
ALL_FORMULAE=("${FORMULAE[@]}")
while IFS= read -r dependency; do
    [[ -z "$dependency" ]] || ALL_FORMULAE+=("$dependency")
done <<< "$RUNTIME_DEPENDENCIES"
brew info --json=v2 "${ALL_FORMULAE[@]}" > "$WORK/formulae.json"
python3 - "$WORK/formulae.json" <<'PY'
import json
import sys

with open(sys.argv[1]) as stream:
    formulae = json.load(stream)['formulae']
missing = []
for formula in formulae:
    bottles = (formula.get('bottle') or {}).get('stable', {}).get('files', {})
    tag = next((tag for tag in ('sequoia', 'sonoma', 'all') if tag in bottles), None)
    if tag is None:
        missing.append(formula['name'])
    else:
        print(f"Intel bottle: {formula['name']} {formula['versions']['stable']} ({tag})")
if missing:
    sys.exit('Intel bottles are missing; refusing source builds: ' + ', '.join(missing))
PY

brew install "${FORMULAE[@]}"
cmake --version
"$(brew --prefix llvm@22)/bin/clang++" --version
