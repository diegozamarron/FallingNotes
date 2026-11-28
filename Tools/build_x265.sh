#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Diego Zamarron
# Builds a static libx265 (8-bit, Apple Silicon) into ThirdParty/x265/{include,lib}.
# x265 is GPL-2.0-or-later, the same terms as x264 (see LICENSE).
# Needs: git, clang (Xcode) and cmake (brew install cmake).
set -euo pipefail
cd "$(dirname "$0")/.."

X265_TAG=4.2
X265_COMMIT=e444744c03978c1fb4e037168967020cf2648427
SDK="$(xcrun --sdk macosx --show-sdk-path)"
SRC=ThirdParty/x265-src
OUT=ThirdParty/x265

if [ -f "$OUT/lib/libx265.a" ] && [ -f "$OUT/include/x265.h" ] && [ -z "${FORCE:-}" ]; then
  echo "libx265 already built ($OUT). Run with FORCE=1 to rebuild."
  exit 0
fi

command -v cmake >/dev/null || { echo "cmake is needed to build x265 (once): brew install cmake" >&2; exit 1; }
mkdir -p ThirdParty
if [ ! -d "$SRC/.git" ]; then
  git clone --quiet https://bitbucket.org/multicoreware/x265_git.git "$SRC"
fi
git -C "$SRC" checkout --quiet "$X265_COMMIT"

BUILD=ThirdParty/x265-build-arm64
rm -rf "$BUILD" && mkdir -p "$BUILD"
cmake -S "$SRC/source" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DENABLE_SHARED=OFF -DENABLE_CLI=OFF -DENABLE_ASSEMBLY=ON \
  -DCMAKE_INSTALL_PREFIX="$PWD/$BUILD/install" >/dev/null
cmake --build "$BUILD" --config Release -j"$(sysctl -n hw.ncpu)" >/dev/null
cmake --install "$BUILD" >/dev/null

mkdir -p "$OUT/lib" "$OUT/include"
cp "$BUILD/install/lib/libx265.a" "$OUT/lib/libx265.a"
cp "$BUILD/install/include/x265.h" "$BUILD/install/include/x265_config.h" "$OUT/include/"
mkdir -p Sources/CX265/include
cp "$OUT/include/x265.h" "$OUT/include/x265_config.h" Sources/CX265/include/
echo "Built $OUT/lib/libx265.a ($(lipo -archs "$OUT/lib/libx265.a"))"
