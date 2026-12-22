"""Write the original four-color PNG used by the hardware test."""
from pathlib import Path
from struct import pack
import sys
from zlib import compress, crc32


def chunk(kind, data):
    return pack(">I", len(data)) + kind + data + pack(">I", crc32(kind + data))


colors = [(30, 224, 237, 255), (255, 195, 66, 255), (233, 94, 156, 255), (120, 235, 145, 255)]
rows = []
for y in range(64):
    left, right = colors[2 * (y // 32):][:2]
    rows.append(b"\0" + bytes(left) * 48 + bytes(right) * 48)

png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", pack(">IIBBBBB", 96, 64, 8, 6, 0, 0, 0))
Path(sys.argv[1]).write_bytes(png + chunk(b"IDAT", compress(b"".join(rows))) + chunk(b"IEND", b""))
