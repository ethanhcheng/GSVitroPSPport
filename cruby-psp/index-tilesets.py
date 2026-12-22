#!/usr/bin/env python3
"""Pack original RMXP tilesets into lossless, independently compressed 32-pixel rows."""

import argparse
import pathlib
import struct
import subprocess
import tempfile
import zipfile
import zlib


def pack_tileset(member, image, target, scratch):
    width, height = struct.unpack_from(">II", image, 16)
    if not width or not height or width % 32:
        raise ValueError(f"{member}: tileset width must align to 32 pixels")
    scratch.write_bytes(image)
    rgba = subprocess.check_output(
        ["magick", f"png:{scratch}", "-alpha", "on", "-depth", "8", "RGBA:-"]
    )
    if len(rgba) != width * height * 4:
        raise ValueError(f"{member}: decoded pixel count does not match its PNG header")
    row_size = width * 32 * 4
    strips = [zlib.compress(rgba[start:start + row_size].ljust(row_size, b"\0"))
              for start in range(0, len(rgba), row_size)]
    with target.open("wb") as output:
        output.write(struct.pack("<4sII", b"GST1", width, height))
        output.write(struct.pack(f"<{len(strips)}I", *(len(strip) for strip in strips)))
        for strip in strips:
            output.write(strip)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=pathlib.Path)
    parser.add_argument("output_directory", type=pathlib.Path)
    args = parser.parse_args()
    args.output_directory.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as directory, zipfile.ZipFile(args.archive) as source:
        scratch = pathlib.Path(directory) / "tileset.png"
        for member in source.namelist():
            path = pathlib.PurePosixPath(member)
            if path.parts[-3:-1] != ("Graphics", "Tilesets") or path.suffix.lower() != ".png":
                continue
            target = args.output_directory / f"{path.stem}.psp-atlas"
            pack_tileset(member, source.read(member), target, scratch)
            print(target.name)


if __name__ == "__main__":
    main()
