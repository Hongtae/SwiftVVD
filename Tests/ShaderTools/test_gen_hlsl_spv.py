"""Filename grammar guards; run with python3 -m unittest discover -s Tests/ShaderTools."""
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[2] / "Sources/VUI/Resources/Shaders/gen_hlsl_spv.py"
spec = importlib.util.spec_from_file_location("gen_hlsl_spv", SCRIPT)
shader = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = shader
spec.loader.exec_module(shader)


class ShaderFilenameTests(unittest.TestCase):
    def configuration(self, name):
        return shader.shader_configuration(Path(name))

    def test_default_and_explicit_32_bit_output(self):
        implicit = self.configuration("paint.frag.hlsl")
        explicit = self.configuration("paint.32.frag.hlsl")
        self.assertEqual(implicit.output_bits, 32)
        self.assertEqual(explicit.output_bits, 32)
        self.assertEqual(implicit.name, explicit.name)

    def test_options_are_unordered_and_do_not_join_the_entry_name(self):
        first = self.configuration("paint.rte16.16.p16c.vert.hlsl")
        second = self.configuration("paint.p16c.16.rte16.vert.hlsl")
        self.assertEqual(first, second)
        self.assertEqual(first.name, "paint")
        self.assertEqual(first.stage, "vert")
        self.assertEqual(first.output_bits, 16)
        self.assertEqual(first.options, {"16", "rte16", "p16c"})

    def test_one_character_name_and_all_three_stages(self):
        for stage, profile in [("vert", "vs_6_2"), ("frag", "ps_6_2"), ("comp", "cs_6_2")]:
            with self.subTest(stage=stage):
                self.assertEqual(self.configuration(f"a.{stage}.hlsl").profile, profile)

    def test_hidden_files_are_skipped_before_parsing(self):
        for name in [".paint.frag.hlsl", ".frag.hlsl", ".paint.unknown.hlsl"]:
            with self.subTest(name=name):
                self.assertIsNone(self.configuration(name))

    def test_unknown_stage_or_extension_is_rejected(self):
        for name in ["paint.hlsl", "paint.geom.hlsl", "paint.frag.hlsli", "paint.frag.spv"]:
            with self.subTest(name=name):
                with self.assertRaisesRegex(ValueError, "Unsupported"):
                    self.configuration(name)

    def test_empty_options_are_not_discarded(self):
        for name in ["paint..frag.hlsl", "paint.16..wout.frag.hlsl", "paint.rte16..frag.hlsl"]:
            with self.subTest(name=name):
                with self.assertRaisesRegex(ValueError, "must not be empty"):
                    self.configuration(name)

    def test_unknown_and_duplicate_options_are_rejected(self):
        for name, error in [("paint.16.asdf.wout.frag.hlsl", "Unknown"),
                            ("paint.hr.frag.hlsl", "Unknown"),
                            ("paint.phc.frag.hlsl", "Unknown"),
                            ("paint.wh.frag.hlsl", "Unknown"),
                            ("paint.rte16.rte16.frag.hlsl", "Duplicate"),
                            ("paint.32.32.frag.hlsl", "Duplicate")]:
            with self.subTest(name=name):
                with self.assertRaisesRegex(ValueError, error):
                    self.configuration(name)

    def test_all_four_conflicting_combinations_are_rejected(self):
        for name in ["paint.16.32.frag.hlsl", "paint.wout.16.frag.hlsl",
                     "paint.wout.vert.hlsl", "paint.wout.comp.hlsl"]:
            with self.subTest(name=name):
                with self.assertRaises(ValueError):
                    self.configuration(name)

    def test_half_conversions_are_independent_of_output_width(self):
        for width in ["16", "32"]:
            with self.subTest(width=width):
                self.assertIn("p16c", self.configuration(f"paint.{width}.p16c.frag.hlsl").options)

    def test_widening_composes_with_rounding_and_conversion_preservation(self):
        value = self.configuration("paint.32.rte16.p16c.wout.frag.hlsl")
        self.assertEqual(value.output_bits, 32)
        self.assertEqual(value.options, {"32", "rte16", "p16c", "wout"})


class ShaderGenerationTests(unittest.TestCase):
    def test_pass_order_is_independent_of_filename_option_order(self):
        events = []
        def run(command, check):
            events.append("validate" if command[0] == "spirv-val" else "compile")
            if events[-1] == "compile":
                self.assertEqual(command[command.index("-E") + 1], "paint")
                self.assertEqual(command[command.index("-T") + 1], "ps_6_2")
                self.assertIn("-enable-16bit-types", command)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "paint.wout.p16c.rte16.32.frag.hlsl"
            with patch.object(shader.subprocess, "run", side_effect=run), \
                 patch.object(shader, "require_float32_fma_rounding", side_effect=lambda _: events.append("fma32")) as fma, \
                 patch.object(shader, "require_half_rounding", side_effect=lambda _: events.append("rte16")), \
                 patch.object(shader, "preserve_half_conversions", side_effect=lambda _: events.append("p16c")), \
                 patch.object(shader, "widen_half_fragment_outputs", side_effect=lambda _: events.append("wout")), \
                 patch.object(shader, "validate_output_width", side_effect=lambda *_: events.append("width")):
                shader.compile_shader(source, shader.shader_configuration(source), root,
                                      root / "SPIRV", Path("dxc"), Path("spirv-val"))
            fma.assert_called_once_with(root / "SPIRV" / source.with_suffix(".spv").name)
        self.assertEqual(events, ["compile", "fma32", "rte16", "p16c", "wout", "width", "validate"])

    def test_actual_output_interfaces_preserve_auxiliary_widths(self):
        resources = SCRIPT.parent / "SPIRV"
        half = resources / "path_color_task.16.frag.spv"
        wide = resources / "primitive_image.rte16.wout.frag.spv"
        self.assertEqual(shader.stage_output_widths(half), {16, 32})
        shader.validate_output_width(half, 16)
        with self.assertRaises(ValueError):
            shader.validate_output_width(half, 32)
        self.assertEqual(shader.stage_output_widths(wide), {32})
        shader.validate_output_width(wide, 32)
        with self.assertRaises(ValueError):
            shader.validate_output_width(wide, 16)

    def test_invalid_module_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "invalid.spv"
            for content in [b"", b"not a module", b"0" * 20]:
                path.write_bytes(content)
                with self.assertRaises(ValueError):
                    shader.stage_output_widths(path)


if __name__ == "__main__":
    unittest.main()
