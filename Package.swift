// swift-tools-version: 6.4
// The swift-tools-version declares the minimum version of Swift required to build this package.

import CompilerPluginSupport
import PackageDescription

let arch = {
#if arch(i386) 
    return "i386"
#elseif arch(x86_64)
    return "x86_64"
#elseif arch(arm)
    return "arm"
#elseif arch(arm64)
    return "aarch64"
#else
    return "unknown"
#endif
}()

let applePlatforms: [Platform] = [.macOS, .iOS, .macCatalyst, .tvOS, .watchOS]
let vulkanPlatforms: [Platform] = [.windows, .linux, .android]
// Testable imports must see the same Vulkan C declarations as VVD. Otherwise
// optimized tests can compute a different layout for internal backend types.
let vulkanPlatformCSettings: [CSetting] = [
    .define("VK_USE_PLATFORM_WIN32_KHR", .when(platforms: [.windows])),
    .define("VK_USE_PLATFORM_ANDROID_KHR", .when(platforms: [.android])),
    .define("VK_USE_PLATFORM_WAYLAND_KHR", .when(platforms: [.linux])),
]

let package = Package(
    name: "VVD",
    defaultLocalization: "en",
    platforms: [.macOS(.v27), .iOS(.v27), .macCatalyst(.v27)],
    products: [
        // Products define the executables and libraries a package produces, and make them visible to other packages.
        .library(name: "VVD", targets: ["VVD"]),
        .library(name: "VUI", targets: ["VUI"]),
        .library(name: "VGame", targets: ["VGame"]),
        .executable(name: "VEditor", targets: ["VEditor"]),
        .executable(name: "UIDemo", targets: ["UIDemo"])
    ],
    dependencies: [
        // Dependencies declare other packages that this package depends on.
        // .package(url: /* package url */, from: "1.0.0"),
        .package(name: "VVDSupport",
                 path: "SupportPackages/VVDSupport"),
        .package(name: "SPIRV-Cross",
                 path: "SupportPackages/SPIRV-Cross"),
        .package(name: "FreeType",
                 path: "SupportPackages/FreeType"),
        .package(name: "HarfBuzz",
                 path: "SupportPackages/HarfBuzz"),
        .package(name: "miniaudio",
                 path: "SupportPackages/miniaudio"),
        .package(name: "TinyGLTF",
                 path: "SupportPackages/TinyGLTF"),
        .package(name: "Wayland",
                 path: "SupportPackages/Wayland"),
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "603.0.2"),
    ],
    targets: [
        // Targets are the basic building blocks of a package. A target can define a module or a test suite.
        // Targets can depend on other targets in this package, and on products in packages this package depends on.
        .systemLibrary(
            name: "Vulkan",
            path: "SupportPackages/Vulkan"),
        .target(
            name: "VVD",
            dependencies: [
                .product(name: "ICUTextAnalysis",
                         package: "VVDSupport"),
                .product(name: "VVDSupport",
                         package: "VVDSupport"),
                .product(name: "SPIRV-Cross",
                         package: "SPIRV-Cross"),
                .product(name: "FreeType",
                         package: "FreeType"),
                .product(name: "HarfBuzz",
                         package: "HarfBuzz"),
                .product(name: "miniaudio",
                         package: "miniaudio"),
                .target(name: "Vulkan",
                        condition: .when(platforms: vulkanPlatforms)),
                .product(name: "Wayland",
                         package: "Wayland",
                         condition: .when(platforms: [.linux])),
                ],
            exclude: [],
            cSettings: vulkanPlatformCSettings,
            swiftSettings: [
                // App & Window
                .define("ENABLE_WIN32",     .when(platforms: [.windows])),
                .define("ENABLE_UIKIT",     .when(platforms: [.iOS, .macCatalyst, .tvOS, .watchOS])),
                .define("ENABLE_APPKIT",    .when(platforms: [.macOS])),
                .define("ENABLE_WAYLAND",   .when(platforms: [.linux])),

                // Graphics Device
                .define("ENABLE_VULKAN",    .when(platforms: vulkanPlatforms)),
                .define("ENABLE_METAL",     .when(platforms: applePlatforms)),

                // Vulkan platforms
                .define("VK_USE_PLATFORM_WIN32_KHR",   .when(platforms:[.windows])),
                .define("VK_USE_PLATFORM_ANDROID_KHR", .when(platforms:[.android])),
                .define("VK_USE_PLATFORM_WAYLAND_KHR", .when(platforms:[.linux])),

                // Enable library evolution to avoid conflicts from modules
                // imported transitively by UIKit and AppKit.
                .unsafeFlags(["-enable-library-evolution"], .when(platforms: applePlatforms)),
            ],
            linkerSettings: [
                .linkedFramework("AppKit",  .when(platforms: [.macOS])),
                .linkedFramework("UIKit",   .when(platforms: [.iOS, .macCatalyst, .tvOS, .watchOS])),
                .linkedFramework("Metal",   .when(platforms: applePlatforms)),

                .linkedLibrary("User32",    .when(platforms: [.windows])),
                .linkedLibrary("Ole32",     .when(platforms: [.windows])),
                .linkedLibrary("Imm32",     .when(platforms: [.windows])),
                .linkedLibrary("Shcore",    .when(platforms: [.windows])),

                .linkedLibrary("SupportPackages/Vulkan/lib/Win32/\(arch)/vulkan-1", .when(platforms: [.windows])),

                .unsafeFlags([
                    "-LSupportPackages/Vulkan/lib/Linux/\(arch)",
                    "-lvulkan",
                    "-lwayland-client",
                    "-lwayland-cursor",
                    "-lxkbcommon"
                ], .when(platforms: [.linux])),
            ]),
        .target(
            name: "VUI",
            dependencies: [
                .target(name: "VVD"),
                .target(name: "VUIMacros"),
            ],
            exclude: [
                "Resources/DataSource",
                "Resources/Shaders/HLSL",
                "Resources/Shaders/gen_hlsl_spv.py"
            ],
            resources: [
                .copy("Resources/Fonts"),
                .copy("Resources/Data"),
                .copy("Resources/Shaders/SPIRV"),
                .copy("Resources/Symbols"),
                .copy("Resources/Presets")
            ],
            swiftSettings: [
            ]),
        .macro(
            name: "VUIMacros",
            dependencies: [
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
            ]),
        .target(
            name: "VGame",
            dependencies: [
                .target(name: "VVD"),
            ],
            swiftSettings: [
            ]),
        .executableTarget(
            name: "VEditor",
            dependencies: [
                .target(name: "VVD"),
                .target(name: "VUI"),
                .target(name: "VGame"),
                .product(name: "TinyGLTF", package: "TinyGLTF"),
            ],
            resources: [
                .copy("Resources/Shaders"),
                .copy("Resources/MeshPreview"),
            ]),
        .testTarget(
            name: "VVDTests",
            dependencies: [
                .target(name: "VVD"),
            ],
            cSettings: vulkanPlatformCSettings,
            swiftSettings: [
                .define("ENABLE_VULKAN", .when(platforms: vulkanPlatforms)),
                .define("ENABLE_METAL", .when(platforms: applePlatforms)),
            ]),
        .testTarget(
            name: "VGameTests",
            dependencies: [
                .target(name: "VGame"),
                .target(name: "VVD"),
            ]),
        .testTarget(
            name: "VUITests",
            dependencies: [
                .target(name: "VVD"),
                .target(name: "VUI"),
            ],
            resources: [
                .process("Resources")
            ],
            cSettings: vulkanPlatformCSettings),
        .testTarget(
            name: "VEditorTests",
            dependencies: [
                .target(name: "VEditor"),
                .target(name: "VUI"),
                .target(name: "VGame"),
                .target(name: "VVD"),
            ],
            cSettings: vulkanPlatformCSettings),
        .executableTarget(
            name: "UIDemo",
            dependencies: [.target(name: "VUI")]),
        .executableTarget(
            name: "TestApp1",
            dependencies: [
                .target(name: "VVD"),
                .target(name: "VUI")
            ],
            resources: [
                .process("Resources")
            ],
            linkerSettings: []),
        .executableTarget(
            name: "RenderTest",
            dependencies: [
                .target(name: "VVD"),
                .product(name: "TinyGLTF",
                         package: "TinyGLTF"),
            ],
            resources: [
                .copy("Resources/Shaders"),
                .copy("Resources/glTF"),
            ]
        ),
    ],
    cLanguageStandard: .c11,
    cxxLanguageStandard: .cxx20
)
