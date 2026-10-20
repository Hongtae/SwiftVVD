// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "SPIRV-Cross",
    products: [
        // Products define the executables and libraries a package produces, and make them visible to other packages.
        .library(
            name: "SPIRV-Cross",
            type: .static,
            targets: [
                "SPIRV-Cross", 
            ]
        ),
    ],
    targets: [
        .target(
            name: "SPIRV-Cross",
            path: ".",
            sources: [
                "Sources/spirv_cfg.cpp",
                "Sources/spirv_cpp.cpp",
                "Sources/spirv_cross.cpp",
                "Sources/spirv_cross_parsed_ir.cpp",
                "Sources/spirv_cross_util.cpp",
                "Sources/spirv_glsl.cpp",
                "Sources/spirv_hlsl.cpp",
                "Sources/spirv_msl.cpp",
                "Sources/spirv_parser.cpp",
                "Sources/spirv_reflect.cpp",
                "Supports/spirv_cross_support.cpp"],
            publicHeadersPath: "Supports",
            cxxSettings: [
                .define("SPIRV_CROSS_C_API_CPP", to: "1"),
                .define("SPIRV_CROSS_C_API_GLSL", to: "1"),
                .define("SPIRV_CROSS_C_API_HLSL", to: "1"),
                .define("SPIRV_CROSS_C_API_MSL", to: "1"),
                .define("SPIRV_CROSS_C_API_REFLECT", to: "1"),
                .define("_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH", .when(platforms:[.windows])),
            ]),
    ],
    cLanguageStandard: .c17,
    cxxLanguageStandard: .cxx17
)
