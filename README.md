# GS Vitro PSP Port

An experimental port of the RPG Maker XP fan game *GS Vitro* to the PSP-3000. It runs the game's own Ruby scripts on a cross-compiled CRuby 3.4.9, with the RGSS graphics, audio and input classes reimplemented for the PSP.

This is a work in progress. It is an unofficial project, and the game itself is not included: you need your own copy of its data.

## Layout

- `probe.c`, `Makefile`, `mruby-psp.rb`: early probe that reads the script archive, optionally running the game settings under mruby.
- `cruby-psp/boot.c`: the EBOOT entry point, which starts CRuby and evaluates the game's scripts.
- `cruby-psp/rgss-startup.rb`: RGSS classes and compatibility code in Ruby.
- `cruby-psp/*.inc`: native graphics, text and audio code.
- `cruby-psp/mman.c`, `boot-posix.c`: system calls CRuby needs that the PSP lacks.
- `cruby-psp/index-*`, `render-opening.py`: desktop tools that convert game data into formats the PSP can stream.

## Building

You need [PSPSDK](https://github.com/pspdev/pspdev) with `PSPDEV` set and its tools on `PATH`, Python 3, a CRuby 3.4.9 source tree, and a CRuby build directory already configured for PSP.

```bash
cruby-psp/build-boot.sh /path/to/ruby-3.4.9 /path/to/configured-build
```

The script patches the CRuby source tree in place, so use a dedicated copy. Output goes to `cruby-psp/boot/`.

To build the standalone probe, run `make`. For its mruby variant, build mruby 3.4.0 with `mruby-psp.rb`, then run `make MRUBY_DIR=/path/to/mruby`.

## Running

Copy `EBOOT.PBP` to `ms0:/PSP/GAME/CRUBYBOOT/` along with your converted game data. Progress and errors are logged to `result.txt` in that folder.
