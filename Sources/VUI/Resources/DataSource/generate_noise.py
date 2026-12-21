#
#  File: generate_noise.py
#  Author: Hongtae Kim (tiff2766@gmail.com)
#
#  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
#

"""Create a repeatable 32 x 32 dithering tile from independent blue-noise ranks.

The only inputs are the tile size, a binomial filter, and a random seed.
No external textures or Python packages are needed.
"""
import argparse
import math
from pathlib import Path
import random
import struct

SIDE = 32
COUNT = SIDE * SIDE


def neighborhoods():
    # An integer, separable approximation to a Gaussian. Wrapping both axes
    # makes the distance calculation continuous at tile boundaries.
    kernel = [math.comb(8, i) for i in range(9)]
    taps = [(x - 4, y - 4, a * b)
            for y, a in enumerate(kernel) for x, b in enumerate(kernel)]
    return [[(((y + dy) % SIDE) * SIDE + (x + dx) % SIDE, weight)
             for dx, dy, weight in taps]
            for y in range(SIDE) for x in range(SIDE)]


def blue_noise(neighbors, random_source):
    # Void-and-cluster ranking (R. Ulichney, 1993). Use random priorities to
    # break density ties without favoring a particular row or column.
    order = sorted(range(COUNT), key=lambda _: random_source.random())
    filled = [False] * COUNT
    density = [0] * COUNT

    def update(point, change):
        filled[point] = change > 0
        for index, weight in neighbors[point]:
            density[index] += change * weight

    def cluster():
        return max((i for i in order if filled[i]), key=density.__getitem__)

    def void():
        return min((i for i in order if not filled[i]), key=density.__getitem__)

    initial = COUNT // 10
    for index in order[:initial]:
        update(index, 1)
    while True:
        source = cluster()
        update(source, -1)
        target = void()
        if density[target] >= density[source]:
            update(source, 1)
            break
        update(target, 1)

    prototype = [i for i in order if filled[i]]
    ranks = [0] * COUNT
    for rank in reversed(range(initial)):
        index = cluster()
        ranks[index] = rank
        update(index, -1)
    for index in prototype:
        update(index, 1)
    for rank in range(initial, COUNT):
        # Once over half full, the largest void is also the tightest cluster
        # of empty cells. The periodic filter has constant total weight.
        index = void()
        ranks[index] = rank
        update(index, 1)
    return bytes(rank * 256 // COUNT for rank in ranks)


def generate(seed=0):
    neighbors = neighborhoods()
    rng = random.Random(seed)
    pixels = bytearray(COUNT * 3)
    for channel in range(3):
        a = blue_noise(neighbors, rng)
        b = blue_noise(neighbors, rng)
        pixels[channel::3] = bytes((x + y) // 2 for x, y in zip(a, b))
    size = len(pixels)
    header = struct.pack("<2sIHHI", b"BM", 54 + size, 0, 0, 54)
    info = struct.pack("<IiiHHIIiiII", 40, SIDE, -SIDE, 1, 24, 0, size, 0, 0, 0, 0)
    return header + info + pixels


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--output", type=Path, default=Path(__file__).with_name("gradient_noise.bmp"),
                        help="Bitmap to create or replace")
    options = parser.parse_args()
    options.output.write_bytes(generate(options.seed))
