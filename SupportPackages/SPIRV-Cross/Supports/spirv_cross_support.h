#pragma once

#include "../Sources/spirv_cross_c.h"

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Evaluate a scalar Boolean / 32-bit integer constant or OpSpecConstantOp
 * expression. Integer results are returned as unsigned 32-bit bit patterns.
 *
 * Needed because vulkan-sdk-1.4.357.0 exposes no C expression evaluator and its
 * C++ evaluator lacks vector/composite operations used by array lengths,
 * LocalSizeId and WorkgroupSize. This implementation reads the existing IR;
 * it does not modify upstream sources or the caller's SPIR-V.
 *
 * On upstream upgrades, inspect Compiler::evaluate_constant_u32 and
 * evaluate_spec_constant_u32 in Sources/spirv_cross.cpp/.hpp. Require vector
 * expressions, CompositeExtract/Insert, VectorShuffle, Select and nested
 * arrays/structures, including reevaluation after specialization overrides.
 * Delegate BOTH APIs below to upstream, without our evaluator as a fallback,
 * and run VVDTests' ShaderConstantExpressionTests and ShaderEntryPointTests.
 * The vector_workgroup fixtures must yield (3,2,2) and (2,3,1), not LocalSize
 * (1,1,1). Also check default/override/default on the same compiler and error
 * output preservation; use UBSan for arithmetic boundaries. Tests passing
 * through our evaluator do not prove upstream is fixed.
 * Keep a thin C bridge unless spirv_cross_c.h/.cpp provides equivalent
 * expression/component evaluation and error handling; stored-value getters
 * are insufficient. MSL code generation and MoltenVK's bundled evaluator
 * must be checked separately.
 *
 * Supports Boolean / 32-bit integer scalar/vector arithmetic, bitwise, shift,
 * comparison, logical, Select and composite operations described above.
 * Floating-point, other integer widths, pointers and extensions are unsupported.
 * Apply overrides with upstream constant setters before calling. Evaluation
 * follows constituent IDs, retains no handles, mutates no IR and caches nothing
 * between calls. Keep the compiler/context alive and do not mutate them
 * concurrently.
 *
 * Output is written only on SPVC_SUCCESS. Null arguments return
 * SPVC_ERROR_INVALID_ARGUMENT; evaluation failures return
 * SPVC_ERROR_UNSUPPORTED_SPIRV with a context error message. These include
 * unsupported operations, invalid IDs/indices, cyclic or >256-deep dependencies,
 * undefined shuffle selections, zero division, signed division overflow and
 * shifts >=32. Exceptions use the upstream C wrapper's safe-scope machinery.
 * This API does not replace SPIR-V validation or alter upstream compilation.
 */
SPVC_PUBLIC_API spvc_result spvc_support_evaluate_constant_u32(
    spvc_compiler compiler, SpvId id, unsigned *value);

/*
 * Evaluate a zero-based scalar/vector component under the same contracts.
 * Scalars accept only component 0; WorkgroupSize vectors use components 0..2.
 */
SPVC_PUBLIC_API spvc_result spvc_support_evaluate_constant_u32_component(
    spvc_compiler compiler, SpvId id, unsigned component, unsigned *value);

#ifdef __cplusplus
}
#endif
