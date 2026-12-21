# Third-party notices

SwiftVVD includes or depends on the components and assets below. This file is
an index to the license and provenance material distributed with the source;
it does not replace those terms. Binary redistributors must preserve the
notices and license texts required by each component.

## Bundled dependencies

| Component | Repository location | License evidence |
| --- | --- | --- |
| FreeType | `SupportPackages/FreeType` | `SupportPackages/FreeType/LICENSE.TXT` |
| HarfBuzz | `SupportPackages/HarfBuzz` | `SupportPackages/HarfBuzz/COPYING` |
| Independent JPEG Group library | `SupportPackages/VVDSupport/Sources/jpeg` | `SupportPackages/VVDSupport/Sources/jpeg/README` and `libjpeg.txt` |
| libFLAC | `SupportPackages/VVDSupport/Sources/libFLAC` | `SupportPackages/VVDSupport/Sources/libFLAC/COPYING.Xiph` |
| libogg | `SupportPackages/VVDSupport/Sources/libogg` | `SupportPackages/VVDSupport/Sources/libogg/COPYING` |
| libpng | `SupportPackages/VVDSupport/Sources/libpng` | `SupportPackages/VVDSupport/Sources/libpng/LICENSE` |
| libvorbis | `SupportPackages/VVDSupport/Sources/libvorbis` | `SupportPackages/VVDSupport/Sources/libvorbis/COPYING` |
| LZ4 | `SupportPackages/VVDSupport/Sources/lz4` | `SupportPackages/VVDSupport/Sources/lz4/lib/LICENSE` |
| LZMA SDK | `SupportPackages/VVDSupport/Sources/lzma` | `SupportPackages/VVDSupport/Sources/lzma/DOC/lzma-sdk.txt` |
| miniaudio | `SupportPackages/miniaudio/miniaudio` | `SupportPackages/miniaudio/miniaudio/LICENSE` |
| minimp3 | `SupportPackages/VVDSupport/Sources/minimp3` | `SupportPackages/VVDSupport/Sources/minimp3/LICENSE` |
| SPIRV-Cross | `SupportPackages/SPIRV-Cross/Sources` | `SupportPackages/SPIRV-Cross/Sources/LICENSE` and `LICENSES/` |
| TinyGLTF | `SupportPackages/TinyGLTF/tinygltf` | `SupportPackages/TinyGLTF/tinygltf/LICENSE` |
| Vulkan headers, Linux loaders and Windows import library | `SupportPackages/Vulkan` | [Vulkan SDK and component notices](SupportPackages/Vulkan/NOTICE.md) including cJSON |
| Wayland protocol bindings | `SupportPackages/Wayland/Sources/protocols` | Copyright and MIT-style permission notices embedded in each generated protocol file |
| zlib | `SupportPackages/VVDSupport/Sources/zlib` | `SupportPackages/VVDSupport/Sources/zlib/LICENSE` |
| Zstandard | `SupportPackages/VVDSupport/Sources/zstd` | `SupportPackages/VVDSupport/Sources/zstd/LICENSE` and `COPYING` |

## Package and system dependencies

- SwiftSyntax is resolved by Swift Package Manager from
  `https://github.com/swiftlang/swift-syntax` and carries its own Apache-2.0
  license in the fetched package.
- Linux text analysis links to the system ICU installation. Linux windowing
  links to the system Wayland and xkbcommon installations. These system
  libraries are not copied into this repository.
- Platform graphics and window backends link to the platform SDKs selected by
  the package manifest, including Metal on Apple platforms and Vulkan on
  Windows and Linux.

## Bundled VUI resources

- The [font data sources](Sources/VUI/Resources/DataSource/README.md)
  include standard exemplar sets from ICU and Unicode character block data.
  See the [Unicode License V3](Sources/VUI/Resources/DataSource/UNICODE-LICENSE.txt).
- Every font family under `Sources/VUI/Resources/Fonts` includes its applicable
  `OFL.txt` or `LICENSE.txt` beside the font files.
- VUI's SVG symbols are derived from Google Material Design Icons. See the
  [Apache 2.0 license](Sources/VUI/Resources/Symbols/LICENSE-APACHE-2.0.txt),
  [notice](Sources/VUI/Resources/Symbols/NOTICE), and
  [symbol sources and modifications](Sources/VUI/Resources/Symbols/SOURCES.md).

## Sample assets

- RenderTest and VEditor each bundle the glTF Duck model under the SCEA
  Shared Source License, Version 1.0.
  - RenderTest includes the [Duck notice](Sources/RenderTest/Resources/glTF/Duck/README.md)
    and [license](Sources/RenderTest/Resources/glTF/Duck/SCEA.txt).
  - VEditor includes the [Duck notice](Sources/VEditor/Resources/MeshPreview/NOTICE.md)
    and [license](Sources/VEditor/Resources/MeshPreview/SCEA.txt).
- The [TestApp1 resource notices](Sources/TestApp1/Resources/NOTICE.md)
  cover the painting and the Vulkan logos.
