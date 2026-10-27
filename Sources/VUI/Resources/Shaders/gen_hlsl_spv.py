# Filename contract for option-based shader configuration
#
# Format:
#   <name>[.<option>...].<vert|frag|comp>.hlsl
#
# Parsing:
#   1. Skip hidden files whose basename starts with '.'.
#   2. Match and remove one exact stage suffix: .vert.hlsl, .frag.hlsl,
#      or .comp.hlsl.
#   3. Split the remaining string on '.', preserving empty components.
#      components[0] is the shader name and must contain at least one character.
#      All subsequent components are options; '.' is reserved as a separator
#      and cannot appear within the shader name.
#   4. Reject empty names/options, unknown options, duplicate options, and the
#      conflicting combinations listed below. Never discard empty components
#      before validation: 'abcd.16..wout.frag.hlsl' has an empty option.
#
# Options (order in the filename is unrestricted):
#   .16     Select a 16-bit floating-point output variant. Auxiliary outputs
#           retain their declared types; fixed built-ins retain their ABI.
#   .32     Floating-point user outputs are 32-bit; optional (the default).
#   .rte16  Require Half round-to-nearest, ties-to-even (RTE).
#   .p16c   Preserve explicit Half conversion boundaries through optimization.
#   .wout   Widen Half fragment outputs to 32-bit while retaining Half arithmetic.
#
# Output width is 16-bit when .16 is present and 32-bit otherwise. An explicit
# .32 selects the same default. .p16c is independent of output width: it may be
# combined with .16, and is not enabled automatically by .16.
#
# Invalid combinations:
#   .16 + .32
#   .16 + .wout
#   .wout + .vert.hlsl
#   .wout + .comp.hlsl
# Thus, .wout is fragment-only and always produces 32-bit output.
#
# Processing order (independent of option order in the filename):
#   Parse and validate -> DXC -> guaranteed Float32 FMA controls -> rte16 -> p16c -> wout
#   -> validate final output width -> spirv-val. Apply each optional pass only when its token is present.
#
# Examples:
#   test_color.frag.hlsl
#       32-bit output, no optional passes.
#   test_color.rte16.p16c.frag.hlsl
#       32-bit output, rte16 then p16c.
#   test_color.16.rte16.p16c.frag.hlsl
#       16-bit output, rte16 then p16c.
#   test_color.rte16.16.vert.hlsl
#       16-bit vertex output, rte16.
#   test_color.32.rte16.p16c.wout.frag.hlsl
#       32-bit output, rte16 then p16c then wout.
#   .test_color.rte16.frag.hlsl
#       Hidden file; skipped before parsing.
#

from dataclasses import dataclass
from pathlib import Path
from typing import Optional
import shutil
import struct
import subprocess
import sys


def shader_tool_path(name: str) -> Path:
    path_candidate = shutil.which(name)
    if path_candidate is not None:
        return Path(path_candidate).resolve()
    sys.exit(f"Required shader tool '{name}' was not found on PATH.")


@dataclass(frozen=True)
class ShaderConfiguration:
    name: str
    stage: str
    options: frozenset[str]

    @property
    def output_bits(self) -> int:
        return 16 if "16" in self.options else 32

    @property
    def profile(self) -> str:
        return {"vert": "vs_6_2", "frag": "ps_6_2", "comp": "cs_6_2"}[self.stage]


def shader_configuration(path: Path) -> Optional[ShaderConfiguration]:
    filename = path.name
    if filename.startswith("."):
        return None
    for stage in ("vert", "frag", "comp"):
        suffix = f".{stage}.hlsl"
        if filename.endswith(suffix):
            break
    else:
        raise ValueError(f"Unsupported HLSL shader filename: {filename}")

    components = filename.removesuffix(suffix).split(".")
    if any(component == "" for component in components):
        raise ValueError(f"Shader name and options must not be empty: {filename}")
    name, *tokens = components
    supported = {"16", "32", "rte16", "p16c", "wout"}
    unknown = set(tokens) - supported
    if unknown:
        raise ValueError(f"Unknown shader options {', '.join(sorted(unknown))}: {filename}")
    if len(tokens) != len(set(tokens)):
        raise ValueError(f"Duplicate shader options: {filename}")
    options = frozenset(tokens)
    if {"16", "32"} <= options:
        raise ValueError(f".16 and .32 cannot be combined: {filename}")
    if {"16", "wout"} <= options:
        raise ValueError(f".16 and .wout cannot be combined: {filename}")
    if "wout" in options and stage != "frag":
        raise ValueError(f".wout requires a fragment shader: {filename}")
    return ShaderConfiguration(name, stage, options)


def require_float32_fma_rounding(path: Path) -> None:
    # Explicit guaranteed FMA instructions require RTE and NoContraction.
    # Legacy GLSL.std.450 Fma instructions retain their original contract.
    data = path.read_bytes()
    words = list(struct.unpack(f"<{len(data) // 4}I", data))
    instructions = []
    float32_types = set()
    fused_results = []
    entry_points = []
    offset = 5
    while offset < len(words):
        count = words[offset] >> 16
        if count == 0 or offset + count > len(words):
            raise ValueError("Invalid SPIR-V instruction")
        row = words[offset:offset + count]
        opcode = row[0] & 0xffff
        if opcode == 22 and row[2] == 32:  # OpTypeFloat
            float32_types.add(row[1])
        elif opcode == 15:
            entry_points.append(row[2])
        elif opcode == 4427 and row[1] in float32_types:  # OpFmaKHR
            fused_results.append(row[2])
        instructions.append(row)
        offset += count
    if not fused_results:
        return
    if len(entry_points) != 1:
        raise ValueError("Expected one shader entry point for guaranteed FMA")
    capability = [(2 << 16) | 17, 4467]
    if capability not in instructions:
        instructions.insert(0, capability)
    execution = [(4 << 16) | 16, entry_points[0], 4462, 32]
    if execution not in instructions:
        insertion = max(i for i, row in enumerate(instructions)
                        if row[0] & 0xffff in (15, 16)) + 1
        instructions.insert(insertion, execution)
    insertion = next(i for i, row in enumerate(instructions)
                     if row[0] & 0xffff in (19, 20, 21, 22))
    for result in fused_results:
        decoration = [(3 << 16) | 71, result, 42]
        if decoration not in instructions:
            instructions.insert(insertion, decoration)
            insertion += 1
    output = words[:5] + [word for row in instructions for word in row]
    path.write_bytes(struct.pack(f"<{len(output)}I", *output))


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


def preserve_half_conversions(path: Path) -> None:
    # Keep explicit binary16 conversions observable in Float32 shaders.
    # Their rounding boundaries must survive expression simplification.
    data = path.read_bytes()
    words = list(struct.unpack(f"<{len(data) // 4}I", data))
    if len(words) < 5 or words[0] != 0x07230203:
        raise ValueError("Invalid SPIR-V module")
    instructions = []
    offset = 5
    while offset < len(words):
        count = words[offset] >> 16
        if count == 0 or offset + count > len(words):
            raise ValueError("Invalid SPIR-V instruction")
        instructions.append(words[offset:offset + count])
        offset += count
    glsl_imports = {
        row[1] for row in instructions
        if row[0] & 0xffff == 11 and
        struct.pack(f"<{len(row) - 2}I", *row[2:]).split(b"\0", 1)[0] == b"GLSL.std.450"
    }
    results = [row[2] for row in instructions
               if row[0] & 0xffff == 12 and row[3] in glsl_imports and row[4] == 62]
    if not results:
        raise ValueError("Expected explicit Half conversions")
    annotations = [[(3 << 16) | 71, result, 42] for result in results]
    annotations = [row for row in annotations if row not in instructions]
    insertion = next(i for i, row in enumerate(instructions)
                     if 19 <= row[0] & 0xffff <= 39)
    instructions[insertion:insertion] = annotations
    output = words[:5] + [word for row in instructions for word in row]
    path.write_bytes(struct.pack(f"<{len(output)}I", *output))


def widen_half_fragment_outputs(path: Path) -> None:
    # These entries are loaded without requiring 16-bit stage I/O. Retain
    # their Half arithmetic and convert only the final interface stores.
    data = path.read_bytes()
    words = list(struct.unpack(f"<{len(data) // 4}I", data))
    if len(words) < 5 or words[0] != 0x07230203:
        raise ValueError("Invalid SPIR-V module")
    instructions = []
    offset = 5
    while offset < len(words):
        count = words[offset] >> 16
        if count == 0 or offset + count > len(words):
            raise ValueError("Invalid SPIR-V instruction")
        instructions.append((words[offset] & 0xffff,
                             words[offset + 1:offset + count]))
        offset += count
    if (17, [4436]) not in instructions:  # StorageInputOutput16
        raise ValueError(f"Expected Half fragment output: {path.name}")
    types = {args[0]: (op, args[1:]) for op, args in instructions if 19 <= op <= 39}
    bound = words[3]
    added = []

    def type_id(op: int, args: list[int]) -> int:
        nonlocal bound
        for identifier, definition in types.items():
            if definition == (op, args):
                return identifier
        identifier = bound
        bound += 1
        types[identifier] = (op, args)
        added.append((op, [identifier] + args))
        return identifier

    def widened(identifier: int) -> int:
        op, args = types[identifier]
        if op == 22 and args == [16]:  # OpTypeFloat
            return type_id(22, [32])
        if op == 23:  # OpTypeVector
            scalar = widened(args[0])
            if scalar != args[0]:
                return type_id(23, [scalar, args[1]])
        return identifier

    outputs = {}
    variables = {}
    for index, (op, args) in enumerate(instructions):
        if op != 59 or args[2] not in (1, 3):  # OpVariable, Input/Output
            continue
        pointer, identifier, storage = args[:3]
        pointer_op, pointer_args = types[pointer]
        if pointer_op != 32:
            raise ValueError("Expected an interface pointer")
        old_type = pointer_args[1]
        new_type = widened(old_type)
        if new_type == old_type:
            continue
        if storage != 3 or len(args) != 3:
            raise ValueError("Only uninitialized Half outputs can be widened")
        outputs[identifier] = new_type
        variables[index] = (59, [type_id(32, [3, new_type]), identifier, storage])
    if not outputs:
        raise ValueError("Expected a direct Half fragment output")
    result = []
    inserted = False
    stores = 0
    for index, (op, args) in enumerate(instructions):
        if (op, args) == (17, [4436]):
            continue
        if not inserted and op in (59, 54):  # Before globals/functions
            result.extend(added)
            inserted = True
        if index in variables:
            result.append(variables[index])
        elif op == 62 and args[0] in outputs:  # OpStore
            result.append((115, [outputs[args[0]], bound, args[1]]))  # OpFConvert
            result.append((62, [args[0], bound] + args[2:]))
            bound += 1
            stores += 1
        else:
            if op in (61, 65, 66, 67) and len(args) > 2 and args[2] in outputs:
                raise ValueError("Fragment outputs must only receive direct stores")
            result.append((op, args))
    if stores == 0:
        raise ValueError("Expected a fragment output store")
    words[3] = bound
    output = words[:5]
    for op, args in result:
        output.extend([((len(args) + 1) << 16) | op] + args)
    path.write_bytes(struct.pack(f"<{len(output)}I", *output))


def stage_output_widths(path: Path) -> set[int]:
    """Read floating-point user outputs; fixed built-in outputs keep their ABI."""
    data = path.read_bytes()
    if len(data) < 20 or len(data) % 4:
        raise ValueError(f"Invalid SPIR-V module: {path.name}")
    words = struct.unpack(f"<{len(data) // 4}I", data)
    if words[0] != 0x07230203:
        raise ValueError(f"Invalid SPIR-V module: {path.name}")
    types = {}
    outputs = []
    builtins = set()
    builtin_members = set()
    offset = 5
    while offset < len(words):
        count = words[offset] >> 16
        if count == 0 or offset + count > len(words):
            raise ValueError(f"Invalid SPIR-V instruction: {path.name}")
        opcode = words[offset] & 0xffff
        args = words[offset + 1:offset + count]
        if 19 <= opcode <= 39:
            types[args[0]] = (opcode, args[1:])
        elif opcode == 59 and args[2] == 3:  # Output variable
            outputs.append((args[1], args[0]))
        elif opcode == 71 and args[1] == 11:  # BuiltIn decoration
            builtins.add(args[0])
        elif opcode == 72 and args[2] == 11:  # BuiltIn struct member
            builtin_members.add((args[0], args[1]))
        offset += count

    def widths(identifier: int) -> set[int]:
        opcode, args = types[identifier]
        if opcode == 22:  # Floating-point scalar
            return {args[0]}
        if opcode in (23, 24, 28, 29):  # Vector, matrix or array
            return widths(args[0])
        if opcode == 32:  # Pointer
            return widths(args[1])
        if opcode == 30:  # Struct
            result = set()
            for member, member_type in enumerate(args):
                if (identifier, member) not in builtin_members:
                    result.update(widths(member_type))
            return result
        return set()

    result = set()
    for identifier, output_type in outputs:
        if identifier not in builtins:
            result.update(widths(output_type))
    return result


def validate_output_width(path: Path, output_bits: int) -> None:
    widths = stage_output_widths(path)
    # Half color variants can retain Float32 auxiliary coverage/layer outputs.
    # Fixed built-ins and shaders without floating-point user outputs are
    # independent of this interface selection.
    valid = 16 in widths if output_bits == 16 else widths <= {32}
    if not valid:
        actual = ", ".join(str(width) for width in sorted(widths)) or "none"
        raise ValueError(f"Expected {output_bits}-bit output; found {actual}: {path.name}")


def compile_shader(input_path: Path, configuration: ShaderConfiguration,
                   hlsl_path: Path, spirv_path: Path, dxc: Path, spirv_val: Path) -> None:
    relative_path = input_path.relative_to(hlsl_path).with_suffix(".spv")
    output_path = spirv_path / relative_path
    output_path.parent.mkdir(parents=True, exist_ok=True)
    command = [str(dxc), "-spirv", "-O3", "-fspv-target-env=vulkan1.3",
               "-enable-16bit-types", "-T", configuration.profile,
               "-E", configuration.name, "-Fo", str(output_path), str(input_path)]
    print("input_file:", input_path)
    print("output_file:", output_path)
    subprocess.run(command, check=True)
    require_float32_fma_rounding(output_path)
    for option, transform in (("rte16", require_half_rounding),
                              ("p16c", preserve_half_conversions),
                              ("wout", widen_half_fragment_outputs)):
        if option in configuration.options:
            transform(output_path)
    validate_output_width(output_path, configuration.output_bits)
    subprocess.run([str(spirv_val), "--target-env", "vulkan1.3", str(output_path)], check=True)


def main(arguments: list[str]) -> None:
    shader_path = Path(__file__).resolve().parent
    hlsl_path = shader_path / "HLSL"
    spirv_path = shader_path / "SPIRV"
    requested = {name for name in arguments if not Path(name).name.startswith(".")}
    candidates = [path for path in sorted(hlsl_path.rglob("*.hlsl"))
                  if not path.name.startswith(".")]
    if arguments:
        candidates = [path for path in candidates if path.name in requested]
        missing = requested - {path.name for path in candidates}
        if missing:
            raise ValueError(f"Unknown shader filenames: {', '.join(sorted(missing))}")
    # Validate every selected filename before any compiler writes an artifact.
    inputs = [(path, shader_configuration(path)) for path in candidates]
    dxc = shader_tool_path("dxc")
    spirv_val = shader_tool_path("spirv-val")
    print("dxc:", dxc)
    print("spirv_val:", spirv_val)
    print("hlsl_path:", hlsl_path)
    print("spirv_path:", spirv_path)
    for path, configuration in inputs:
        if configuration is not None:
            compile_shader(path, configuration, hlsl_path, spirv_path, dxc, spirv_val)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
