import Foundation
import VVD
import XCTest
@testable import VUI

final class RBImageColorInfoTests: XCTestCase {
    private final class TestTexture: Texture {
        private let currentRevision = TestTextureRevision()
        var revision: Revision { currentRevision.value }
        func markContentChanged() { currentRevision.advance() }

        let allocatedSize = 0
        let width = 4
        let height = 4
        let depth = 1
        let mipmapCount = 1
        let arrayLength = 1
        let sampleCount = 1
        let type = TextureType.type2D
        let pixelFormat: PixelFormat
        let isTransient = false
        var device: GraphicsDevice { fatalError("Metadata checks do not create GPU commands") }
        init(_ format: PixelFormat) { pixelFormat = format }
        func makeTextureView(pixelFormat: PixelFormat) -> Texture? { nil }
    }

    private func item(_ image: GraphicsImage, alphaOnly: Bool = false) throws
        -> RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image> {
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 1, y: 2, width: 12, height: 10))))
        return .init(coverage: coverage,
            fill: .init(image: image, transform: .identity, tint: SIMD4(repeating: 1), usesImageAlpha: alphaOnly),
            transform: .identity, clip: nil)
    }

    func testReadySourceMetadataReachesIndependentLayerCopies() throws {
        let formats: [(PixelFormat, UInt8)] = [
            (.r8Unorm, 0), (.rg8Unorm, 0), (.rgba8Unorm, 0), (.rgba8Unorm_srgb, 0),
            (.bgra8Unorm, 0), (.bgra8Unorm_srgb, 0),
            (.r16Unorm, 1), (.rg16Unorm, 1), (.rgba16Unorm, 1),
            (.rgb10a2Unorm, 1), (.bgr10a2Unorm, 1),
            (.r16Float, 4), (.r32Float, 4), (.rg16Float, 4), (.rg32Float, 4),
            (.rgba16Float, 4), (.rgba32Float, 4), (.rg11b10Float, 4), (.rgb9e5Float, 4)
        ]
        for (format, flags) in formats {
            let texture = TestTexture(format)
            for space in [RBColorSpace.sRGB, .linearSRGB] {
                for alphaOnly in [false, true] {
                    let resource = ImageTexture(texture, colorSpace: space, metadataSource: .gpuTexture)
                    let image = GraphicsImage(contents: .texture(resource), scale: 1,
                                              unrotatedPixelSize: CGSize(width: 4, height: 4))
                    let source = try item(image, alphaOnly: alphaOnly)
                    let expected = RBColorInfo(headroom: 0, flags: flags)
                    XCTAssertEqual(try XCTUnwrap(source.colorInfo), expected)
                    let layer = RBDisplayList.Layer(taking: [source], flags: 0x100)
                    let receiver = RBDisplayList.Builder()
                    receiver.setProfile(.init(rawValue: 1))
                    let copied = layer.copy(using: receiver)
                    let received = try XCTUnwrap(copied.singleItem as?
                        RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>)
                    XCTAssertFalse(copied === layer)
                    XCTAssertFalse(received === source)
                    XCTAssertEqual(layer.itemColorInfo, expected)
                    XCTAssertEqual(layer.colorInfo, expected)
                    XCTAssertEqual(copied.itemColorInfo, expected)
                    XCTAssertEqual(copied.colorInfo, expected)
                    XCTAssertEqual(received.colorInfo, expected)
                    XCTAssertTrue(received.fill.image.texture === texture)
                    XCTAssertEqual(received.fill.image, source.fill.image)
                    XCTAssertEqual(received.fill.usesImageAlpha, alphaOnly)
                    XCTAssertEqual(received.fill.image.contents, .texture(resource))
                    withExtendedLifetime(receiver) {}
                }
            }
        }
    }

    func testUnknownSourceMetadataRemainsUnavailableAfterCopy() throws {
        for texture in [nil, TestTexture(.rgba8Snorm), TestTexture(.r8Uint), TestTexture(.depth32Float), TestTexture(.invalid)] {
            let resource = texture.map { ImageTexture($0, metadataSource: .gpuTexture) }
            let source = try item(GraphicsImage(contents: resource.map(GraphicsImage.Contents.texture), scale: 1,
                                                unrotatedPixelSize: CGSize(width: 4, height: 4)))
            let layer = RBDisplayList.Layer(taking: [source], flags: 0x100)
            let receiver = RBDisplayList.Builder()
            let copied = layer.copy(using: receiver)
            XCTAssertNil(source.colorInfo)
            XCTAssertNil(layer.itemColorInfo)
            XCTAssertNil(layer.colorInfo)
            XCTAssertNil(copied.itemColorInfo)
            XCTAssertNil(copied.colorInfo)
            XCTAssertNil(copied.singleItem?.colorInfo)
            withExtendedLifetime(receiver) {}
        }
    }

    func testImageColorInfoPreservesNativeInitializedValues() throws {
        let packed = try XCTUnwrap(Data(base64Encoded: Self.imageValues))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: packed), output: stream, algorithm: .zstd)
        else { return XCTFail("Invalid initialized Image metadata fixture") }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let rows = try JSONDecoder().decode([[UInt32]].self, from: data)
        XCTAssertEqual(rows.count, 320)
        for row in rows {
            var info = RBColorInfo(headroom: Float16(bitPattern: UInt16(truncatingIfNeeded: row[0])),
                                   flags: UInt8(truncatingIfNeeded: row[0] >> 16))
            info.image(component: UInt8(row[1]), headroom: SIMD2(
                Float16(bitPattern: UInt16(truncatingIfNeeded: row[2])),
                Float16(bitPattern: UInt16(truncatingIfNeeded: row[2] >> 16))))
            XCTAssertEqual(info.headroom.bitPattern, UInt16(truncatingIfNeeded: row[3]))
            XCTAssertEqual(info.flags, UInt8(truncatingIfNeeded: row[3] >> 16))
        }
    }

    func testSourceReplacementKeepsCopiedPaintMetadataIndependent() throws {
        let floating = ImageTexture(TestTexture(.rgba16Float), metadataSource: .gpuTexture)
        let source = try item(GraphicsImage(contents: .texture(floating), scale: 1,
                                           unrotatedPixelSize: CGSize(width: 4, height: 4)))
        let receiver = RBDisplayList.Builder()
        let copied = try XCTUnwrap(source.copy(using: receiver) as?
            RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>)
        source.fill.image = GraphicsImage(contents: .texture(ImageTexture(TestTexture(.rgba16Unorm),
            metadataSource: .gpuTexture)), scale: 1, unrotatedPixelSize: CGSize(width: 4, height: 4))
        XCTAssertEqual(source.colorInfo, RBColorInfo(headroom: 0, flags: 1))
        XCTAssertEqual(copied.colorInfo, RBColorInfo(headroom: 0, flags: 4))
        source.fill.image.contents = nil
        XCTAssertNil(source.colorInfo)
        XCTAssertEqual(copied.colorInfo, RBColorInfo(headroom: 0, flags: 4))
        withExtendedLifetime(receiver) {}
    }

    func testUnqualifiedProducerDoesNotBecomeKnownFromItsGPUStorage() throws {
        let texture = TestTexture(.rgba16Float)
        let unqualified = ImageTexture(texture, colorSpace: .sRGB)
        let supplied = ImageTexture(texture, colorSpace: .sRGB, metadataSource: .gpuTexture)
        XCTAssertNotEqual(unqualified, supplied)
        XCTAssertEqual(supplied, ImageTexture(texture, colorSpace: .sRGB, metadataSource: .gpuTexture))
        let source = try item(GraphicsImage(contents: .texture(unqualified), scale: 1,
                                           unrotatedPixelSize: CGSize(width: 4, height: 4)))
        let receiver = RBDisplayList.Builder()
        let copied = source.copy(using: receiver)
        XCTAssertNil(source.colorInfo)
        XCTAssertNil(copied.colorInfo)
        XCTAssertTrue(source.fill.image.texture === texture)
        withExtendedLifetime(receiver) {}
    }

    private static let imageValues = "KLUv/WDBKZUSAAbWKQ6wgRD7gZEy8ZRkmujVtioAKAAjAKrMpZPMFmKsOIZMhEcUxDHRhZhGQlOyd2TInp7MIINAIIEEYoaxiQoACDMzMzMzI6Zs6Cbivo1kyAdRmR5IqYjstwoNIQ+FF5lULJ4gQ+EG8ZAkSZIkSZIkSZIkyW3btm3btm3bthBCCJIkSZIkSZIkSZqZmYG2bdu2bdu2bdu2bdu2bdv///////////9/kiQZgfOoMWIESAQtYU8CIAEAAghQAIYhgFEEAwICswAAAbBCYAEEH3TX0595yhCHP2Qwmxni8Cc5+IIjmvGhO/TIcqslg/nMEIc+ZHCeGeLhhwzMx4bzUQYW+8jNE93d1VFHT+SQQXlmGIcfcjDfmJk9Z7bbMzXTBPNR5sRjVYDinCpom+tkbZACswXfPDXwEMgqQq+aICOJ2ZGYObXCDOLwDTl8kSO63KEfyh6z0lrW8EjDJJI1JvISgGKlGdNFJRVpjKswoSGvUE6Cz+8DlFDrT5KjPVgx+xww8lO0Cm+tkqdbv5Qf1M7fa8MtBa81ICZJE/JKaJR7+y5N72w2xRx1KhWXyXEZDpdQ7dTvc/wXSi08UoewflqGv2gl2HreWTyTiD5pCb5jo41gddWAxich/2/6BeNDf+iR5VYL4CQxOqrlpS86uLRzU4LqPNR+/I9XINKZUBzJYMkdBEuOLy6O+E+8q6+GHCuvj1B9+IFOrPuLAMjeBEbuDMBurgGQtwmErFVm+HRndakuVW+sHjEBni4wqrIArwtMEQom7BamgEJmqv/9F/K/Bw=="
}
