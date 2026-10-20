#include "spirv_cross_support.h"

// Compile the upstream C wrapper here so extensions can access its opaque
// handles. Do not also compile spirv_cross_c.cpp as a separate source.
#include "../Sources/spirv_cross_c.cpp"

#include <algorithm>
#include <map>
#include <set>
#include <vector>

namespace
{
// Select a scalar leaf by its composite index path. Keeping the path through
// recursive operations also supports scalar expressions that extract a vector
// component, without materializing unrelated (possibly undefined) components.
// See the C API comment in spirv_cross_support.h for upstream upgrade/removal
// criteria before replacing this evaluator with upstream calls.
class ConstantEvaluator
{
    using Path = std::vector<uint32_t>;
    using Key = std::pair<uint32_t, Path>;
    const spirv_cross::Compiler &compiler;
    std::map<Key, uint32_t> values;
    std::set<Key> pending;

    const spirv_cross::Variant &node(uint32_t id) const
    {
        const auto &ids = compiler.get_ir().ids;
        if (id == 0 || id >= ids.size())
            SPIRV_CROSS_THROW("Constant ID is out of bounds.");
        return ids[id];
    }

    const spirv_cross::SPIRType &type(uint32_t id) const
    {
        const auto &value = node(id);
        if (value.get_type() == spirv_cross::TypeConstant)
            return compiler.get_type(spirv_cross::variant_get<spirv_cross::SPIRConstant>(value).constant_type);
        if (value.get_type() == spirv_cross::TypeConstantOp)
            return compiler.get_type(spirv_cross::variant_get<spirv_cross::SPIRConstantOp>(value).basetype);
        SPIRV_CROSS_THROW("Expected a constant or specialization constant expression.");
    }

    static void checkLeafType(const spirv_cross::SPIRType &t)
    {
        using Type = spirv_cross::SPIRType;
        if (!t.array.empty() || t.columns != 1 || t.vecsize < 1 || t.vecsize > 4 ||
            (!((t.basetype == Type::UInt || t.basetype == Type::Int) && t.width == 32) &&
                t.basetype != Type::Boolean))
            SPIRV_CROSS_THROW("Constant evaluation requires Boolean or 32-bit integer scalars/vectors.");
    }

    static uint32_t component(const spirv_cross::SPIRType &t, const Path &path)
    {
        checkLeafType(t);
        if (t.vecsize == 1 && path.empty())
            return 0;
        if (t.vecsize > 1 && path.size() == 1 && path[0] < t.vecsize)
            return path[0];
        SPIRV_CROSS_THROW("Constant component is out of bounds.");
    }

    // Avoid implementation-defined unsigned-to-signed conversion and C++
    // signed overflow. Arithmetic results are narrowed modulo 2^32 below.
    static int64_t signedValue(uint32_t v)
    {
        return v & 0x80000000u ? int64_t(v) - 0x100000000LL : int64_t(v);
    }

    uint32_t evaluate(uint32_t id, const Path &path)
    {
        const Key key{id, path};
        auto found = values.find(key);
        if (found != values.end())
            return found->second;
        if (pending.size() >= 256 || !pending.insert(key).second)
            SPIRV_CROSS_THROW("Cyclic or excessively deep constant expression.");
        const uint32_t result = evaluateNode(id, path);
        pending.erase(key);
        values.emplace(key, result);
        return result;
    }

    uint32_t evaluateNode(uint32_t id, const Path &path)
    {
        const auto &value = node(id);
        const auto &t = type(id);
        if (value.get_type() == spirv_cross::TypeConstant)
        {
            const auto &constant = spirv_cross::variant_get<spirv_cross::SPIRConstant>(value);
            if (constant.replicated)
                SPIRV_CROSS_THROW("Replicated constant composites are unsupported.");
            if (!t.array.empty() || t.basetype == spirv_cross::SPIRType::Struct)
            {
                if (path.empty() || path[0] >= constant.subconstants.size())
                    SPIRV_CROSS_THROW("Unsupported or out-of-bounds constant composite selection.");
                return evaluate(constant.subconstants[path[0]], Path(path.begin() + 1, path.end()));
            }
            const auto lane = component(t, path);
            // SPIRV-Cross snapshots composite values while parsing. The IDs
            // retain the live dependency on specialization leaves/expressions.
            const auto dependency = constant.specialization_constant_id(0, lane);
            const auto result = dependency ? evaluate(dependency, {}) : constant.scalar(0, lane);
            return t.basetype == spirv_cross::SPIRType::Boolean ? uint32_t(result != 0) : result;
        }

        const auto &op = spirv_cross::variant_get<spirv_cross::SPIRConstantOp>(value);
        const auto &args = op.arguments;
        auto arity = [&](size_t count) {
            if (args.size() != count)
                SPIRV_CROSS_THROW("Unexpected constant expression operand count.");
        };

        switch (op.opcode)
        {
        case spv::OpCompositeExtract:
        {
            if (args.size() < 2)
                SPIRV_CROSS_THROW("CompositeExtract requires an index.");
            Path selected(args.begin() + 1, args.end());
            selected.insert(selected.end(), path.begin(), path.end());
            return evaluate(args[0], selected);
        }
        case spv::OpCompositeInsert:
        {
            if (args.size() < 3)
                SPIRV_CROSS_THROW("CompositeInsert requires an index.");
            const size_t count = args.size() - 2;
            if (path.size() >= count && std::equal(args.begin() + 2, args.end(), path.begin()))
                return evaluate(args[0], Path(path.begin() + count, path.end()));
            return evaluate(args[1], path);
        }
        case spv::OpVectorShuffle:
        {
            const auto lane = component(t, path);
            arity(2 + t.vecsize);
            const auto selected = args[2 + lane];
            const auto &first = type(args[0]);
            const auto &second = type(args[1]);
            checkLeafType(first);
            checkLeafType(second);
            if (selected >= first.vecsize + second.vecsize)
                SPIRV_CROSS_THROW("Undefined or out-of-bounds VectorShuffle component.");
            return selected < first.vecsize ? evaluate(args[0], {selected})
                                           : evaluate(args[1], {selected - first.vecsize});
        }
        case spv::OpSelect:
        {
            arity(3);
            const auto &condition = type(args[0]);
            checkLeafType(condition);
            return evaluate(args[0], condition.vecsize == 1 ? Path{} : path) != 0
                ? evaluate(args[1], path) : evaluate(args[2], path);
        }
        default:
            break;
        }

        component(t, path);
        auto operand = [&](size_t index) { return evaluate(args[index], path); };
        switch (op.opcode)
        {
        case spv::OpSNegate:
            arity(1);
            return 0u - operand(0);
        case spv::OpNot:
            arity(1);
            return ~operand(0);
        case spv::OpLogicalNot:
            arity(1);
            return operand(0) == 0;
        default:
            break;
        }

        arity(2);
        const uint32_t a = operand(0), b = operand(1);
        switch (op.opcode)
        {
        case spv::OpIAdd: return a + b;
        case spv::OpISub: return a - b;
        case spv::OpIMul: return a * b;
        case spv::OpBitwiseAnd: return a & b;
        case spv::OpBitwiseOr: return a | b;
        case spv::OpBitwiseXor: return a ^ b;
        case spv::OpLogicalAnd: return a != 0 && b != 0;
        case spv::OpLogicalOr: return a != 0 || b != 0;
        case spv::OpLogicalEqual:
        case spv::OpIEqual: return a == b;
        case spv::OpLogicalNotEqual:
        case spv::OpINotEqual: return a != b;
        case spv::OpULessThan: return a < b;
        case spv::OpULessThanEqual: return a <= b;
        case spv::OpUGreaterThan: return a > b;
        case spv::OpUGreaterThanEqual: return a >= b;
        case spv::OpSLessThan: return signedValue(a) < signedValue(b);
        case spv::OpSLessThanEqual: return signedValue(a) <= signedValue(b);
        case spv::OpSGreaterThan: return signedValue(a) > signedValue(b);
        case spv::OpSGreaterThanEqual: return signedValue(a) >= signedValue(b);
        case spv::OpShiftLeftLogical:
        case spv::OpShiftRightLogical:
        case spv::OpShiftRightArithmetic:
            if (b >= 32)
                SPIRV_CROSS_THROW("Constant shift must be less than 32.");
            if (op.opcode == spv::OpShiftLeftLogical)
                return a << b;
            if (op.opcode == spv::OpShiftRightLogical || b == 0 || !(a & 0x80000000u))
                return a >> b;
            return (a >> b) | (~0u << (32 - b));
        case spv::OpUDiv:
        case spv::OpUMod:
            if (b == 0)
                SPIRV_CROSS_THROW("Division by zero in constant expression.");
            return op.opcode == spv::OpUDiv ? a / b : a % b;
        case spv::OpSDiv:
        case spv::OpSRem:
        case spv::OpSMod:
        {
            if (b == 0 || (a == 0x80000000u && b == 0xffffffffu))
                SPIRV_CROSS_THROW("Undefined signed division in constant expression.");
            const int64_t x = signedValue(a), y = signedValue(b);
            if (op.opcode == spv::OpSDiv)
                return uint32_t(x / y);
            int64_t remainder = x % y;
            if (op.opcode == spv::OpSMod && remainder != 0 && (remainder < 0) != (y < 0))
                remainder += y;
            return uint32_t(remainder);
        }
        default:
            SPIRV_CROSS_THROW("Unsupported constant expression opcode.");
        }
    }

public:
    explicit ConstantEvaluator(const spirv_cross::Compiler &compiler) : compiler(compiler) {}

    uint32_t evaluate(uint32_t id, unsigned lane, bool scalarOnly)
    {
        const auto &t = type(id);
        checkLeafType(t);
        if (lane >= t.vecsize || (scalarOnly && t.vecsize != 1))
            SPIRV_CROSS_THROW("Expected a scalar or a valid vector component.");
        return evaluate(id, t.vecsize == 1 ? Path{} : Path{lane});
    }
};

spvc_result evaluateConstant(spvc_compiler compiler, SpvId id, unsigned component,
                             bool scalarOnly, unsigned *value)
{
    if (!compiler)
        return SPVC_ERROR_INVALID_ARGUMENT;

    SPVC_BEGIN_SAFE_SCOPE
    {
        if (!value)
        {
            compiler->context->report_error("Output value must not be null.");
            return SPVC_ERROR_INVALID_ARGUMENT;
        }
        ConstantEvaluator evaluator(*compiler->compiler);
        *value = evaluator.evaluate(id, component, scalarOnly);
    }
    SPVC_END_SAFE_SCOPE(compiler->context, SPVC_ERROR_UNSUPPORTED_SPIRV)
    return SPVC_SUCCESS;
}
}

extern "C" spvc_result spvc_support_evaluate_constant_u32(
    spvc_compiler compiler, SpvId id, unsigned *value)
{
    return evaluateConstant(compiler, id, 0, true, value);
}

extern "C" spvc_result spvc_support_evaluate_constant_u32_component(
    spvc_compiler compiler, SpvId id, unsigned component, unsigned *value)
{
    return evaluateConstant(compiler, id, component, false, value);
}
