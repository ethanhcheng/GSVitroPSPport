#!/usr/bin/env bash
set -euo pipefail

# The source must be CRuby 3.4.9 and the build directory cross-configured for PSP.
source_dir=$(realpath "${1:?CRuby source directory}")
build_dir=$(realpath "${2:?Configured CRuby PSP build directory}")
probe_dir=$(cd "$(dirname "$0")" && pwd)
sdk=$(psp-config --pspsdk-path)

python3 "$probe_dir/prepare-boot.py" "$source_dir" "$build_dir"
touch "$source_dir/thread.c"
python3 - "$probe_dir/rgss-startup.rb" "$source_dir/psp_rgss.inc" <<'PYTHON'
import json
import pathlib
import sys

source, output = map(pathlib.Path, sys.argv[1:])
lines = source.read_text().splitlines(keepends=True)
output.write_text("static const char rgss_startup[] =\n" +
                  "\n".join(json.dumps(line) for line in lines) + ";\n")
PYTHON
cp "$probe_dir/boot.c" "$source_dir/psp_boot.c"
cp "$probe_dir/graphics.inc" "$source_dir/psp_graphics.inc"
cp "$probe_dir/text.inc" "$source_dir/psp_text.inc"
cp "$probe_dir/audio.inc" "$source_dir/psp_audio.inc"
cd "$build_dir"
psp-gcc -G0 -O1 -c "$probe_dir/mman.c" -o psp_mman.o
psp-gcc -G0 -O1 -c "$probe_dir/boot-posix.c" -o psp_boot_posix.o
ruby_config=$(find .ext/include -path '*/ruby/config.h' -print -quit)
psp-gcc -G0 -O2 -DHAVE_TYPE_Z_CRC_T -I"$source_dir/include" -I"$(dirname "$(dirname "$ruby_config")")" \
    -c "$source_dir/ext/zlib/zlib.c" -o psp_ruby_zlib.o

make -o .revision.time -j "${JOBS:-4}" miniruby NORMALMAINOBJ=psp_boot.o \
    "cppflags=-I$probe_dir -I$sdk/include -I$PSPDEV/psp/include/freetype2" \
    "EXE_LDFLAGS=-specs=$sdk/lib/prxspecs -Wl,-q,-T$sdk/lib/linkfile.prx -Wl,-zmax-page-size=128,--wrap=popen,--wrap=pclose" \
    "MAINLIBS=psp_mman.o psp_boot_posix.o psp_ruby_zlib.o $sdk/lib/prxexports.o -L$sdk/lib -lfreetype -lbz2 -lpng -lz -lm -lpthread -lvorbisidec -logg -lpspgu -lpspaudio -lpspdebug -lpspdisplay -lpspge -lpspctrl -lpsppower -lpspmp3 -lpsputility"

mkdir -p "$probe_dir/boot"
psp-fixup-imports miniruby
psp-prxgen miniruby "$probe_dir/boot/cruby.prx"
mksfoex -d MEMSIZE=1 'GS Vitro PSP Test' "$probe_dir/boot/PARAM.SFO"
pack-pbp "$probe_dir/boot/EBOOT.PBP" "$probe_dir/boot/PARAM.SFO" NULL NULL NULL NULL NULL \
    "$probe_dir/boot/cruby.prx" NULL
