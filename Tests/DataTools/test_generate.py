"""Run from the package root with python3 -B -m unittest discover -s Tests/DataTools."""

import importlib.util
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[2] / "Sources/VUI/Resources/DataSource"
spec = importlib.util.spec_from_file_location("generate", SOURCE / "generate.py")
generate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(generate)


def bitmap(width, height, depth, pixels, palette=b""):
    offset = 54 + len(palette)
    header = struct.pack("<2sIHHI", b"BM", offset + len(pixels), 0, 0, offset)
    info = struct.pack("<IiiHHIIiiII", 40, width, height, 1, depth, 0, len(pixels),
                       0, 0, len(palette) // 4, 0)
    return header + info + palette + pixels


class DataSourceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)

    def test_all_resources_match_their_current_sources(self):
        generated = generate.generate(generate.NAMES, SOURCE)
        self.assertEqual(set(generated), {p.stem for p in generate.DATA.glob("*.bin")})
        for name, data in generated.items():
            with self.subTest(name=name):
                self.assertTrue((generate.DATA / (name + ".bin")).read_bytes() == data)

    def test_gradient_preserves_bgr_and_discards_alpha_in_both_row_orders(self):
        path = self.folder / "gradient_noise.bmp"
        for height, depth in ((32, 24), (-32, 32)):
            with self.subTest(height=height, depth=depth):
                rows = [bytes([y, 45, 87, 123][:depth // 8]) * 32 for y in range(32)]
                pixels = b"".join(rows[::-1] if height > 0 else rows)
                path.write_bytes(bitmap(32, height, depth, pixels))
                expected = b"".join(bytes([y, 45, 87, 0]) * 32 for y in range(32))
                self.assertEqual(generate.gradient_noise(path), expected)

    def test_mask_uses_white_as_one_and_leftmost_pixel_as_low_bit(self):
        path = self.folder / "mask.bmp"
        black, white = bytes(4), b"\xff\xff\xff\0"
        expected = b"\x01\x80" + bytes(510) + b"\x04" + bytes(511)
        pixels = b"\x20" + bytes(511) + b"\x80\x01" + bytes(510)
        path.write_bytes(bitmap(4096, 2, 1, pixels, black + white))
        self.assertEqual(generate.mask_bits(path, 2), expected)
        inverted = bytes(255 - x for x in pixels)
        path.write_bytes(bitmap(4096, 2, 1, inverted, white + black))
        self.assertEqual(generate.mask_bits(path, 2), expected)
        path.write_bytes(path.read_bytes()[:-1])
        with self.assertRaises(ValueError):
            generate.mask_bits(path, 2)

    def test_edited_tables_are_checked_against_the_users_own_output(self):
        script = self.folder / "generate.py"
        shutil.copyfile(SOURCE / script.name, script)
        csv = self.folder / "color_transfer_half.csv"
        rows = (SOURCE / csv.name).read_text().splitlines()
        rows[1] = "0,0.25,0.5"
        csv.write_text("\n".join(rows), encoding="utf-8")
        output = self.folder / "custom data"
        command = [sys.executable, script, "--output", output, "color_transfer_half.bin"]
        resource = output / "color_transfer_half.bin"

        def compare():
            return subprocess.run(command + ["--check"], capture_output=True, text=True)

        self.assertNotEqual(compare().returncode, 0)
        self.assertFalse(output.exists())
        subprocess.run(command, check=True, capture_output=True)
        self.assertEqual(compare().returncode, 0)
        packed = resource.read_bytes()
        self.assertEqual(struct.unpack_from("<e", packed)[0], 0.25)
        self.assertEqual(struct.unpack_from("<e", packed, 8192)[0], 0.5)
        rows[1] = "0,0.75,0.5"
        csv.write_text("\n".join(rows), encoding="utf-8")
        self.assertNotEqual(compare().returncode, 0)
        self.assertEqual(resource.read_bytes(), packed)
        subprocess.run(command, check=True, capture_output=True)
        self.assertEqual(compare().returncode, 0)
        self.assertEqual(struct.unpack_from("<e", resource.read_bytes())[0], 0.75)

    def test_invalid_tables_do_not_replace_an_earlier_valid_output(self):
        script = self.folder / "generate.py"
        for name in ("generate.py", "gradient_noise.bmp", "srgb8_transport.csv"):
            shutil.copyfile(SOURCE / name, self.folder / name)
        table = self.folder / "srgb8_transport.csv"
        rows = table.read_text().splitlines()
        rows[-1] = "encode,4095,256"
        table.write_text("\n".join(rows), encoding="utf-8")
        resource = self.folder / "gradient_noise.bin"
        resource.write_bytes(b"previous output")
        result = subprocess.run([sys.executable, script, "--output", self.folder,
                                 "gradient_noise", "srgb8_transport"], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"srgb8_transport", result.stderr)
        self.assertEqual(resource.read_bytes(), b"previous output")


if __name__ == "__main__":
    unittest.main()
