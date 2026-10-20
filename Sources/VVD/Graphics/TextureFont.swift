//
//  File: TextureFont.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

public class TextureFont: Font, @unchecked Sendable {

    public struct GlyphData: @unchecked Sendable {
        public let texture: Texture?
        public let offset: CGPoint      // glyph offset from baseline
        public let advance: CGSize      // distance to next glyph
        public let frame: CGRect        // texture uv frame
        public let ascender: CGFloat    // upper distance from baseline
        public let descender: CGFloat   // lower distance from baseline (negative direction)
    }

    private let atlas: TextureFontAtlas
    private var _boldStrength: CGFloat = .zero
    private var _outlineThickness: CGFloat = .zero

    public let deviceContext: GraphicsDeviceContext

    public var boldStrength: CGFloat {
        get { self.withLockedFace { _ in self._boldStrength } }
        set {
            self.withLockedFace { _ in
                if self._boldStrength != newValue {
                    self._boldStrength = newValue
                    self.clearCacheLocked()
                }
            }
        }
    }

    public var outlineThickness: CGFloat {
        get { self.withLockedFace { _ in self._outlineThickness } }
        set {
            self.withLockedFace { _ in
                if self._outlineThickness != newValue {
                    self._outlineThickness = newValue
                    self.clearCacheLocked()
                }
            }
        }
    }

    public init?(
        deviceContext: GraphicsDeviceContext,
        data: any DataProtocol,
        faceIndex: Int = 0
    ) {
        self.deviceContext = deviceContext
        self.atlas = TextureFontAtlas(deviceContext: deviceContext)
        super.init(data: data, faceIndex: faceIndex, source: nil, filePath: "")
    }

    public init?(
        deviceContext: GraphicsDeviceContext,
        path: String,
        faceIndex: Int = 0
    ) {
        self.deviceContext = deviceContext
        self.atlas = TextureFontAtlas(deviceContext: deviceContext)
        super.init(path: path, faceIndex: faceIndex)
    }

    private init?(deviceContext: GraphicsDeviceContext, data: any FixedAddressStorageData,
                  faceIndex: Int, source: Font.Source, filePath: String) {
        self.deviceContext = deviceContext
        self.atlas = TextureFontAtlas(deviceContext: deviceContext)
        super.init(data: data, faceIndex: faceIndex, source: source, filePath: filePath)
    }

    override func makeCopy(data: any FixedAddressStorageData) -> Font? {
        guard let copy = TextureFont(deviceContext: deviceContext, data: data,
                                    faceIndex: faceIndex, source: source, filePath: filePath) else { return nil }
        copy._boldStrength = _boldStrength
        copy._outlineThickness = _outlineThickness
        return copy
    }

    override func clearCacheLocked() {
        super.clearCacheLocked()
        atlas.clear()
    }

    /// text bounding box.
    public override func bounds(of text: String) -> CGRect {
        TextureFontDrawing.bounds(of: text, font: self)
    }

    public func glyphData(for c: UnicodeScalar) -> GlyphData? {
        return self.withLockedFace { lockedFace in
            guard let index = self.glyphIndex(for: c, using: lockedFace) else {
                return nil
            }
            return atlas.glyphData(at: index, font: self, using: lockedFace,
                                   boldStrength: _boldStrength, outlineThickness: _outlineThickness)
        }
    }

    public func glyphData(at index: UInt32) -> GlyphData? {
        self.withLockedFace { lockedFace in
            atlas.glyphData(at: index, font: self, using: lockedFace,
                            boldStrength: _boldStrength, outlineThickness: _outlineThickness)
        }
    }
}

public extension TextureFont {
    // screen space vertex (2d)
    struct Vertex {
        public var position: Vector2
        public var texcoord: Vector2
    }
    struct Quad {
        public var lt: Vertex
        public var rt: Vertex
        public var lb: Vertex
        public var rb: Vertex
    }
    struct GlyphQuad {
        public let char: UnicodeScalar
        public let quad: Quad
        public let texture: Texture
    }

    func drawableQuads(for text: String, boundingBox: UnsafeMutablePointer<CGRect>? = nil) -> [GlyphQuad] {
        TextureFontDrawing.drawableQuads(for: text, font: self, boundingBox: boundingBox)
    }

    typealias DrawQuds = (_ quads: [Quad], _ texture: Texture) -> Void

    func drawText(_ text: String, bounds: CGRect, transform: Matrix3 = .identity, _ draw: DrawQuds) {
        TextureFontDrawing.drawText(text, font: self, bounds: bounds, transform: transform, draw)
    }

    func drawText(_ text: String, baselineBegin: CGPoint, baselineEnd: CGPoint, _ draw: DrawQuds) {
        TextureFontDrawing.drawText(text, font: self, baselineBegin: baselineBegin,
                                   baselineEnd: baselineEnd, draw)
    }
}
