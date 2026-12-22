"""Render GS Vitro's HGSS opening from its exported, expanded RPG event commands."""
import io
import json
import struct
import sys
import zipfile
import zlib
from functools import lru_cache
from pathlib import Path

from PIL import Image

archive, events, output = map(Path, sys.argv[1:])
commands = json.loads(events.read_text())
size = (256, 192)
pictures = {}
tracks = {}
frames = []
blocks = bytearray()
previous = None
music_start = None

with zipfile.ZipFile(archive) as assets:
    names = {name.casefold(): name for name in assets.namelist()}

    @lru_cache(maxsize=32)
    def bitmap(name):
        path = names[f"Graphics/Pictures/{name}.png".casefold()]
        with Image.open(io.BytesIO(assets.read(path))) as image:
            return image.convert("RGBA")

    def render():
        canvas = Image.new("RGBA", size, (0, 0, 0, 255))
        for key in sorted(pictures):
            name, origin, x, y, zx, zy, opacity = pictures[key]
            if opacity <= 0 or zx <= 0 or zy <= 0:
                continue
            src = bitmap(name)
            width = max(1, round(src.width * zx / 200))
            height = max(1, round(src.height * zy / 200))
            left = round(x / 2 - (width / 2 if origin else 0))
            top = round(y / 2 - (height / 2 if origin else 0))
            if left + width <= 0 or top + height <= 0 or left >= size[0] or top >= size[1]:
                continue
            layer = src.resize((width, height), Image.Resampling.NEAREST)
            if opacity < 255:
                layer.putalpha(layer.getchannel("A").point(lambda a: round(a * opacity / 255)))
            canvas.alpha_composite(layer, (left, top))
        rgb = canvas.convert("RGB")
        indexed = rgb.quantize(colors=256, method=Image.Quantize.FASTOCTREE)
        palette = indexed.getpalette()[:768]
        palette += [0] * (768 - len(palette))
        rgba = bytearray([255]) * 1024
        for i in range(3):
            rgba[i::4] = bytes(palette[i::3])
        return zlib.compress(indexed.tobytes() + rgba, 3)

    dirty = True
    for code, args in commands:
        if code == 231:
            key, name, origin, variable, x, y, zx, zy, opacity, blend = args
            assert variable == blend == 0
            pictures[key] = [name, origin, x, y, zx, zy, opacity]
            tracks.pop(key, None)
            dirty = True
        elif code == 232:
            key, duration, origin, variable, *values, blend = args
            assert variable == blend == 0
            if key in pictures:
                pictures[key][1] = origin
                if duration:
                    tracks[key] = (pictures[key][2:], values, 0, duration)
                else:
                    pictures[key][2:] = values
                dirty = True
        elif code == 235:
            pictures.pop(args[0], None)
            tracks.pop(args[0], None)
            dirty = True
        elif code == 241:
            music_start = len(frames)
        elif code == 106:
            for _ in range(args[0]):
                for key, (start, goal, tick, duration) in list(tracks.items()):
                    tick += 1
                    pictures[key][2:] = [a + (b - a) * tick / duration for a, b in zip(start, goal)]
                    if tick == duration:
                        del tracks[key]
                    else:
                        tracks[key] = start, goal, tick, duration
                    dirty = True
                if dirty:
                    data = render()
                    if data != previous:
                        entry = len(blocks), len(data)
                        blocks.extend(data)
                        previous = data
                    dirty = False
                frames.append(entry)

assert music_start is not None and frames
with output.open("wb") as dest:
    dest.write(struct.pack("<4sIII", b"GSV1", 20, len(frames), music_start))
    for offset, length in frames:
        dest.write(struct.pack("<II", offset, length))
    dest.write(blocks)
print(f"{len(frames)} frames, {len(blocks)} compressed bytes, music at frame {music_start}")
