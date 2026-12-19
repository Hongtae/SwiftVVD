#!/usr/bin/env python3
#
#  File: generate.py
#  Author: Hongtae Kim (tiff2766@gmail.com)
#
#  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
#

"""Pack editable VUI tables and bitmaps into the runtime Data directory."""

import argparse
import configparser
import csv
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
DATA = HERE.parent / "Data"
MASKS = {
    "clip_reciprocal": 2048,
    "raster_reciprocal": 4096,
    "stroke_axis_reciprocal": 2048,
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_csv(path, header, count):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        rows = csv.reader(stream)
        require(next(rows, None) == header.split(","), f"Expected header {header}")
        records = list(rows)
    require(len(records) == count, f"Expected {count} rows, got {len(records)}")
    return records


def color_transfer(path):
    rows = read_csv(path, "bin,linear_to_srgb,srgb_to_linear", 4096)
    encode, decode = bytearray(), bytearray()
    for index, (key, forward, inverse) in enumerate(rows):
        require(int(key) == index, f"Expected bin {index}")
        for table, number in ((encode, forward), (decode, inverse)):
            # Each lookup restores the sign from the input.
            value = struct.pack("<e", float(number))
            require(not value[1] & 0x80, f"Negative magnitude at bin {index}")
            table.extend(value)
    return encode + decode


def srgb_transport(path):
    rows = read_csv(path, "operation,input,output", 256 + 4096)
    data = bytearray()
    for op, section, maximum, fmt in (("decode", rows[:256], 4095, "<H"),
                                      ("encode", rows[256:], 255, "<B")):
        for index, (name, key, number) in enumerate(section):
            require(name == op and int(key) == index, f"Expected {op} input {index}")
            value = int(number)
            require(0 <= value <= maximum, f"Invalid {op} output at {index}")
            data.extend(struct.pack(fmt, value))
    return data


def unicode_ranges(path):
    rows = read_csv(path, "bit,first,last,block", 171)
    data = bytearray()
    for bit, start, end, block in rows:
        first, last = int(start, 16), int(end, 16)
        require(0 <= int(bit) < 128 and 0 <= first <= last <= 0x10ffff,
                f"Invalid bit or interval for {block}")
        data.extend(struct.pack(">III", int(bit), first, last))
    return data


def language_exemplars(path):
    catalogue = configparser.ConfigParser(interpolation=None)
    with path.open(encoding="utf-8-sig") as stream:
        catalogue.read_file(stream)
    languages = sorted(catalogue.sections())
    require(len(languages) == 345, "Expected 345 languages")
    data = bytearray(struct.pack(">I", len(languages)))
    for name in languages:
        fields = catalogue[name]
        require(set(fields) == {"connected", "ranges"}, f"Unexpected fields for {name}")
        tag = name.encode("utf-8")
        connected = int(fields["connected"])
        spans = fields["ranges"].split()
        require(connected in (0, 1), f"Invalid connected flag for {name}")
        data.extend(struct.pack(">HHH", len(tag), len(spans), connected))
        data.extend(tag)
        previous = -1
        for span in spans:
            start, separator, end = span.partition("..")
            first = int(start, 16)
            last = int(end, 16) if separator else first
            require(previous < first <= last <= 0x10ffff, f"Invalid range {span} for {name}")
            data.extend(struct.pack(">II", first, last))
            previous = last
    return data


def bitmap(path, width, height, depths):
    data = path.read_bytes()
    require(len(data) >= 54 and data[:2] == b"BM", "Expected a BMP file. Check Git LFS.")
    offset, header, w, h, planes, depth, compression = struct.unpack_from("<IIiiHHI", data, 10)
    require(w == width and abs(h) == height, f"Expected {width} x {height} pixels")
    require(header >= 40 and planes == 1 and depth in depths and compression == 0,
            f"Expected uncompressed BMP with bit depth in {depths}")
    stride = (width * depth + 31) // 32 * 4
    require(14 + header <= offset and offset + stride * height <= len(data),
            "Invalid BMP pixel offset or truncated image")
    # Both of the supported widths have a whole number of 4-byte scanline words.
    pixels = data[offset:offset + stride * height]
    if h > 0:
        pixels = b"".join(pixels[i:i + stride] for i in reversed(range(0, len(pixels), stride)))
    return depth, data[14 + header:offset], pixels


def gradient_noise(path):
    depth, _, pixels = bitmap(path, 32, 32, (24, 32))
    packed = bytearray(32 * 32 * 4)
    for channel in range(3):
        packed[channel::4] = pixels[channel::depth // 8]
    return packed


def mask_bits(path, height):
    _, palette, pixels = bitmap(path, 4096, height, (1,))
    require(len(palette) >= 8, "Missing BMP palette")
    colors = (palette[:3], palette[4:7])
    require(set(colors) == {b"\0\0\0", b"\xff\xff\xff"}, "Expected a black and white palette")
    # BMP stores the leftmost pixel in the high bit. The runtime indexes
    # from the low bit. White always means 1, regardless of palette order.
    invert = 255 if colors[0] == b"\xff\xff\xff" else 0
    table = bytes(int(f"{n:08b}"[::-1], 2) ^ invert for n in range(256))
    return pixels.translate(table)


def build_compressor(folder):
    zstd = (HERE / "../../../../SupportPackages/VVDSupport/Sources/zstd/lib").resolve()
    require((zstd / "zstd.h").is_file(), f"Missing Zstandard sources at {zstd}")
    program = folder / ("compress_mask.exe" if os.name == "nt" else "compress_mask")
    files = [source for part in ("common", "compress", "decompress")
             for source in sorted((zstd / part).glob("*.c"))]
    subprocess.run([os.environ.get("CC", "clang"), "-O2", "-DZSTD_DISABLE_ASM",
                    "-I", zstd, "-I", zstd / "common", HERE / "compress_mask.c",
                    *files, "-o", program], cwd=folder, check=True)
    return program


TABLES = {
    "color_transfer_half": (".csv", color_transfer),
    "font_language_exemplars": (".ini", language_exemplars),
    "font_unicode_ranges": (".csv", unicode_ranges),
    "gradient_noise": (".bmp", gradient_noise),
    "srgb8_transport": (".csv", srgb_transport),
}
NAMES = sorted({*MASKS, *TABLES})


def generate(names, sources):
    results = {}
    with tempfile.TemporaryDirectory() as temp:
        compressor = None
        for name in names:
            try:
                if name in MASKS:
                    bits = mask_bits(sources / (name + ".bmp"), MASKS[name])
                    if compressor is None:
                        compressor = build_compressor(Path(temp))
                    results[name] = subprocess.check_output([compressor], input=bits)
                else:
                    suffix, pack = TABLES[name]
                    results[name] = pack(sources / (name + suffix))
            except (OSError, ValueError, OverflowError, csv.Error, configparser.Error,
                    struct.error, subprocess.CalledProcessError) as error:
                raise ValueError(f"{name}: {error}") from error
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("names", nargs="*", help="Default is all of " + ", ".join(NAMES))
    parser.add_argument("--output", type=Path, default=DATA, help="Destination or directory to check")
    parser.add_argument("--check", action="store_true", help="Compare without writing any resources")
    args = parser.parse_args()
    names = [name.removesuffix(".bin") for name in args.names] or NAMES
    for name in names:
        if name not in NAMES:
            parser.error(f"Unknown resource {name}")
    # Validate all requested inputs before replacing any runtime file.
    try:
        results = generate(names, HERE)
        if not args.check:
            args.output.mkdir(parents=True, exist_ok=True)
        failed = False
        for name, data in results.items():
            output = args.output / (name + ".bin")
            if output.is_file() and output.read_bytes() == data:
                status = "OK"
            elif args.check:
                status = "DIFFERENT" if output.exists() else "MISSING"
                failed = True
            else:
                with tempfile.TemporaryDirectory(dir=args.output) as temp:
                    staged = Path(temp) / output.name
                    staged.write_bytes(data)
                    staged.replace(output)
                status = "WROTE"
            print(f"{status} {output.name} ({len(data)} bytes)")
        return int(failed)
    except (OSError, ValueError) as error:
        parser.exit(1, f"error: {error}\n")


if __name__ == "__main__":
    sys.exit(main())
