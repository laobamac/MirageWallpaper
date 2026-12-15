#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mirage-desktop-store.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT
xcrun swiftc -parse-as-library -O \
    "$TEST_DIR/../Mirage Wallpaper/Services/DesktopWallpaperStore.swift" \
    "$TEST_DIR/DesktopWallpaperStoreRegression.swift" \
    -o "$BUILD_DIR/DesktopWallpaperStoreRegression"
"$BUILD_DIR/DesktopWallpaperStoreRegression"
