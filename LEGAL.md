# Licensing and intellectual property

puy-a64 is licensed under the [MIT License](LICENSE). This page summarizes where its source comes
from, what its releases contain, and whose trademarks it mentions. It is not legal advice.

## Implementation

puy-a64 is an emulator: it runs programs written for the 64-bit Arm architecture (AArch64). It is
written in Object Pascal from public documents:

- The instructions, the MMU, the exceptions and the generic timer follow the Arm Architecture
  Reference Manual; the interrupt controller follows the Arm Generic Interrupt Controller
  Architecture Specification; the power control follows the PSCI specification.
- The serial port follows the data sheet of the 16550. The system calls follow the Linux man pages
  and the system call table of arm64.
- The documents themselves are not included in this repository. Arm holds the copyright in its
  documents; see them at Arm's site.

QEMU, GCC and GNU Binutils are used only as programs, to make tests and to compare results. They are
not part of this repository or of its releases. The addresses of the devices are the same as those of
the `virt` machine of QEMU.

## What the releases contain

This repository does not contain the binaries of others. The releases and the site do:

| Component | Where | License |
|---|---|---|
| Runtime of Puy | the executables, the site | MIT, and the licenses of what it includes |
| Official arm64 Linux release of Puy | the site, the Linux image | MIT, and the licenses of what it includes |
| xterm.js and its fit addon | the site | MIT |
| Linux kernel | the Linux image | GPL-2.0-only |
| BusyBox | the Linux image | GPL-2.0-only, with parts under bzip2-1.0.6 |
| musl | the Linux image | MIT, with parts under other permissive licenses |

The site also has a snapshot of the running Linux image, which contains the same components.

The license texts are in `THIRD-PARTY-LICENSES.txt` in the archives of the executables, under
`licenses/` on the site, and in `linux.Image.licenses.txt` next to the image.

The emulator does not link with the Linux image: it loads the image as data, and the components of
the image keep their own licenses. The source code that corresponds to the image, with the patches
and the build settings, is `linux-sources.tar` in the release that `image/RELEASE` names. It stays
there as long as a release or the site offers that image.

## Patents

The MIT License of puy-a64 covers the copyright in its source. It gives no rights under the patents of
others, and Arm's documents say that implementing what they describe may be covered by patents. No
patent search has been made for this project. If you plan to use it in a product, get your own advice.

## Trademarks

Arm, Cortex and Neoverse are registered trademarks, and Neon is a trademark, of Arm Limited (or its
subsidiaries) in the US and/or elsewhere. Linux is the registered trademark of Linus Torvalds in the
U.S. and other countries. Other names belong to their owners.

puy-a64 is an independent project. It is not affiliated with, endorsed by or sponsored by Arm Limited,
and it is not certified by Arm as compatible with its architecture. The names are used only to
describe what the emulator runs and what it was tested against.
