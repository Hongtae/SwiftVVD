from pathlib import Path
import shutil
import struct
import subprocess
import sys


def shader_tool_path(name: str) -> Path:
    path_candidate = shutil.which(name)
    if path_candidate is not None:
        return Path(path_candidate).resolve()
    sys.exit(f"Required shader tool '{name}' was not found on PATH.")


def shader_configuration(path: Path) -> tuple[str, str, list[str]]:
    name = path.name
    configurations = {
        ".vert.hlsl": ("vs_6_0", []),
        ".frag.hlsl": ("ps_6_2", ["-enable-16bit-types"]),
        ".comp.hlsl": ("cs_6_0", []),
    }
    for suffix, (profile, options) in configurations.items():
        if name.endswith(suffix):
            entry_point = name.removesuffix(suffix)
            if name == "default.vert.hlsl":
                entry_point = "defaultVertex"
            return entry_point, profile, options
    raise ValueError(f"Unsupported HLSL shader filename: {name}")


def require_half_rounding(path: Path) -> None:
    # Add the entry-point contract after DXC optimizes the module. Inline
    # execution modes currently leave a redundant combined-image sampler.
    data = path.read_bytes()
    words = list(struct.unpack(f"<{len(data) // 4}I", data))
    if len(words) < 5 or words[0] != 0x07230203 or words[1] < 0x00010400:
        raise ValueError("Float controls require a SPIR-V 1.4 or later module")
    instructions = []
    entry_points = []
    offset = 5
    while offset < len(words):
        count = words[offset] >> 16
        if count == 0 or offset + count > len(words):
            raise ValueError("Invalid SPIR-V instruction")
        instruction = words[offset:offset + count]
        opcode = instruction[0] & 0xffff
        if opcode == 15:  # OpEntryPoint
            entry_points.append(instruction[2])
        instructions.append(instruction)
        offset += count
    if len(entry_points) != 1:
        raise ValueError("Expected one shader entry point")
    if not any(row == [(2 << 16) | 17, 4467] for row in instructions):
        instructions.insert(0, [(2 << 16) | 17, 4467])  # RoundingModeRTE capability
    execution = [(4 << 16) | 16, entry_points[0], 4462, 16]
    if execution not in instructions:
        insertion = max(i for i, row in enumerate(instructions)
                        if row[0] & 0xffff in (15, 16)) + 1
        instructions.insert(insertion, execution)
    output = words[:5] + [word for row in instructions for word in row]
    path.write_bytes(struct.pack(f"<{len(output)}I", *output))


shader_path = Path(__file__).resolve().parent
hlsl_path = shader_path / "HLSL"
spirv_path = shader_path / "SPIRV"
dxc = shader_tool_path("dxc")
spirv_val = shader_tool_path("spirv-val")

print("dxc:", dxc)
print("spirv_val:", spirv_val)
print("hlsl_path:", hlsl_path)
print("spirv_path:", spirv_path)

input_paths = sorted(hlsl_path.rglob("*.hlsl"))
if sys.argv[1:]:
    requested = set(sys.argv[1:])
    input_paths = [path for path in input_paths if path.name in requested]
    missing = requested - {path.name for path in input_paths}
    if missing:
        sys.exit(f"Unknown shader filenames: {', '.join(sorted(missing))}")

for input_path in input_paths:
    entry_point, profile, options = shader_configuration(input_path)
    relative_path = input_path.relative_to(hlsl_path).with_suffix(".spv")
    output_path = spirv_path / relative_path
    output_path.parent.mkdir(parents=True, exist_ok=True)
    command = [
        str(dxc),
        "-spirv",
        "-O3",
        "-fspv-target-env=vulkan1.3",
        *options,
        "-T",
        profile,
        "-E",
        entry_point,
        "-Fo",
        str(output_path),
        str(input_path),
    ]
    print("input_file:", input_path)
    print("output_file:", output_path)
    subprocess.run(command, check=True)
    if input_path.name in ("primitive_image.frag.hlsl", "primitive_image_blend.frag.hlsl", "task_color_matrix.frag.hlsl") or input_path.name.startswith(("task_image", "layer_image", "task_color_matrix", "path_image_task")):
        require_half_rounding(output_path)
    subprocess.run(
        [str(spirv_val), "--target-env", "vulkan1.3", str(output_path)],
        check=True,
    )
