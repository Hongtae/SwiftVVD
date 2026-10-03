import Foundation
import XCTest
import VVD

final class ShaderConstantExpressionTests: XCTestCase {
    func testIntegerExpressionsPreserveSPIRVBitPatterns() throws {
        let data = try XCTUnwrap(Data(base64Encoded: Self.fixtures["arithmetic"]!))
        let shader = try XCTUnwrap(SPIRVModule(data: data))
        let expected: [String: Int] = [
            "wrap": 1,
            "negate": 2147483648,
            "arithmeticShift": 4294967295,
            "logicalShift": 1,
            "leftShift": 2147483648,
            "signedDivide": 4294967294,
            "signedRemainder": 4294967295,
            "signedModulo": 2,
            "negativeModulo": 4294967294,
            "comparison": 2,
            "unselectedUndefined": 2,
        ]
        XCTAssertEqual(shader.functions.count, expected.count)
        for function in shader.functions {
            XCTAssertEqual(function.threadgroupSize.x, expected[function.name], function.name)
            XCTAssertEqual(function.threadgroupSize.y, 1)
            XCTAssertEqual(function.threadgroupSize.z, 1)
        }
    }

    func testUnsupportedOrUndefinedConstantsRejectShaderWithoutAborting() throws {
        for name in Self.fixtures.keys.sorted() where name != "arithmetic" {
            let data = try XCTUnwrap(Data(base64Encoded: Self.fixtures[name]!))
            XCTAssertNil(SPIRVModule(data: data), name)
        }
        // A failed evaluation must not poison subsequent compiler instances.
        let data = try XCTUnwrap(Data(base64Encoded: Self.fixtures["arithmetic"]!))
        XCTAssertNotNil(SPIRVModule(data: data))
    }

    // Assembled and validated with spirv-as / spirv-val --target-env vulkan1.3.
    // The source recipes below retain the inputs independently of the evaluator.
    private static let fixtures: [String: String] = [
        "replicated": "AwIjBwAGAQAAAAcACQAAAAAAAAARAAIAAQAAABEAAgCIFwAACgAJAFNQVl9FWFRfcmVwbGljYXRlZF9jb21wb3NpdGVzAAAADgADAAAAAAABAAAADwAFAAUAAAABAAAAbWFpbgAAAAAQAAYAAQAAABEAAAABAAAAAQAAAAEAAABHAAQAAgAAAAsAAAAZAAAAEwACAAMAAAAhAAMABAAAAAMAAAAVAAQABQAAACAAAAAAAAAAFwAEAAYAAAAFAAAAAwAAADIABAAFAAAABwAAAAIAAABuEQQABgAAAAIAAAAHAAAANgAFAAMAAAABAAAAAAAAAAQAAAD4AAIACAAAAP0AAQA4AAEA",
        "arithmetic": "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",
        "zeroDivision": "AwIjBwAGAQAAAAcAFgAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABQAFAAAAAQAAAG1haW4AAAAASwEGAAEAAAAmAAAAAgAAAAMAAAADAAAAEwACAAQAAAAhAAMABQAAAAQAAAAVAAQABgAAACAAAAAAAAAAFQAEAAcAAAAgAAAAAQAAABQAAgAIAAAAKwAEAAYAAAAJAAAAAAAAACsABAAGAAAAAwAAAAEAAAArAAQABgAAAAoAAAACAAAAKwAEAAYAAAALAAAA/////ysABAAHAAAADAAAAAAAAIArAAQABwAAAA0AAAD5////KwAEAAcAAAAOAAAABwAAACsABAAHAAAADwAAAAMAAAArAAQABwAAABAAAAD9////KwAEAAcAAAARAAAA/////ysABAAGAAAAEgAAAB8AAAArAAQABgAAABMAAAAgAAAAKgADAAgAAAAUAAAANAAGAAYAAAACAAAAhgAAAAMAAAAJAAAANgAFAAQAAAABAAAAAAAAAAUAAAD4AAIAFQAAAP0AAQA4AAEA",
        "shiftWidth": "AwIjBwAGAQAAAAcAFgAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABQAFAAAAAQAAAG1haW4AAAAASwEGAAEAAAAmAAAAAgAAAAMAAAADAAAAEwACAAQAAAAhAAMABQAAAAQAAAAVAAQABgAAACAAAAAAAAAAFQAEAAcAAAAgAAAAAQAAABQAAgAIAAAAKwAEAAYAAAAJAAAAAAAAACsABAAGAAAAAwAAAAEAAAArAAQABgAAAAoAAAACAAAAKwAEAAYAAAALAAAA/////ysABAAHAAAADAAAAAAAAIArAAQABwAAAA0AAAD5////KwAEAAcAAAAOAAAABwAAACsABAAHAAAADwAAAAMAAAArAAQABwAAABAAAAD9////KwAEAAcAAAARAAAA/////ysABAAGAAAAEgAAAB8AAAArAAQABgAAABMAAAAgAAAAKgADAAgAAAAUAAAANAAGAAYAAAACAAAAxAAAAAMAAAATAAAANgAFAAQAAAABAAAAAAAAAAUAAAD4AAIAFQAAAP0AAQA4AAEA",
        "signedOverflow": "AwIjBwAGAQAAAAcAFgAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABQAFAAAAAQAAAG1haW4AAAAASwEGAAEAAAAmAAAAAgAAAAMAAAADAAAAEwACAAQAAAAhAAMABQAAAAQAAAAVAAQABgAAACAAAAAAAAAAFQAEAAcAAAAgAAAAAQAAABQAAgAIAAAAKwAEAAYAAAAJAAAAAAAAACsABAAGAAAAAwAAAAEAAAArAAQABgAAAAoAAAACAAAAKwAEAAYAAAALAAAA/////ysABAAHAAAADAAAAAAAAIArAAQABwAAAA0AAAD5////KwAEAAcAAAAOAAAABwAAACsABAAHAAAADwAAAAMAAAArAAQABwAAABAAAAD9////KwAEAAcAAAARAAAA/////ysABAAGAAAAEgAAAB8AAAArAAQABgAAABMAAAAgAAAAKgADAAgAAAAUAAAANAAGAAcAAAACAAAAhwAAAAwAAAARAAAANgAFAAQAAAABAAAAAAAAAAUAAAD4AAIAFQAAAP0AAQA4AAEA",
        "remainderOverflow": "AwIjBwAGAQAAAAcAFgAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABQAFAAAAAQAAAG1haW4AAAAASwEGAAEAAAAmAAAAAgAAAAMAAAADAAAAEwACAAQAAAAhAAMABQAAAAQAAAAVAAQABgAAACAAAAAAAAAAFQAEAAcAAAAgAAAAAQAAABQAAgAIAAAAKwAEAAYAAAAJAAAAAAAAACsABAAGAAAAAwAAAAEAAAArAAQABgAAAAoAAAACAAAAKwAEAAYAAAALAAAA/////ysABAAHAAAADAAAAAAAAIArAAQABwAAAA0AAAD5////KwAEAAcAAAAOAAAABwAAACsABAAHAAAADwAAAAMAAAArAAQABwAAABAAAAD9////KwAEAAcAAAARAAAA/////ysABAAGAAAAEgAAAB8AAAArAAQABgAAABMAAAAgAAAAKgADAAgAAAAUAAAANAAGAAcAAAACAAAAigAAAAwAAAARAAAANgAFAAQAAAABAAAAAAAAAAUAAAD4AAIAFQAAAP0AAQA4AAEA",
        "moduloOverflow": "AwIjBwAGAQAAAAcAFgAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABQAFAAAAAQAAAG1haW4AAAAASwEGAAEAAAAmAAAAAgAAAAMAAAADAAAAEwACAAQAAAAhAAMABQAAAAQAAAAVAAQABgAAACAAAAAAAAAAFQAEAAcAAAAgAAAAAQAAABQAAgAIAAAAKwAEAAYAAAAJAAAAAAAAACsABAAGAAAAAwAAAAEAAAArAAQABgAAAAoAAAACAAAAKwAEAAYAAAALAAAA/////ysABAAHAAAADAAAAAAAAIArAAQABwAAAA0AAAD5////KwAEAAcAAAAOAAAABwAAACsABAAHAAAADwAAAAMAAAArAAQABwAAABAAAAD9////KwAEAAcAAAARAAAA/////ysABAAGAAAAEgAAAB8AAAArAAQABgAAABMAAAAgAAAAKgADAAgAAAAUAAAANAAGAAcAAAACAAAAiwAAAAwAAAARAAAANgAFAAQAAAABAAAAAAAAAAUAAAD4AAIAFQAAAP0AAQA4AAEA",
    ]
}

/*
Arithmetic fixture:
OpCapability Shader
OpMemoryModel Logical GLSL450
OpEntryPoint GLCompute %f0 "wrap"
OpEntryPoint GLCompute %f1 "negate"
OpEntryPoint GLCompute %f2 "arithmeticShift"
OpEntryPoint GLCompute %f3 "logicalShift"
OpEntryPoint GLCompute %f4 "leftShift"
OpEntryPoint GLCompute %f5 "signedDivide"
OpEntryPoint GLCompute %f6 "signedRemainder"
OpEntryPoint GLCompute %f7 "signedModulo"
OpEntryPoint GLCompute %f8 "negativeModulo"
OpEntryPoint GLCompute %f9 "comparison"
OpEntryPoint GLCompute %f10 "unselectedUndefined"
OpExecutionModeId %f0 LocalSizeId %r0 %one %one
OpExecutionModeId %f1 LocalSizeId %r1 %one %one
OpExecutionModeId %f2 LocalSizeId %r2 %one %one
OpExecutionModeId %f3 LocalSizeId %r3 %one %one
OpExecutionModeId %f4 LocalSizeId %r4 %one %one
OpExecutionModeId %f5 LocalSizeId %r5 %one %one
OpExecutionModeId %f6 LocalSizeId %r6 %one %one
OpExecutionModeId %f7 LocalSizeId %r7 %one %one
OpExecutionModeId %f8 LocalSizeId %r8 %one %one
OpExecutionModeId %f9 LocalSizeId %r9 %one %one
OpExecutionModeId %f10 LocalSizeId %r10 %one %one
%void = OpTypeVoid
%fn = OpTypeFunction %void
%uint = OpTypeInt 32 0
%int = OpTypeInt 32 1
%bool = OpTypeBool
%zero = OpConstant %uint 0
%one = OpConstant %uint 1
%two = OpConstant %uint 2
%max = OpConstant %uint 4294967295
%min = OpConstant %int -2147483648
%negative = OpConstant %int -7
%positive = OpConstant %int 7
%divisor = OpConstant %int 3
%negativeDivisor = OpConstant %int -3
%minusOne = OpConstant %int -1
%shift = OpConstant %uint 31
%badShift = OpConstant %uint 32
%false = OpConstantFalse %bool
%less = OpSpecConstantOp %bool SLessThan %negative %divisor
%undefined = OpSpecConstantOp %uint UDiv %one %zero
%r0 = OpSpecConstantOp %uint IAdd %max %two
%r1 = OpSpecConstantOp %int SNegate %min
%r2 = OpSpecConstantOp %int ShiftRightArithmetic %min %shift
%r3 = OpSpecConstantOp %uint ShiftRightLogical %max %shift
%r4 = OpSpecConstantOp %uint ShiftLeftLogical %one %shift
%r5 = OpSpecConstantOp %int SDiv %negative %divisor
%r6 = OpSpecConstantOp %int SRem %negative %divisor
%r7 = OpSpecConstantOp %int SMod %negative %divisor
%r8 = OpSpecConstantOp %int SMod %positive %negativeDivisor
%r9 = OpSpecConstantOp %uint Select %less %two %one
%r10 = OpSpecConstantOp %uint Select %false %undefined %two
%f0 = OpFunction %void None %fn
%l0 = OpLabel
OpReturn
OpFunctionEnd
%f1 = OpFunction %void None %fn
%l1 = OpLabel
OpReturn
OpFunctionEnd
%f2 = OpFunction %void None %fn
%l2 = OpLabel
OpReturn
OpFunctionEnd
%f3 = OpFunction %void None %fn
%l3 = OpLabel
OpReturn
OpFunctionEnd
%f4 = OpFunction %void None %fn
%l4 = OpLabel
OpReturn
OpFunctionEnd
%f5 = OpFunction %void None %fn
%l5 = OpLabel
OpReturn
OpFunctionEnd
%f6 = OpFunction %void None %fn
%l6 = OpLabel
OpReturn
OpFunctionEnd
%f7 = OpFunction %void None %fn
%l7 = OpLabel
OpReturn
OpFunctionEnd
%f8 = OpFunction %void None %fn
%l8 = OpLabel
OpReturn
OpFunctionEnd
%f9 = OpFunction %void None %fn
%l9 = OpLabel
OpReturn
OpFunctionEnd
%f10 = OpFunction %void None %fn
%l10 = OpLabel
OpReturn
OpFunctionEnd

Invalid fixtures: one main entry with LocalSizeId %size %one %one, the same
constant/type declarations, and one of these expressions:
zeroDivision: %size = OpSpecConstantOp %uint UDiv %one %zero
shiftWidth: %size = OpSpecConstantOp %uint ShiftLeftLogical %one %badShift
signedOverflow: %size = OpSpecConstantOp %int SDiv %min %minusOne
remainderOverflow: %size = OpSpecConstantOp %int SRem %min %minusOne
moduloOverflow: %size = OpSpecConstantOp %int SMod %min %minusOne
Unsupported replicated-composite fixture (must fail rather than use LocalSize):
OpCapability Shader
OpCapability ReplicatedCompositesEXT
OpExtension "SPV_EXT_replicated_composites"
OpMemoryModel Logical GLSL450
OpEntryPoint GLCompute %main "main"
OpExecutionMode %main LocalSize 1 1 1
OpDecorate %wg BuiltIn WorkgroupSize
%void = OpTypeVoid
%fn = OpTypeFunction %void
%uint = OpTypeInt 32 0
%v3 = OpTypeVector %uint 3
%two = OpSpecConstant %uint 2
%wg = OpSpecConstantCompositeReplicateEXT %v3 %two
%main = OpFunction %void None %fn
%label = OpLabel
OpReturn
OpFunctionEnd
*/
