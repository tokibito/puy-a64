#!/bin/sh
# Counts how often each operation of the instruction loops runs, and orders the loops by it. The
# loop for a whole computer is counted while Linux (images/linux.Image, or IMAGE) boots and Puy
# compiles and builds on it; build/slow.txt gets the instructions that took the general code.
set -eu
cd "$(dirname "$0")/.."
IMAGE=${IMAGE:-images/linux.Image}
trap 'puy run tools/genloop.pas && puy fmt src/Arm/Cpu.pas src/Arm/Machine.pas' EXIT
puy run tools/genloop.pas --count
mkdir -p build/profile
puy --define COUNT_OPS build tools/profile.pas -o build/profile/programs
build/profile/programs tests/programs/hello.pas tests/programs/calc.pas \
    tests/programs/samples/primes.pas tests/programs/samples/life.pas
puy --define COUNT_OPS build tools/profile-system.pas -o build/profile/system
build/profile/system "$IMAGE" build/slow.txt 'puy run hello.pas' 'puy build primes.pas' ./primes \
    'puy run life.pas' poweroff
