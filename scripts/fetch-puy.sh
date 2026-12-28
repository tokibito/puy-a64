#!/bin/sh
# Fetches the official arm64 Linux release of Puy to build/puy-arm64/puy, checked against the
# SHA256SUMS of the release and the value here.
set -eu
cd "$(dirname "$0")/.."
VERSION=0.4.0
BASE=https://github.com/puy-lang/puy/releases/download/v$VERSION
SHA=668ae5771a4fe628ad410ba3554644a49a91a4b7b5fa45f07cce6d60d0f667b6
NAME=puy-$VERSION-linux-arm64
[ "$(cat build/puy-arm64/version 2>/dev/null)" = "$VERSION" ] && exit 0
rm -rf build/puy-arm64
mkdir -p build/download build/puy-arm64
curl -fsSL --retry 3 -o build/download/SHA256SUMS "$BASE/SHA256SUMS"
curl -fsSL --retry 3 -o "build/download/$NAME.tar.gz" "$BASE/$NAME.tar.gz"
(cd build/download && grep "  $NAME.tar.gz\$" SHA256SUMS | sha256sum -c - >&2 &&
    echo "$SHA  $NAME.tar.gz" | sha256sum -c - >&2)
tar -xzf "build/download/$NAME.tar.gz" -C build/puy-arm64 --strip-components=1
echo "$VERSION" > build/puy-arm64/version
