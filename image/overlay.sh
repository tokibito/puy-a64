#!/bin/sh
# Puts the arm64 release of Puy and a few programs to try in build/puy-overlay/, which Buildroot
# copies into the root file system. `puy build` needs puy-runtime and puy-stub next to `puy`: with
# them it takes nothing from the network.
set -eu
cd "$(dirname "$0")/.."
scripts/fetch-puy.sh
OUT=build/puy-overlay
rm -rf "$OUT"
mkdir -p "$OUT/usr/bin" "$OUT/root"
cp build/puy-arm64/puy build/puy-arm64/puy-runtime build/puy-arm64/puy-stub "$OUT/usr/bin/"
cp tests/programs/hello.pas tests/programs/calc.pas tests/programs/samples/primes.pas \
    tests/programs/samples/life.pas "$OUT/root/"
