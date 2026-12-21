# VUI data sources

VUI bundles the prebuilt files in [Data](../Data). The editable inputs and
generator stay out of the application bundle. To rebuild or compare the
files, run from the repository root after `git lfs pull`.

```sh
python3 Sources/VUI/Resources/DataSource/generate.py
python3 Sources/VUI/Resources/DataSource/generate.py --check
```

Use Python 3.9 or later. Supply file names to select individual resources.
The three masks also need Clang (or a compatible `CC`) to build the temporary
[compressor](compress_mask.c) with the bundled [Zstandard](../../../../SupportPackages/VVDSupport/Sources/zstd/lib).
`--check` compares the current inputs with the current binaries without writing.

| Source | Contents | Reader |
| --- | --- | --- |
| [color_transfer_half.csv](color_transfer_half.csv) | Two 4,096-entry binary16 transfer curves | [RBColorTransferTables](../../Graphics/RenderBox/RBColorTransferTables.swift) |
| [srgb8_transport.csv](srgb8_transport.csv) | 8-bit sRGB to 12-bit linear codes and the reverse mapping | [sRGB transport](../Shaders/HLSL/srgb8_transport.hlsli) |
| [font_unicode_ranges.csv](font_unicode_ranges.csv) | Unicode blocks and OpenType OS/2 range bits | [FontUnicodeRanges](../../Graphics/Font/FontUnicodeRanges.swift) |
| [font_language_exemplars.ini](font_language_exemplars.ini) | Character ranges and connected-script flags by language | [FontDesignLanguages](../../Graphics/Font/FontDesignLanguages.swift) |
| [gradient_noise.bmp](gradient_noise.bmp) | 32 × 32 dithering tile packed as B, G, R, zero | [RenderDeviceResources](../../Graphics/RenderBox/RenderDeviceResources.swift) |
| [clip_reciprocal.bmp](clip_reciprocal.bmp) | Clipping span reciprocal corrections | [RBRasterAxis](../../Graphics/RenderBox/RBRasterAxis.swift) |
| [stroke_axis_reciprocal.bmp](stroke_axis_reciprocal.bmp) | Stroke axis inverse length corrections | [RBRasterAxis](../../Graphics/RenderBox/RBRasterAxis.swift) |
| [raster_reciprocal.bmp](raster_reciprocal.bmp) | Normalized triangle area reciprocal corrections | [RBRasterAxis](../../Graphics/RenderBox/RBRasterAxis.swift) |

The optional [tile generator](generate_noise.py) recreates the default
bitmap from a fixed seed. Running it replaces `gradient_noise.bmp` by default.
`generate.py` always reads the current bitmap, including local edits.

The monochrome masks store one rounding decision per input at index
`y * 4096 + x` from the top left. White selects the adjacent result and
black keeps the nearest result. Each byte starts with the low bit.

Font data uses [Unicode blocks](https://www.unicode.org/Public/17.0.0/ucd/Blocks.txt),
[OpenType range bits](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#ulunicoderange)
and ICU standard exemplar sets. See the [Unicode license](UNICODE-LICENSE.txt).
