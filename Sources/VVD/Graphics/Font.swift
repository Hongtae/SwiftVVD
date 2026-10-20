//
//  File: Font.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

//////////////////////////////////////////////////////////////////////////////
// The coordinate system of the font has a positive Y value
// in the upward direction, based on the 'baseline'.
// This means that in a coordinate system where the top left is the origin,
// the Y value must be inverted relative to the 'baseline'.
//
//
//                                       offset +--------+
//                              (from baseline) | Glyph  |
//   +Y                                         | Bitmap |
//    |    |< advance >|                        +--------+ extent
//    |    |           |
//    |    ooooooooooooo  - - - - - - - - - - - - - - - - - - - ascender (+y)
//    |    8'   888   `8
//    |         888      oooo    ooo oo.ooooo.   .ooooo.
//    |         888       `88.  .8'   888' `88b d88' `88b
//    |         888        `88..8'    888   888 888ooo888
//    |         888         `888'     888   888 888    .o
// ___|________o888o_________.8'______888bod8P'_`Y8bod8P'______ baseline
//  origin                .o..P'      888
//    |                   `Y8P'      o888o _ _ _ _ _ _ _ _ _ _ descender (-y)
//    |
//   -Y
//                               (The ASCII font design is taken from FIGlet)

public class Font: @unchecked Sendable {
    private let face: FontFace

    public typealias DPI = (x: UInt32, y: UInt32)
    //public static let defaultDPI = DPI(x: 96, y: 96)
    public static let defaultDPI = DPI(x: 72, y: 72)

    package let source: Source

    typealias LockedFace = FontFace.LockedFace

    func withLockedFace<T>(_ body: (LockedFace) throws -> T) rethrows -> T {
        try face.withLockedFace(body)
    }

    /// The PostScript name of the currently selected face configuration.
    public var postScriptName: String? { face.postScriptName }

    package var featureCatalog: FontFeatures { face.featureCatalog }

    func tableData(for tag: UInt32) -> Data? { face.tableData(for: tag) }

    public let fontData: (any FixedAddressStorageData)?

    public let familyName: String
    public let styleName: String
    public let filePath: String
    /// The selected face within a font collection.
    public let faceIndex: Int
    /// The number of faces contained in the source font or collection.
    public let numFaces: Int
    public let numGlyphs: Int

    public let maxPointSize: CGFloat = CGFloat(1<<25) - CGFloat(1.0/64.0)

    /// Logical point size before rasterizer quantization.
    public var pointSize: CGFloat {
        get { face.pointSize }
        set { face.updateSize(pointSize: newValue, dpi: nil, invalidate: clearCacheLocked) }
    }

    public var dpi: DPI {
        get { face.dpi }
        set { face.updateSize(pointSize: nil, dpi: newValue, invalidate: clearCacheLocked) }
    }

    public var isBitmapPreferred: Bool {
        get { face.isBitmapPreferred }
        set { face.setBitmapPreferred(newValue, invalidate: clearCacheLocked) }
    }

    public var isKerningEnabled: Bool {
        get { face.isKerningEnabled }
        set { face.setKerningEnabled(newValue, invalidate: clearCacheLocked) }
    }

    public var isColorEnabled: Bool {
        get { face.isColorEnabled }
        set { face.setColorEnabled(newValue, invalidate: clearCacheLocked) }
    }

    public var hasColor: Bool { face.hasColor }

    public var isScalable: Bool { face.isScalable }

    /// Converts a selected fixed bitmap strike's pixels to the requested size.
    /// Scalable faces already render at the requested size and return one.
    public var bitmapScale: CGFloat { face.bitmapScale }

    public struct VariationAxis: Hashable, Sendable {
        public let tag: UInt32
        public let minimumValue: CGFloat
        public let defaultValue: CGFloat
        public let maximumValue: CGFloat
    }

    public struct VariationInstance: Hashable, Sendable {
        /// One-based identity within the source and collection face.
        public let index: Int
        public let styleName: String?
        public let postScriptName: String?
        /// Source name-table identifiers, distinct from the resolved names.
        public let styleNameID: UInt16?
        public let postScriptNameID: UInt16?
        /// Coordinates in the parent FaceMetadata.variationAxes order.
        public let coordinates: [CGFloat]
    }

    public struct SFNTStyleMetadata: Hashable, Sendable {
        public let weightClass: UInt16?
        public let widthClass: UInt16?
        public let familyClass: Int16?
        public let selection: UInt16?
        public let macStyle: UInt16?
        /// The raw post table angle in degrees.
        public let italicAngle: CGFloat?
        public let fixedPitch: UInt32?
    }

    public struct SFNTNameRecord: Hashable, Sendable {
        public let platformID: UInt16
        public let encodingID: UInt16
        public let languageID: UInt16
        public let nameID: UInt16
        /// The original bytes remain available even for unsupported encodings.
        public let data: Data

        public var string: String? {
            switch (platformID, encodingID) {
            case (0, _), (3, 0), (3, 1), (3, 10):
                guard data.count.isMultiple(of: 2) else { return nil }
                return String(data: data, encoding: .utf16BigEndian)
            case (1, 0):
                return String(data: data, encoding: .macOSRoman)
            default:
                return nil
            }
        }
    }

    /// Copied resource metadata, independent of a rendering face and source buffer.
    public struct FaceMetadata: Hashable, Sendable {
        public let faceIndex: Int
        public let numFaces: Int
        /// The face either declares fixed pitch or stores one shared horizontal advance.
        public let isFixedWidth: Bool
        public let familyName: String?
        public let styleName: String?
        public let postScriptName: String?
        public let variationAxes: [VariationAxis]
        public let variationInstances: [VariationInstance]
        /// One-based instance identity; nil when the face has no default instance.
        public let defaultVariationInstanceIndex: Int?
        public let sfntStyle: SFNTStyleMetadata
        /// Unmerged source records; localized and legacy names keep their identities.
        public let sfntNames: [SFNTNameRecord]
        /// Source table tags, independent of synthesized parser metadata.
        public let sfntTableTags: Set<UInt32>
    }

    /// Inspects a collection face without creating a rendering Font.
    /// Returns nil if the source, collection index, or required variation data is invalid.
    public static func metadata(path: String, faceIndex: Int = 0) -> FaceMetadata? {
        FontFace.metadata(path: path, faceIndex: faceIndex)
    }

    /// Copies selection and feature metadata from one temporary, unsized face.
    package static func resourceMetadata(path: String, faceIndex: Int = 0)
        -> (metadata: FaceMetadata, features: FontFeatures)? {
        FontFace.resourceMetadata(path: path, faceIndex: faceIndex)
    }

    /// Inspects the loaded source without reopening its path or changing this face.
    /// The result describes the source collection face; current variation
    /// coordinates and other mutable rendering settings remain separate.
    public final func metadata() -> FaceMetadata? {
        face.metadata()
    }

    /// Borrows contiguous bytes when available and copies all returned metadata.
    public static func metadata(data: any DataProtocol, faceIndex: Int = 0) -> FaceMetadata? {
        FontFace.metadata(data: data, faceIndex: faceIndex)
    }

    public enum ShapingDirection: Hashable, Sendable {
        case leftToRight
        case rightToLeft
        case topToBottom
        case bottomToTop
    }

    public struct ShapingFeature: Hashable, Sendable {
        public let tag: UInt32
        public let value: UInt32
        /// Unicode-scalar offsets in the shaped source. `nil` applies globally.
        public let range: Range<Int>?

        public init(
            tag: UInt32,
            value: UInt32 = 1,
            range: Range<Int>? = nil
        ) {
            self.tag = tag
            self.value = value
            self.range = range
        }

        public init?(
            tag: String,
            value: UInt32 = 1,
            range: Range<Int>? = nil
        ) {
            let bytes = Array(tag.utf8)
            guard bytes.count == 4, bytes.allSatisfy({ $0 < 0x80 }) else {
                return nil
            }
            self.init(
                tag: bytes.reduce(UInt32.zero) {
                    ($0 << 8) | UInt32($1)
                },
                value: value,
                range: range
            )
        }
    }

    public struct ShapedGlyph: Hashable, Sendable {
        public let index: UInt32
        /// Unicode-scalar index associated with this individual glyph.
        public let sourceIndex: Int
        /// Unicode-scalar range represented by this glyph's source cluster.
        public let sourceRange: Range<Int>
        /// Source interval shaped as one script run.
        package let scriptRunRange: Range<Int>
        public let advance: CGSize
        public let offset: CGPoint
        /// Internal table attachment or geometric placement has resolved this mark.
        package let hasResolvedMarkPosition: Bool

        package init(
            index: UInt32,
            sourceIndex: Int,
            sourceRange: Range<Int>,
            scriptRunRange: Range<Int>,
            advance: CGSize,
            offset: CGPoint,
            hasResolvedMarkPosition: Bool = false
        ) {
            self.index = index
            self.sourceIndex = sourceIndex
            self.sourceRange = sourceRange
            self.scriptRunRange = scriptRunRange
            self.advance = advance
            self.offset = offset
            self.hasResolvedMarkPosition = hasResolvedMarkPosition
        }
    }

    public struct ShapedText: Hashable, Sendable {
        public let glyphs: [ShapedGlyph]
        public let direction: ShapingDirection
    }

    public init?(path: String, faceIndex: Int = 0) {
        guard let face = FontFace(path: path, faceIndex: faceIndex) else { return nil }
        self.face = face
        self.source = face.source
        self.fontData = face.fontData
        self.familyName = face.familyName
        self.styleName = face.styleName
        self.filePath = face.filePath
        self.faceIndex = face.faceIndex
        self.numFaces = face.numFaces
        self.numGlyphs = face.numGlyphs
    }

    public convenience init?(data: any DataProtocol, faceIndex: Int = 0) {
        self.init(data: data, faceIndex: faceIndex, source: nil, filePath: "")
    }

    init?(data: any DataProtocol, faceIndex: Int, source: Source?, filePath: String) {
        guard let face = FontFace(data: data, faceIndex: faceIndex, source: source, filePath: filePath) else { return nil }
        self.face = face
        self.source = face.source
        self.fontData = face.fontData
        self.familyName = face.familyName
        self.styleName = face.styleName
        self.filePath = face.filePath
        self.faceIndex = face.faceIndex
        self.numFaces = face.numFaces
        self.numGlyphs = face.numGlyphs
    }

    /// Creates an independently mutable face that preserves the current
    /// selection, point size, DPI, and rendering settings.
    public final func copy() -> Font? {
        face.copy(pointSizeOverride: nil, makeCopy: makeCopy)
    }

    /// Creates an independently mutable face that preserves the current
    /// selection, DPI, and rendering settings at the requested point size.
    /// Passing zero preserves the current point size. Returns nil when a nonzero
    /// point size is nonfinite or outside the supported range.
    public final func copy(pointSize requestedSize: CGFloat) -> Font? {
        face.copy(pointSizeOverride: requestedSize, makeCopy: makeCopy)
    }

    // Called with this face locked, before the new face can be observed by a caller.
    func makeCopy(data: any FixedAddressStorageData) -> Font? {
        Font(data: data, faceIndex: faceIndex, source: source, filePath: filePath)
    }

    internal func clearCacheLocked() {
    }

    public func clearCache() {
        self.withLockedFace { _ in
            self.clearCacheLocked()
        }
    }

    /// point, embolden is point-size, outline is pixel-size.
    /// 1/64 <= pointSize <= 0x7fffffff / 64
    public func setPointSize(_ pointSize: CGFloat, dpi: DPI) {
        face.updateSize(pointSize: pointSize, dpi: dpi, invalidate: clearCacheLocked)
    }

    public var variationAxes: [VariationAxis] { face.variationAxes }

    public var variationCoordinates: [UInt32: CGFloat] { face.variationCoordinates }

    /// Active style inputs copied atomically with the current size.
    public struct FaceTraits: Hashable, Sendable {
        /// Requested vertical size in pixels, independent of bitmap strike selection.
        public let pixelSize: CGFloat
        public let variationCoordinates: [UInt32: CGFloat]
        public let sfntStyle: SFNTStyleMetadata
        public let isItalic: Bool
    }

    public var faceTraits: FaceTraits { face.faceTraits }

    @discardableResult
    public func setVariationCoordinates(
        _ requested: [UInt32: CGFloat]
    ) -> Bool {
        face.setVariationCoordinates(requested, invalidate: clearCacheLocked)
    }

    /// Shapes one directional run with script-specific glyph selection and source clusters.
    /// Feature ranges and source clusters use Unicode-scalar offsets.
    public func shape(
        _ text: String,
        direction: ShapingDirection? = nil,
        language: String? = nil,
        features requestedFeatures: [ShapingFeature] = []
    ) -> ShapedText? {
        face.shape(text, direction: direction, language: language, features: requestedFeatures)
    }

    /// Source-scalar boundaries independently constrain optional substitution
    /// and positioning inputs while canonical characters and required
    /// substitutions keep context. Line owners retain deleted slots until their
    /// own public run projection.
    package func shape(
        _ text: String,
        direction: ShapingDirection? = nil,
        language: String? = nil,
        features requestedFeatures: [ShapingFeature] = [],
        optionalLigatureBoundaries: [Int],
        positioningRunBoundaries: [Int] = [],
        sourceRunBoundaries: [Int] = [],
        retainsDeletedGlyphs: Bool = false,
        allowsLeadingMarkBase: Bool = true,
        characterInput: CharacterComposer.Input? = nil
    ) -> ShapedText? {
        face.shape(
            text,
            direction: direction,
            language: language,
            features: requestedFeatures,
            optionalLigatureBoundaries: optionalLigatureBoundaries,
            positioningRunBoundaries: positioningRunBoundaries,
            sourceRunBoundaries: sourceRunBoundaries,
            retainsDeletedGlyphs: retainsDeletedGlyphs,
            allowsLeadingMarkBase: allowsLeadingMarkBase,
            characterInput: characterInput)
    }

    /// calculate kern advance between characters.
    public func kernAdvance(left: UnicodeScalar, right: UnicodeScalar) -> CGPoint {
        face.kernAdvance(left: left, right: right)
    }

    /// text pixel-width from baseline. not includes outline.
    public func lineWidth(of text: String,
                          embolden: CGFloat = 0) -> CGFloat {
        face.lineWidth(of: text, embolden: embolden)
    }

    /// pixel-height of text. not includes outline.
    public func lineHeight() -> CGFloat {
        face.lineHeight()
    }

    /// text bounding box.
    public func bounds(of text: String) -> CGRect {
        face.bounds(of: text)
    }

    /// The distance from the baseline to the highest or upper grid coordinate used to place an outline point.
    public var ascender: CGFloat { face.ascender }

    /// The distance from the baseline to the lowest grid coordinate used to place an outline point.
    public var descender: CGFloat { face.descender }

    public var maxAdvance: CGFloat { face.maxAdvance }

    public var height: CGFloat { face.height }

    /// font pixel-width (includes outline)
    public var glyphMaxWidth: CGFloat { face.glyphMaxWidth }

    /// font pixel-height (includes outline)
    public var glyphMaxHeight: CGFloat { face.glyphMaxHeight }

    public var xScale: CGFloat { face.xScale }

    public var yScale: CGFloat { face.yScale }

    public var xPixelsPerEM: Int { face.xPixelsPerEM }

    public var yPixelsPerEM: Int { face.yPixelsPerEM }

    public func hasGlyph(for c: UnicodeScalar) -> Bool {
        face.hasGlyph(for: c)
    }

    func glyphIndex(for c: UnicodeScalar, using lockedFace: LockedFace) -> UInt32? {
        face.glyphIndex(for: c, using: lockedFace)
    }

    /// Looks up the selected face's stored glyph name without consulting its
    /// character map. Returns zero when the name is absent, the face does not
    /// supply names, or the name contains an embedded null. The .notdef glyph
    /// also has index zero. This does not load a glyph or change the font size.
    public func glyphIndex(named name: String) -> UInt32 {
        face.glyphIndex(named: name)
    }

    public func glyphMetrics(for c: UnicodeScalar,
                             embolden: CGFloat = 0) -> GlyphMetrics? {
        face.glyphMetrics(for: c, embolden: embolden)
    }

    public func glyphMetrics(
        at index: UInt32,
        embolden: CGFloat = 0
    ) -> GlyphMetrics? {
        face.glyphMetrics(at: index, embolden: embolden)
    }

    public enum BitmapPixelMode: Sendable {
        case gray
        case bgra
    }

    public struct BitmapInfo: Sendable {
        public var left: Int
        public var top: Int         // distance from baseline
        public var width: UInt32    // bitmap width
        public var rows: UInt32     // bitmap height
        public var pixelMode: BitmapPixelMode
    }

    typealias GlyphBitmap = FontFace.GlyphBitmap

    func loadGlyphBitmap(
        for c: UnicodeScalar,
        embolden: CGFloat,
        outline: CGFloat,
        using lockedFace: LockedFace
    ) -> GlyphBitmap? {
        face.loadGlyphBitmap(for: c, embolden: embolden, outline: outline, using: lockedFace)
    }

    func loadGlyphBitmap(
        at index: UInt32,
        description: String? = nil,
        embolden: CGFloat,
        outline: CGFloat,
        using lockedFace: LockedFace
    ) -> GlyphBitmap? {
        face.loadGlyphBitmap(
            at: index,
            description: description,
            embolden: embolden,
            outline: outline,
            using: lockedFace)
    }

    public func withGlyphBitmap(
        for c: UnicodeScalar,
        embolden: CGFloat,
        outline: CGFloat,
        _ body: ([UInt8], GlyphMetrics, BitmapInfo, SizeMetrics)->Void) -> Bool {
        face.withGlyphBitmap(for: c, embolden: embolden, outline: outline, body)
    }

    public func withGlyphBitmap(
        at index: UInt32,
        embolden: CGFloat,
        outline: CGFloat,
        _ body: ([UInt8], GlyphMetrics, BitmapInfo, SizeMetrics) -> Void
    ) -> Bool {
        face.withGlyphBitmap(at: index, embolden: embolden, outline: outline, body)
    }

    /// Rasterizes a scalable monochrome glyph after applying a pixel-space
    /// affine transform. Coordinates use the font's baseline and positive Y up.
    /// Emboldening and outlining precede the transform. BitmapInfo describes
    /// the transformed image; GlyphMetrics and SizeMetrics retain their layout
    /// meaning at the font's current size. The transform does not change Font.
    /// Matrix coefficients round to 16.16 and translation rounds to 26.6 units.
    /// Returns false without calling body for unsupported fonts, out-of-range
    /// transforms, or rasterization failure. Color and fixed bitmap fonts are
    /// not supported by this overload.
    @discardableResult
    public func withGlyphBitmap(
        at index: UInt32,
        embolden: CGFloat,
        outline: CGFloat,
        transform: AffineTransform2,
        _ body: ([UInt8], GlyphMetrics, BitmapInfo, SizeMetrics) -> Void
    ) -> Bool {
        face.withGlyphBitmap(
            at: index,
            embolden: embolden,
            outline: outline,
            transform: transform,
            body)
    }

    /// Reads the selected face's font-wide CFF1 matrix and standard stem operands.
    /// This uses the loaded source and does not change size or variation state.
    /// Unsupported formats, CID or multiple-master programs, and invalid data
    /// return nil. CFF2 programs do not provide this CFF1 snapshot.
    public var cffMetrics: CFFMetrics? { face.cffMetrics }

    /// Snapshots precise variable outline programs without changing the face.
    /// Nil denotes an unsupported source configuration. Malformed data in a
    /// supported configuration throws instead of silently changing precision.
    package func glyphOutlineSource() throws -> GlyphOutlineSource? {
        try face.glyphOutlineSource()
    }

    /// Returns a value snapshot before size scaling and pixel rounding.
    /// Bitmap-only faces have no scalable design metrics and return nil.
    /// Divide by unitsPerEM and multiply by the desired em size to scale a value.
    public var designMetrics: DesignMetrics? { face.designMetrics }

    public var baseMetrics: SizeMetrics { face.baseMetrics }

    public enum OutlineCommand: Sendable {
        case move(to: CGPoint)
        case line(to: CGPoint)
        case quadCurve(to: CGPoint, control: CGPoint)
        case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
    }

    /// The face-wide bounding box in design units, independently of size and DPI.
    /// Coordinates are baseline-relative with +Y up. A face without a design
    /// units-per-em scale returns nil.
    public var designBoundingBox: CGRect? { face.designBoundingBox }

    /// Returns selected-font bounds in design units, independently of size and DPI.
    /// Coordinates are baseline-relative with +Y up. Unsupported faces return nil.
    public func designGlyphBounds(at glyphIndex: UInt32) -> CGRect? {
        face.designGlyphBounds(at: glyphIndex)
    }

    package var glyphCompositionMetrics: GlyphComposer.Metrics? { face.glyphCompositionMetrics }

    package func allowsMarkComposition(at glyphIndex: UInt32) -> Bool {
        face.allowsMarkComposition(at: glyphIndex)
    }

    /// Decomposes the selected outline in design units without raster hinting.
    /// Contours are implicitly closed. Empty supported glyphs succeed without commands.
    /// The callback runs after releasing the font-state lock.
    public func decomposeDesignGlyphOutline(
        at glyphIndex: UInt32,
        _ body: (OutlineCommand) -> Void
    ) -> Bool {
        face.decomposeDesignGlyphOutline(at: glyphIndex, body)
    }

    /// Decomposes an optionally emboldened or stroked glyph outline into path
    /// commands and returns its metrics.
    /// Contours are implicitly closed. Coordinates are baseline-relative with +Y up.
    public func decomposeGlyphOutline(
        for c: UnicodeScalar,
        embolden: CGFloat = 0,
        outline: CGFloat = 0,
        _ body: (OutlineCommand) -> Void) -> GlyphMetrics? {
        face.decomposeGlyphOutline(for: c, embolden: embolden, outline: outline, body)
    }

    public func decomposeGlyphOutline(
        at index: UInt32,
        embolden: CGFloat = 0,
        outline: CGFloat = 0,
        _ body: (OutlineCommand) -> Void
    ) -> GlyphMetrics? {
        face.decomposeGlyphOutline(at: index, embolden: embolden, outline: outline, body)
    }

}

extension Font {
    /// Primary metrics stored in one font-wide CFF1 outline program.
    /// The operands retain their source precision, before fixed-point conversion,
    /// matrix application, or pixel rounding. An omitted standard stem is zero.
    public struct CFFMetrics: Hashable, Sendable {
        public let fontMatrix: AffineTransform2
        public let standardHorizontalStem: Double
        public let standardVerticalStem: Double
    }

    public struct GlyphMetrics: Sendable {
        public let index: UInt32        // glyph index (FT_UInt)
        public let advance: CGSize      // distance to next glyph
        public let bearing: CGPoint     // offset from baseline (left, top)
        public let size: CGSize         // glyph size (width, height)
        public let ascender: CGFloat    // upper distance from baseline
        public let descender: CGFloat   // lower distance from baseline (negative direction)
    }

    /// The outline representation reported by the selected font driver.
    public enum OutlineFormat: Hashable, Sendable {
        case trueType
        case compactFontFormat
        case other
    }

    /// Distances above and below the baseline in font design units.
    /// Fractional and signed variation adjustments are preserved.
    public struct ClippingMetrics: Hashable, Sendable {
        public let ascent: Double
        public let descent: Double
    }

    /// Unscaled horizontal metrics selected by the font backend.
    /// Values use font design units and include the active variation's adjustments.
    public struct DesignMetrics: Hashable, Sendable {
        public let outlineFormat: OutlineFormat
        public let unitsPerEM: Int
        public let ascender: Int
        public let descender: Int
        public let height: Int

        /// Independent capital-letter height in design units, when available.
        /// This includes selected variation and missing-table metric resolution.
        public let capHeight: Int?

        /// Independent clipping distances, when the selected face provides them.
        /// These use unitsPerEM and retain fractional variation adjustments.
        public let clipping: ClippingMetrics?

        /// The signed gap between the descent and the next line's ascent.
        public var lineGap: Int { height - (ascender - descender) }
    }

    public struct SizeMetrics: Sendable {
        public let xPixelsPerEM: Int
        public let yPixelsPerEM: Int
        public let xScale: CGFloat
        public let yScale: CGFloat
        public let ascender: CGFloat
        public let descender: CGFloat
        public let height: CGFloat
        public let maxAdvance: CGFloat
    }
}


extension Font {
    /// Rasterizes an already processed glyph outline in baseline-relative
    /// pixel coordinates, with positive Y up. Contours close at each move and
    /// at the end. This does not apply a font size, hinting, or emboldening.
    /// Subpixel sampling preserves fractional geometry before the final R8
    /// coverage conversion. The bitmap may retain blank control-hull padding
    /// around curves. The callback owns its bytes and runs after all
    /// rasterizer resources have retired. An empty outline succeeds with an
    /// empty bitmap. Invalid geometry or an allocation/rendering failure returns
    /// false without invoking the callback.
    @discardableResult
    public static func withGlyphOutlineBitmap(
        _ outline: [OutlineCommand],
        _ body: ([UInt8], BitmapInfo) -> Void
    ) -> Bool {
        guard let bitmap = GlyphOutlineBitmap.rasterize(outline) else { return false }
        body(bitmap.bytes, bitmap.info)
        return true
    }
}
