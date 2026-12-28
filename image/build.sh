#!/bin/sh
# Builds the image of the public version with Buildroot, and gathers what a release needs:
#
#   build/release/linux.Image         the kernel, which holds the root file system: BusyBox and the
#                                     official arm64 release of Puy; compressed with Zstandard
#   build/release/linux.Image.json    the versions and licenses the page shows
#   build/release/linux.Image.licenses.txt   the license texts of what is in the image
#   build/release/linux-sources.tar   the corresponding source code: what make legal-info gathers
#                                     (the sources of the image and of its toolchain, the
#                                     patches and the licenses), Buildroot itself, which
#                                     legal-info leaves out, and image/ with the settings
#
# About half an hour with 4 cores; it needs puy, the packages Buildroot asks for (gcc, make, cpio,
# rsync, bc, unzip, file, wget, perl) and about 10 GB. BUILDROOT may name an unpacked Buildroot.
set -eu
cd "$(dirname "$0")/.."
ROOT=$PWD
VERSION=2026.11
SITE=https://buildroot.org/downloads
SHA=55ca95e9c864403ebd87e346110a68d8c079644e9922cd886872674e4797d616
BUILDROOT=${BUILDROOT:-$ROOT/build/buildroot-$VERSION}
ARCHIVE=build/buildroot-$VERSION.tar.xz
image/overlay.sh
[ -f "$ARCHIVE" ] || curl -fsSL --retry 3 -o "$ARCHIVE" "$SITE/buildroot-$VERSION.tar.xz"
echo "$SHA  $ARCHIVE" | sha256sum -c -
if [ ! -d "$BUILDROOT" ]; then
    tar -xJf "$ARCHIVE" -C build
fi
make -C "$BUILDROOT" BR2_EXTERNAL="$ROOT/image" puyarm_defconfig
# Buildroot does not notice that linux.config changed
make -C "$BUILDROOT" linux-dirclean
make -C "$BUILDROOT"
make -C "$BUILDROOT" legal-info
OUT=$ROOT/build/release
rm -rf "$OUT"
mkdir -p "$OUT" images
puy run tools/pack.pas "$BUILDROOT/output/images/Image" "$OUT/linux.Image"
tar -cf "$OUT/linux-sources.tar" -C "$BUILDROOT/output" legal-info \
    -C "$ROOT/build" "buildroot-$VERSION.tar.xz" -C "$ROOT" image
# The texts of the packages on the target; those of the toolchain are in the sources
(
    cd "$BUILDROOT/output/legal-info/licenses"
    find linux-* busybox-* musl-* -type f | sort | while read -r file; do
        printf '==== %s ====\n\n' "$file"
        cat "$file"
        printf '\n'
    done
    cd "$ROOT/build/puy-arm64"
    for file in LICENSE NOTICE THIRD-PARTY-NOTICES; do
        printf '==== puy/%s ====\n\n' "$file"
        cat "$file"
        printf '\n'
    done
) > "$OUT/linux.Image.licenses.txt"
kernel=$(sed -n 's/^BR2_LINUX_KERNEL_VERSION="\(.*\)"/\1/p' "$BUILDROOT/.config")
busybox=$(sed -n 's/^BUSYBOX_VERSION = //p' "$BUILDROOT/package/busybox/busybox.mk")
musl=$(sed -n 's/^MUSL_VERSION = //p' "$BUILDROOT/package/musl/musl.mk")
cat > "$OUT/linux.Image.json" <<J
[
 {"name": "Linux", "version": "$kernel", "license": "GPL-2.0-only", "url": "https://www.kernel.org/"},
 {"name": "BusyBox", "version": "$busybox", "license": "GPL-2.0-only AND bzip2-1.0.6", "url": "https://busybox.net/"},
 {"name": "musl", "version": "$musl", "license": "MIT", "url": "https://musl.libc.org/"},
 {"name": "Puy(Linux の中の arm64 版)", "version": "$(cat build/puy-arm64/version)", "license": "MIT と、含まれるもののライセンス", "url": "https://github.com/puy-lang/puy/releases/tag/v$(cat build/puy-arm64/version)"}
]
J
cp "$OUT"/linux.Image* images/
(cd "$OUT" && sha256sum linux.Image linux.Image.json linux.Image.licenses.txt linux-sources.tar | tee SHA256SUMS)
