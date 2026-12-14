import Foundation
import Dispatch
import XCTest
import VVD
@testable import VUI


private final class BitmapBufferFaultDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
    enum FailureMode: Equatable { case buffer, view, bufferAndTexture }
    var failureMode: FailureMode = .buffer
    var armed = false
    private(set) var rejectedBuffers = 0
    private(set) var rejectedViews = 0
    private(set) var rejectedTextures = 0
    private(set) var defaultTextureAllocations = 0
    var rejectsDefaultTexture = false
    private(set) var nilTextureBindings = 0
    private var rejectsParentlessTexture = false
    private(set) var textureBufferRequests = 0
    var recordsUploadStorage = false
    private(set) var uploadBase: Texture?
    private(set) var uploadStaging: GPUBuffer?

    override func didSetTextures(_ textures: [Texture?], binding: Int) {
        nilTextureBindings += textures.filter { $0 == nil }.count
    }

    func clearCapturedUpload() {
        uploadBase = nil
        uploadStaging = nil
    }

    override func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
        let buffer = super.makeBuffer(length: length, storageMode: storageMode, cpuCacheMode: cpuCacheMode)
        if recordsUploadStorage { uploadStaging = buffer }
        return buffer
    }

    override func makeTextureBuffer(pixelFormat: PixelFormat, width: Int, height: Int) -> TextureBuffer? {
        textureBufferRequests += 1
        if armed && failureMode != .view && width == 128 && height == 128 {
            armed = false
            rejectedBuffers += 1
            rejectsParentlessTexture = failureMode == .bufferAndTexture
            return nil
        }
        let buffer = super.makeTextureBuffer(pixelFormat: pixelFormat, width: width, height: height)
        if armed && failureMode == .view && width == 128 && height == 128,
           let buffer {
            return ViewFaultBuffer(base: buffer, owner: self)
        }
        return buffer
    }
    override func makeTexture(descriptor: TextureDescriptor) -> Texture? {
        if descriptor.width == 1 && descriptor.height == 1 && descriptor.pixelFormat == .bgra8Unorm &&
           descriptor.usage.contains(.copyDestination) {
            defaultTextureAllocations += 1
            if rejectsDefaultTexture { return nil }
        }
        if rejectsParentlessTexture && descriptor.width == 128 && descriptor.height == 128 &&
           descriptor.usage.contains(.copyDestination) {
            rejectsParentlessTexture = false
            rejectedTextures += 1
            return nil
        }
        let texture = super.makeTexture(descriptor: descriptor)
        if recordsUploadStorage, descriptor.width == 128, descriptor.height == 128,
           descriptor.usage.contains(.copyDestination) { uploadBase = texture }
        return texture
    }

    private final class ViewFaultBuffer: TextureBuffer {
        let base: TextureBuffer
        let owner: BitmapBufferFaultDevice
        var device: GraphicsDevice { owner }
        var length: Int { base.length }
        var width: Int { base.width }
        var height: Int { base.height }
        var bytesPerRow: Int { base.bytesPerRow }
        var pixelFormat: PixelFormat { base.pixelFormat }

        init(base: TextureBuffer, owner: BitmapBufferFaultDevice) {
            self.base = base
            self.owner = owner
        }

        func contents() -> UnsafeMutableRawPointer? { base.contents() }
        func flush() { base.flush() }
        func setPurgeableState(_ state: BufferPurgeableState) -> BufferPurgeableState {
            base.setPurgeableState(state)
        }
        func makeTexture() -> Texture? {
            if owner.armed {
                owner.armed = false
                owner.rejectedViews += 1
                return nil
            }
            return base.makeTexture()
        }
    }
}

private final class StrokeBitmapCollectionDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
    var frame: RBRenderFrame?
    var collects = false
    private var armed = true
    private var preparedSource = false
    private(set) var observedPassOwner: Bool?
    private(set) var observedFrameOwner = false
    private(set) var observedBinding = false

    override func makeTextureBuffer(pixelFormat: PixelFormat, width: Int, height: Int) -> TextureBuffer? {
        let result = super.makeTextureBuffer(pixelFormat: pixelFormat, width: width, height: height)
        if width == 128 && height == 128 { preparedSource = result != nil }
        return result
    }

    private func observe(_ body: @escaping @Sendable (Bool) -> Void) {
        guard let frame else { return }
        let completed = DispatchSemaphore(value: 0)
        frame.device.queue.async {
            let frame = self.frame!
            let state = RBRenderQueue.EncoderState(device: frame.device, textures: frame.textureSnapshot)
            let owned = (1..<frame.textureSnapshot.count).contains { index in
                guard let texture = state.texture(at: UInt32(index)) else { return false }
                return texture.usage == 0 && texture.parent is RBBuffer &&
                    texture.frameID == frame.frameID && texture.parent?.frameID == frame.frameID
            }
            body(owned)
            completed.signal()
        }
        _ = completed.wait(timeout: .now() + .milliseconds(100))
    }

    override func willMakeRenderCommandEncoder(_ descriptor: RenderPassDescriptor) {
        guard collects && preparedSource && observedPassOwner == nil else { return }
        // The first consuming encoder is created after image preparation,
        // before Custom recording enters its own Device scope on a fallback.
        observe { self.observedPassOwner = $0 }
    }

    override func didSetTextures(_ textures: [Texture?], binding: Int) {
        guard armed, textures.contains(where: { $0?.width == 128 && $0?.height == 128 }),
              frame != nil else { return }
        armed = false
        observedBinding = true
        guard collects else { return }
        observe { self.observedFrameOwner = $0 }
    }

}

final class GraphicsContextBitmapPreparationTests: XCTestCase {
    private func word<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value) { Data($0) }
    }

    private func chunk(_ name: String, _ payload: Data) -> Data {
        let body = Data(name.utf8) + payload
        var crc: UInt32 = 0xffffffff
        for byte in body {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320) }
        }
        return word(UInt32(payload.count).bigEndian) + body + word((crc ^ 0xffffffff).bigEndian)
    }

    private func components(x: Int, y: Int) -> [Int] {
        [(13*x+7*y+11)%256, (3*x+17*y+29)%256, (19*x+5*y+47)%256,
         [0,1,2,16,64,128,192,255][(y*128+x)%8]]
    }

    private func png(bits: Int, alpha: Bool = true, sourceLinear: Bool = false,
                     independent16Bits: Bool = false, monochrome: Bool = false,
                     sourceGamma: UInt32? = nil, untagged: Bool = false) -> Data {
        var rows = Data()
        for y in 0..<128 {
            rows.append(0)
            for x in 0..<128 {
                let rgba = components(x: x, y: y)
                let values = monochrome ? (alpha ? [rgba[0],rgba[3]] : [rgba[0]])
                    : Array(rgba.prefix(alpha ? 4 : 3))
                for (channel,value) in values.enumerated() {
                    if bits == 8 { rows.append(UInt8(value)) }
                    else {
                        let value = independent16Bits && (monochrome ? channel == 0 : channel < 3)
                            ? (value*257+x*17+y*29+channel*101)%65536 : value*257
                        rows += word(UInt16(value).bigEndian)
                    }
                }
            }
        }
        var compressed = Data([0x78,0x01])
        var offset = 0
        while offset < rows.count {
            let length = min(rows.count-offset, 65535)
            compressed.append(offset+length == rows.count ? 1 : 0)
            compressed += word(UInt16(length).littleEndian) + word((~UInt16(length)).littleEndian)
            compressed += rows[offset..<(offset+length)]
            offset += length
        }
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in rows {
            a = (a+UInt32(byte))%65521
            b = (b+a)%65521
        }
        compressed += word(((b << 16) | a).bigEndian)
        let header = word(UInt32(128).bigEndian) + word(UInt32(128).bigEndian)
            + Data([UInt8(bits),monochrome ? (alpha ? 4 : 0) : (alpha ? 6 : 2),0,0,0])
        let declaration: Data
        if untagged {
            declaration = Data()
        } else if let sourceGamma {
            declaration = chunk("gAMA",word(sourceGamma.bigEndian))
        } else {
            declaration = sourceLinear ? chunk("gAMA",word(UInt32(100000).bigEndian))
                : chunk("sRGB",Data([0]))
        }
        return Data([137,80,78,71,13,10,26,10]) + chunk("IHDR",header)
            + declaration + chunk("IDAT",compressed) + chunk("IEND",Data())
    }

    private func withBundle<Result>(bits: Int, alpha: Bool = true,
                                    sourceLinear: Bool = false, independent16Bits: Bool = false,
                                    monochrome: Bool = false, sourceGamma: UInt32? = nil,
                                    untagged: Bool = false,
                                    _ body: (Bundle) throws -> Result) throws -> Result {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitmap-preparation-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try png(bits: bits,alpha: alpha,sourceLinear: sourceLinear,independent16Bits: independent16Bits,
                monochrome: monochrome,sourceGamma: sourceGamma,untagged: untagged)
            .write(to: folder.appendingPathComponent("source.png"))
        return try body(XCTUnwrap(Bundle(url: folder)))
    }

    private func replacingDeclaration(_ png: Data, gamma: UInt32?) -> Data {
        var result = Data(png.prefix(8))
        var offset = 8
        while offset + 12 <= png.count {
            let count = png.withUnsafeBytes {
                Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
            let name = String(decoding: png[(offset+4)..<(offset+8)], as: UTF8.self)
            if name == "sRGB" || name == "gAMA" {
                if let gamma { result += chunk("gAMA",word(gamma.bigEndian)) }
            } else {
                result += png[offset..<(offset+count+12)]
            }
            offset += count+12
        }
        return result
    }

    private static let grayscaleDeclarations: [(name: String, sourceLinear: Bool,
                                               gamma: UInt32?, untagged: Bool)] = [
        ("srgb",false,nil,false),
        ("linear",true,nil,false),
        ("untagged",false,nil,true),
        ("gamma45445",false,45445,false),
        ("gamma45455",false,45455,false),
        ("gamma45464",false,45464,false),
        ("gamma99951",true,99951,false),
        ("gamma100050",true,100050,false),
    ]

    private func replacingRGBDeclarations(_ png: Data, gamma: UInt32?,
                                          chromaticities: [UInt32]? = nil,
                                          sRGB: Bool = false) -> Data {
        var result = Data(png.prefix(8))
        var offset = 8
        while offset + 12 <= png.count {
            let count = png.withUnsafeBytes {
                Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
            let name = String(decoding: png[(offset+4)..<(offset+8)], as: UTF8.self)
            if !["sRGB","gAMA","cHRM"].contains(name) {
                result += png[offset..<(offset+count+12)]
            }
            if name == "IHDR" {
                if let chromaticities {
                    result += chunk("cHRM",chromaticities.reduce(into: Data()) { $0 += word($1.bigEndian) })
                }
                if let gamma { result += chunk("gAMA",word(gamma.bigEndian)) }
                if sRGB { result += chunk("sRGB",Data([0])) }
            }
            offset += count+12
        }
        return result
    }

    private static let rgbDeclarations: [(name: String, sourceLinear: Bool, gamma: UInt32?,
                                          chromaticities: Bool, sRGB: Bool)] = [
        ("srgb",false,nil,false,true),
        ("linear",true,100000,false,false),
        ("gamma45455",false,45455,false,false),
        ("gamma220000",false,220000,false,false),
        ("gamma99951",true,99951,false,false),
        ("chrmDefault",false,nil,true,false),
        ("chrm45455",false,45455,true,false),
        ("chrm100000",true,100000,true,false),
        ("chrmSRGB",false,45455,true,true),
    ]

    private func withRGBBundle<Result>(bits: Int, alpha: Bool, declaration: Int,
                                       _ body: (Bundle) throws -> Result) throws -> Result {
        let input = Self.rgbDeclarations[declaration]
        return try withBundle(bits: bits,alpha: alpha,independent16Bits: true) { bundle in
            let data = replacingRGBDeclarations(png(bits: bits,alpha: alpha,independent16Bits: true),
                gamma: input.gamma,
                chromaticities: input.chromaticities ? [31270,32900,64000,33000,30000,60000,15000,6000] : nil,
                sRGB: input.sRGB)
            try data.write(to: bundle.bundleURL.appendingPathComponent("source.png"))
            return try body(bundle)
        }
    }

    private func checkRGBDeclaration(_ data: Data, gamma: UInt32?,
                                     chromaticities: [UInt32]?, sRGB: Bool,
                                     expected: RBColorSpace?, key: String) throws {
        let bitmap = try XCTUnwrap(data.withUnsafeBytes {
            VVD.Image(data: $0,preservingSource: true)
        },key)
        let info = try XCTUnwrap(bitmap.colorInformation,key)
        XCTAssertEqual(info.model,.rgb,key)
        XCTAssertNil(info.iccProfile,key)
        XCTAssertEqual(info.sRGBRenderingIntent,sRGB ? 0 : nil,key)
        if let gamma {
            let value = try XCTUnwrap(info.gamma,key)
            XCTAssertEqual((value*100000).rounded(),Double(gamma),key)
        } else { XCTAssertNil(info.gamma,key) }
        if let chromaticities {
            let c = try XCTUnwrap(info.chromaticities,key)
            let values = [c.white.x,c.white.y,c.red.x,c.red.y,c.green.x,c.green.y,c.blue.x,c.blue.y]
            XCTAssertEqual(values.map { ($0*100000).rounded() },chromaticities.map(Double.init),key)
        } else { XCTAssertNil(info.chromaticities,key) }
        let header = ImageTexture(bitmap: bitmap,encodedData: data)
        XCTAssertEqual(header?.colorSpace,expected,key)
        if let header {
            let retained = try XCTUnwrap(header.bitmapSource,key)
            XCTAssertEqual(retained.colorInformation,bitmap.colorInformation,key)
            XCTAssertEqual(retained.pixelFormat,bitmap.pixelFormat,key)
            XCTAssertEqual(retained.withUnsafeBytes { Data($0) },bitmap.withUnsafeBytes { Data($0) },key)
            XCTAssertEqual(header.sourceKind,.bitmap,key)
            XCTAssertEqual(header.pixelSize,CGSize(width: 128,height: 128),key)
        }
    }

    func testRGBGammaDeclarationsPreserveMetadataAndSelectNamedEncodings() throws {
        let gamma = Array(45435...45475)+Array(99940...100060)+Array(219994...220006)+[50000,200000]
        var checked = 0
        for bits in [8,16] {
            for alpha in [false,true] {
                let base = png(bits: bits,alpha: alpha,independent16Bits: true)
                try checkRGBDeclaration(base,gamma: nil,chromaticities: nil,sRGB: true,
                    expected: .sRGB,key: "tagged \(bits) \(alpha)")
                checked += 1
                for value in [Int?](arrayLiteral: nil)+gamma.map(Optional.some) {
                    let expected: RBColorSpace?
                    if value == nil || value.map({ (45445...45464).contains($0) || (219998...220002).contains($0) }) == true {
                        expected = .sRGB
                    } else if value.map({ (99951...100050).contains($0) }) == true {
                        expected = .linearSRGB
                    } else { expected = nil }
                    let data = replacingRGBDeclarations(base,gamma: value.map(UInt32.init))
                    try checkRGBDeclaration(data,gamma: value.map(UInt32.init),chromaticities: nil,
                        sRGB: false,expected: expected,key: "\(bits) \(alpha) gamma=\(String(describing: value))")
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked,716)
        print("RGB_DECLARATION_CLASSIFICATION \(checked)")
    }

    func testRGBChromaticityDeclarationsPreserveOriginalOrderAndCoordinateBoundaries() throws {
        let nominal: [UInt32] = [31270,32900,64000,33000,30000,60000,15000,6000]
        var adobe = nominal
        adobe[4] = 21000
        adobe[5] = 71000
        let controls: [(String,UInt32?,[UInt32]?,Bool,RBColorSpace?)] = [
            ("untagged",nil,nil,false,.sRGB),
            ("gamma45455",45455,nil,false,.sRGB),
            ("gamma100000",100000,nil,false,.linearSRGB),
            ("gamma220000",220000,nil,false,.sRGB),
            ("chrm-default",nil,nominal,false,.sRGB),
            ("chrm45455",45455,nominal,false,.sRGB),
            ("chrm100000",100000,nominal,false,.linearSRGB),
            ("chrm220000",220000,nominal,false,nil),
            ("adobe45455",45455,adobe,false,nil),
            ("adobe100000",100000,adobe,false,nil),
            ("chrm-srgb",45455,nominal,true,.sRGB),
        ]
        let accepted = [(-50...50),(-50...50),(-50...49),(-49...49),
                        (-49...49),(-50...50),(-49...50),(-50...50)]
        let deltas = Array(-55 ... -45)+Array(45...55)
        var checked = 0
        for bits in [8,16] {
            for alpha in [false,true] {
                let base = png(bits: bits,alpha: alpha,independent16Bits: true)
                for (name,gamma,chroma,intent,expected) in controls {
                    let data = replacingRGBDeclarations(base,gamma: gamma,chromaticities: chroma,sRGB: intent)
                    try checkRGBDeclaration(data,gamma: gamma,chromaticities: chroma,sRGB: intent,
                        expected: expected,key: "\(bits) \(alpha) \(name)")
                    checked += 1
                }
                for gamma: UInt32 in [45455,100000] {
                    for coordinate in 0..<8 {
                        for delta in deltas {
                            var chroma = nominal
                            chroma[coordinate] = UInt32(Int(chroma[coordinate])+delta)
                            let data = replacingRGBDeclarations(base,gamma: gamma,chromaticities: chroma)
                            let expected: RBColorSpace? = accepted[coordinate].contains(delta)
                                ? (gamma == 100000 ? .linearSRGB : .sRGB) : nil
                            try checkRGBDeclaration(data,gamma: gamma,chromaticities: chroma,sRGB: false,
                                expected: expected,key: "\(bits) \(alpha) gamma\(gamma) coordinate\(coordinate) delta\(delta)")
                            checked += 1
                        }
                    }
                }
            }
        }
        XCTAssertEqual(checked,1452)
        print("RGB_CHROMATICITY_CLASSIFICATION \(checked)")
    }

    @MainActor
    func testOpaqueRGB8OrdinaryLinearPreservesRequestedResourceAndBufferParent() async throws {
        try await withGraphicsTestDeviceContext { device in
            try withBundle(bits: 8,alpha: false,independent16Bits: true) { bundle in
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),environment: .init(),
                    viewport: CGRect(x: 0,y: 0,width: 24,height: 24),contentOffset: .zero,
                    contentScaleFactor: 1,resolution: CGSize(width: 24,height: 24),commandBuffer: commands))
                let (owner,header) = try prepare(VUI.Image("source.png",bundle: bundle),custom: false,
                    context: context,space: .linearSRGB)
                XCTAssertEqual(header.colorSpace,.sRGB)
                XCTAssertEqual(owner.resource.colorSpace,.linearSRGB)
                XCTAssertEqual(owner.resource.texture.pixelFormat,.bgra8Unorm_srgb)
                XCTAssertEqual(owner.resource.usage,0)
                XCTAssertEqual(owner.resource.swizzle,0)
                XCTAssertFalse(owner.resource.isView)
                let parent = try XCTUnwrap(owner.resource.parent as? RBBuffer)
                let buffer = try XCTUnwrap(parent.buffer as? TextureBuffer)
                let raw = UnsafeRawBufferPointer(start: parent.contents,count: parent.length)
                var expected = Data()
                var actual = Data()
                for y in 0..<128 {
                    for x in 0..<128 {
                        let value = components(x: x,y: y)
                        expected.append(contentsOf: [UInt8(value[2]),UInt8(value[1]),UInt8(value[0]),255])
                    }
                    actual += raw[(y*buffer.bytesPerRow)..<(y*buffer.bytesPerRow+512)]
                    XCTAssertTrue(raw[(y*buffer.bytesPerRow+512)..<((y+1)*buffer.bytesPerRow)].allSatisfy { $0 == 0 })
                }
                XCTAssertTrue(raw[(128*buffer.bytesPerRow)..<raw.count].allSatisfy { $0 == 0 })
                XCTAssertEqual(actual,expected)
                let again = try prepare(VUI.Image("source.png",bundle: bundle),custom: false,
                    context: context,space: .linearSRGB).0
                XCTAssertTrue(again.resource === owner.resource)
                XCTAssertFalse(context.drawingBackend.renderFrame.hasInvalidResults)
                print("RGB_OPAQUE_ORDINARY_LINEAR_STORAGE")
            }
        }
    }

    func testGrayscaleSourceDeclarationsPreserveMetadataAndSelectNamedEncodings() throws {
        let declarations = Array(45435...45475)+Array(99940...100060)+[50000,200000]
        var checked = 0
        for bits in [8,16] {
            for alpha in [false,true] {
                let base = png(bits: bits,alpha: alpha,independent16Bits: true,monochrome: true)
                for declaration in [Int?](arrayLiteral: nil)+declarations.map(Optional.some) {
                    let data = replacingDeclaration(base,gamma: declaration.map(UInt32.init))
                    let bitmap = try XCTUnwrap(data.withUnsafeBytes {
                        VVD.Image(data: $0,preservingSource: true)
                    })
                    let info = try XCTUnwrap(bitmap.colorInformation)
                    let key = "bits=\(bits) alpha=\(alpha) gamma=\(String(describing: declaration))"
                    XCTAssertEqual(info.model,.monochrome,key)
                    XCTAssertNil(info.sRGBRenderingIntent,key)
                    if let declaration {
                        let gamma = try XCTUnwrap(info.gamma,key)
                        XCTAssertEqual(gamma,Double(declaration)/100000,key)
                        XCTAssertEqual((gamma*100000).rounded(),Double(declaration),key)
                    } else {
                        XCTAssertNil(info.gamma,key)
                    }
                    let expected: RBColorSpace?
                    if declaration == nil || declaration.map({ (45445...45464).contains($0) }) == true {
                        expected = .sRGB
                    } else if declaration.map({ (99951...100050).contains($0) }) == true {
                        expected = .linearSRGB
                    } else {
                        expected = nil
                    }
                    let header = ImageTexture(bitmap: bitmap,encodedData: data)
                    XCTAssertEqual(header?.colorSpace,expected,key)
                    if let header {
                        XCTAssertEqual(header.bitmapSource?.colorInformation,bitmap.colorInformation,key)
                        XCTAssertEqual(header.bitmapSource?.pixelFormat,bitmap.pixelFormat,key)
                        let retained = try XCTUnwrap(header.bitmapSource,key)
                        XCTAssertEqual(retained.withUnsafeBytes { Data($0) },bitmap.withUnsafeBytes { Data($0) },key)
                        XCTAssertEqual(header.sourceKind,.bitmap,key)
                        XCTAssertEqual(header.pixelSize,CGSize(width: 128,height: 128),key)
                    }
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked,660)
        // Retain the RGB controls alongside the monochrome boundary checks.
        for bits in [8,16] {
            for alpha in [false,true] {
                let base = png(bits: bits,alpha: alpha,independent16Bits: true)
                for gamma: UInt32 in [45445,45455,45464,99951,99999,100000,100050] {
                    let data = replacingDeclaration(base,gamma: gamma)
                    let bitmap = try XCTUnwrap(data.withUnsafeBytes {
                        VVD.Image(data: $0,preservingSource: true)
                    })
                    let header = ImageTexture(bitmap: bitmap,encodedData: data)
                    XCTAssertEqual(header?.colorSpace,gamma < 99951 ? .sRGB : .linearSRGB)
                }
            }
        }
        print("GRAYSCALE_DECLARATION_CLASSIFICATION \(checked)")
    }

    private func expected(bits: Int, linear: Bool) -> Data {
        var result = Data()
        for y in 0..<128 {
            for x in 0..<128 {
                let rgba = components(x: x, y: y)
                if bits == 8 {
                    result += Data([2,1,0].map { UInt8((rgba[$0]*rgba[3]+127)/255) } + [UInt8(rgba[3])])
                } else {
                    let alpha = Double(rgba[3]*257)/65535
                    for channel in 0..<4 {
                        var value = Double(rgba[channel]*257)/65535
                        if channel != 3 {
                            if linear { value = value <= 0.04045 ? value/12.92 : pow((value+0.055)/1.055,2.4) }
                            value *= alpha
                        }
                        result += word(Float16(value).bitPattern.littleEndian)
                    }
                }
            }
        }
        return result
    }

    private func prepare(_ image: VUI.Image, custom: Bool, context: GraphicsContext,
                         space: RBColorSpace) throws -> (RBTexture.Owner, ImageTexture) {
        let frame = context.drawingBackend.renderFrame
        let params = RBRenderParams(frame: frame, commandBuffer: context.commandBuffer,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: .rgba8Unorm, size: SIMD2(24,24), workingColorSpace: space)
        if custom {
            let shader = Shader(function: ShaderLibrary(data: Data([0]))[dynamicMember: "uncompiled"],
                                arguments: [.image(image)])
            let closure = shader.makeRBShader(in: context.environment, context: context).closure
            let header = try XCTUnwrap(closure.arguments.first?.image)
            let texture = try frame.device.withQueueContext { try XCTUnwrap(closure.prepare(params).first).get() }
            return (texture, header)
        }
        let graphics = context.resolve(image).resolved
        guard case let .texture(header) = graphics.contents else {
            throw NSError(domain: "BitmapPreparation", code: 1)
        }
        let paint = RBFill.Image(image: graphics, transform: .identity,
                                 tint: SIMD4(repeating: 1), usesImageAlpha: false)
        let texture = try frame.device.withQueueContext {
            try XCTUnwrap(paint.prepare(params, receiving: .identity))
        }
        return (texture, header)
    }

    @MainActor
    func testFirstMinifiedPNGDrawPreparesAndReusesReducedPixels() async throws {
        try await withGraphicsTestDeviceContext { device in
            try withBundle(bits: 8) { bundle in
                let command = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: command))
                let image = VUI.Image("source.png", bundle: bundle).interpolation(.high)
                let paint = RBFill.Image(image: context.resolve(image).resolved,
                    transform: .init(scaleX: 8, y: 8), tint: SIMD4(repeating: 1), usesImageAlpha: false)
                let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: command,
                    deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                    format: .rgba8Unorm, size: SIMD2(24, 24), workingColorSpace: .sRGB)
                let first = try XCTUnwrap(paint.prepare(params, receiving: .identity)).resource
                XCTAssertEqual(first.texture.width, 16)
                XCTAssertEqual(first.texture.height, 16)
                XCTAssertEqual(first.texture.pixelFormat, .bgra8Unorm)
                let parent = try XCTUnwrap(first.parent as? RBBuffer)
                let buffer = try XCTUnwrap(parent.buffer as? TextureBuffer)
                var pixels = Data()
                for y in 0..<16 {
                    pixels.append(Data(bytes: parent.contents + y * buffer.bytesPerRow, count: 16 * 4))
                }
                XCTAssertEqual(SHA256.hash(data: pixels).string,
                               "106d874a31d53bd11dc6f5109499e310ef6872c11d52614252f3a4c1f1fe81db")
                XCTAssertTrue(try XCTUnwrap(paint.prepare(params, receiving: .identity)).resource === first)
            }
        }
    }

    @MainActor
    func testPublicBitmapOperandsPrepareOriginalBytesWithBufferParents() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            for (bits,custom,linear) in [(8,false,false),(8,false,true),(8,true,false),(8,true,true),
                                         (16,false,false),(16,false,true),(16,true,true)] {
                try withBundle(bits: bits) { bundle in
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(x: 0,y: 0,width: 24,height: 24), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: CGSize(width: 24,height: 24), commandBuffer: commands))
                    context.clear(with: .clear)
                    let image = VUI.Image("source.png",bundle: bundle)
                    let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                    let (owner,header) = try prepare(image,custom: custom,context: context,space: space)
                    let texture = owner.resource
                    let format: PixelFormat = bits == 16 ? .rgba16Float
                        : custom && linear ? .bgra8Unorm_srgb : .bgra8Unorm
                    XCTAssertEqual(texture.texture.pixelFormat,format)
                    XCTAssertEqual(texture.colorSpace,bits == 8 && !custom ? .sRGB : space)
                    XCTAssertEqual(texture.usage,0)
                    XCTAssertEqual(texture.swizzle,0)
                    XCTAssertFalse(texture.isView)
                    XCTAssertTrue(header.sourceKind == .bitmap)
                    XCTAssertNotNil(texture.parent as? RBBuffer)
                    if let parent = texture.parent as? RBBuffer,
                       let buffer = parent.buffer as? TextureBuffer {
                        let packed = 128*(bits == 8 ? 4 : 8)
                        let expected = expected(bits: bits,linear: linear)
                        var actual = Data()
                        let raw = UnsafeRawBufferPointer(start: parent.contents,count: parent.length)
                        for y in 0..<128 {
                            actual += raw[(y*buffer.bytesPerRow)..<(y*buffer.bytesPerRow+packed)]
                            XCTAssertTrue(raw[(y*buffer.bytesPerRow+packed)..<((y+1)*buffer.bytesPerRow)].allSatisfy { $0 == 0 })
                        }
                        XCTAssertEqual(actual,expected)
                        let repeated = try prepare(image,custom: custom,context: context,space: space).0
                        XCTAssertTrue(repeated.resource === texture)
                    }
                    XCTAssertFalse(context.drawingBackend.renderFrame.hasInvalidResults)
                }
            }
        }
    }

    @MainActor
    func testPreparedBitmapBufferOutlivesItsHeaderAndCache() async throws {
        weak var retiredBuffer: RBBuffer?
        try await withGraphicsTestDeviceContext { device in
            try withBundle(bits: 8) { bundle in
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let scene = SceneResources()
                let context = try XCTUnwrap(GraphicsContext(sceneResources: scene, environment: .init(),
                    viewport: CGRect(x: 0,y: 0,width: 24,height: 24), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: CGSize(width: 24,height: 24), commandBuffer: commands))
                var prepared = try prepare(VUI.Image("source.png",bundle: bundle),custom: true,
                                           context: context,space: .sRGB) as (RBTexture.Owner,ImageTexture)?
                let owner = try XCTUnwrap(prepared?.0)
                weak let header = prepared?.1
                let parent = try XCTUnwrap(owner.resource.parent as? RBBuffer)
                retiredBuffer = parent
                prepared = nil
                scene.cachedTextures.removeAll()
                XCTAssertNil(header)
                let frame = context.drawingBackend.renderFrame
                try frame.device.withQueueContext {
                    let cache = try XCTUnwrap(frame.device.textureCaches.values.first)
                    owner.resource.setFrameID(7,age: 1000)
                    var next = UInt32.max
                    XCTAssertTrue(cache.prune(completed: 7,recent: 500,expired: 100,nextCollection: &next))
                    XCTAssertTrue(owner.resource.parent === parent)
                    XCTAssertGreaterThan(parent.ownerCount,0)
                    XCTAssertNotNil(retiredBuffer)
                }
            }
        }
        XCTAssertNil(retiredBuffer)
    }

    @MainActor
    func testFailedRenderedCopyReloadsOriginalBitmapWithoutInvalidatingFrame() async throws {
        final class RejectingDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
            var rejectsCopy = false
            private(set) var rejectedCopies = 0
            override func makeTexture(descriptor: TextureDescriptor) -> Texture? {
                if rejectsCopy && descriptor.pixelFormat == .rgba16Float && descriptor.usage.contains(.renderTarget) {
                    rejectedCopies += 1
                    return nil
                }
                return super.makeTexture(descriptor: descriptor)
            }
        }
        try await withGraphicsTestDeviceContext { originalDevice in
            let masked = RejectingDevice(originalDevice.device,features: originalDevice.device.features)
            let device = GraphicsDeviceContext(device: masked)
            try withBundle(bits: 16) { bundle in
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),environment: .init(),
                    viewport: CGRect(x: 0,y: 0,width: 24,height: 24),contentOffset: .zero,
                    contentScaleFactor: 1,resolution: CGSize(width: 24,height: 24),commandBuffer: commands))
                let image = VUI.Image("source.png",bundle: bundle)
                let original = try prepare(image,custom: false,context: context,space: .sRGB).0
                masked.rejectsCopy = true
                let converted = try prepare(image,custom: true,context: context,space: .linearSRGB).0
                XCTAssertEqual(masked.rejectedCopies,1)
                XCTAssertFalse(original.resource === converted.resource)
                XCTAssertEqual(converted.resource.texture.pixelFormat,.rgba16Float)
                XCTAssertEqual(converted.resource.colorSpace,.linearSRGB)
                XCTAssertEqual(converted.resource.usage,0)
                let parent = try XCTUnwrap(converted.resource.parent as? RBBuffer)
                let buffer = try XCTUnwrap(parent.buffer as? TextureBuffer)
                var pixels = Data()
                let bytes = UnsafeRawBufferPointer(start: parent.contents,count: parent.length)
                for y in 0..<128 {
                    pixels += bytes[(y*buffer.bytesPerRow)..<(y*buffer.bytesPerRow+1024)]
                    XCTAssertTrue(bytes[(y*buffer.bytesPerRow+1024)..<((y+1)*buffer.bytesPerRow)].allSatisfy { $0 == 0 })
                }
                XCTAssertEqual(pixels,expected(bits: 16,linear: true))
                let repeated = try prepare(image,custom: true,context: context,space: .linearSRGB).0
                XCTAssertTrue(repeated.resource === converted.resource)
                XCTAssertEqual(masked.rejectedCopies,1)
                XCTAssertFalse(context.drawingBackend.renderFrame.hasInvalidResults)
            }
        }
    }

    @MainActor
    func testBitmapViewsDiscardVolatileBufferAncestorsBeforeReusingBase() async throws {
        try await withGraphicsTestDeviceContext { device in
            try withBundle(bits: 8) { bundle in
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),environment: .init(),
                    viewport: CGRect(x: 0,y: 0,width: 24,height: 24),contentOffset: .zero,
                    contentScaleFactor: 1,resolution: CGSize(width: 24,height: 24),commandBuffer: commands))
                let image = VUI.Image("source.png",bundle: bundle)
                let base = try prepare(image,custom: false,context: context,space: .sRGB).0
                let view = try prepare(image,custom: true,context: context,space: .linearSRGB).0
                XCTAssertTrue(view.resource.isView)
                XCTAssertTrue(view.resource.parent === base.resource)
                let buffer = try XCTUnwrap(base.resource.parent as? RBBuffer)
                context.drawingBackend.device.withQueueContext { buffer.setVolatile(true) }
                let replacement = try prepare(image,custom: true,context: context,space: .linearSRGB).0
                XCTAssertFalse(replacement.resource === view.resource)
                XCTAssertFalse(buffer.isVolatile)
                XCTAssertFalse(context.drawingBackend.renderFrame.hasInvalidResults)
            }
        }
    }

    @MainActor
    func testBitmapSamplingIsIndependentOfEarlierPaints() async throws {
        try await withGraphicsTestDeviceContext { device in
            let target = try DrawingOrderTarget(device)
            let url = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let function = ShaderFunction(library: ShaderLibrary(url: url), name: "bitmap_source")
            try withBundle(bits: 8) { bundle in
                for route in DrawingOrderTarget.Route.allCases {
                    for format in [PixelFormat.rgba8Unorm, .rgba16Float] {
                        for space in [RBColorSpace.sRGB, .linearSRGB] {
                            for custom in [false, true] {
                                func capture(_ prime: Bool) throws -> [UInt8] {
                                    let image = VUI.Image("source.png", bundle: bundle)
                                    let shader = Shader(function: function, arguments: [.image(image)])
                                    let output = try target.render(route, format: format, space: space) { context in
                                        func paint(_ shaderPaint: Bool, x: CGFloat) {
                                            if shaderPaint {
                                                let rect = CGRect(x: x, y: 0, width: 16, height: 16)
                                                context.fill(Path(rect), with: .shader(shader),
                                                             style: .init(antialiased: false))
                                            } else {
                                                context.draw(image, in: CGRect(x: x, y: 0, width: 128, height: 128))
                                            }
                                        }
                                        if prime { paint(!custom, x: 16) }
                                        paint(custom, x: 0)
                                    }
                                    return (0..<16).flatMap { row in
                                        let start = row * 32 * 4
                                        return Array(output[start..<(start + 16 * 4)])
                                    }
                                }
                                let single = try capture(false)
                                let shared = try capture(true)
                                XCTAssertTrue(single.contains { $0 != 0 })
                                let maximum = zip(single, shared).map { abs(Int($0) - Int($1)) }.max()!
                                XCTAssertLessThanOrEqual(maximum, 2, "\(route) \(format) \(space) custom=\(custom)")
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testPublicDrawAndShaderBitmapOutputsAcrossDirectAndRecording() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let library = ShaderLibrary(url: shaderURL)
            for (bits,custom,linear) in [(8,false,false),(8,false,true),(8,true,false),(8,true,true),
                                         (16,false,false),(16,false,true),(16,true,true)] {
                let key = "\(bits)-\(custom)-\(linear)"
                let stream = OutputStream.toMemory()
                guard case .success = decompress(input: InputStream(data: Data(base64Encoded: Self.references[key]!)!),
                    output: stream, algorithm: .zstd) else { return XCTFail("Invalid bitmap reference") }
                let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                try withBundle(bits: bits) { bundle in
                    var first: [UInt8]?
                    for recorded in [false,true] {
                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                        let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                        let targets = try XCTUnwrap(RenderTargetSet(device: device.device,
                            resolution: CGSize(width: 24,height: 24), colorFormat: .rgba8Unorm, colorSpace: space))
                        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                            viewport: CGRect(x: 0,y: 0,width: 24,height: 24), contentOffset: .zero,
                            contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                        RBDrawingStateSetDefaultColorSpace(context.storage.state,space)
                        context.clear(with: .clear)
                        let image = VUI.Image("source.png",bundle: bundle)
                        func draw(_ context: inout GraphicsContext) {
                            if custom {
                                let shader = Shader(function: ShaderFunction(library: library,name: "bitmap_source"),
                                                    arguments: [.image(image)])
                                context.fill(Path(CGRect(x: 0,y: 0,width: 16,height: 16)),with: .shader(shader),
                                             style: .init(antialiased: false))
                            } else {
                                context.draw(image,in: CGRect(x: 0,y: 0,width: 128,height: 128))
                            }
                        }
                        if recorded {
                            var recording = context.recordingContext(size: CGSize(width: 24,height: 24))
                            draw(&recording)
                            recording.recording!.moveContents().draw(in: context)
                        } else { draw(&context) }
                        context.finish()
                        let done = expectation(description: key)
                        commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                        XCTAssertNoThrow(try commands.commit())
                        wait(for: [done],timeout: 15)
                        let output = try readGraphicsRGBA8(context.backdrop,device: device)
                        XCTAssertEqual(output.count,reference.count)
                        let maximum = zip(output,reference).map { abs(Int($0)-Int($1)) }.max()!
                        XCTAssertLessThanOrEqual(maximum,2,key+" recorded=\(recorded)")
                        if let first { XCTAssertEqual(output,first,key) } else { first = output }
                        if let directory = ProcessInfo.processInfo.environment["VUI_BITMAP_PREPARATION_CAPTURE_DIRECTORY"] {
                            let url = URL(fileURLWithPath: directory)
                            try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true)
                            try Data(output).write(to: url.appendingPathComponent(key+"-recorded-\(recorded).rgba"))
                        }
                        print("BITMAP_PREPARATION \(key) recorded=\(recorded) max=\(maximum)")
                    }
                }
            }
        }
    }

    @MainActor
    func testLinearOriginalBitmapRequestsAndStorage() async throws {
        try await withGraphicsTestDeviceContext { device in
            for bits in [8,16] {
                for alpha in [false,true] {
                    try withBundle(bits: bits,alpha: alpha,sourceLinear: true,independent16Bits: true) { bundle in
                        for custom in [false,true] {
                            for linear in [false,true] {
                                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),environment: .init(),
                                    viewport: CGRect(x: 0,y: 0,width: 24,height: 24),contentOffset: .zero,
                                    contentScaleFactor: 1,resolution: CGSize(width: 24,height: 24),commandBuffer: commands))
                                context.clear(with: .clear)
                                let image = VUI.Image("source.png",bundle: bundle)
                                let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                let (owner,header) = try prepare(image,custom: custom,context: context,space: space)
                                XCTAssertTrue(header.sourceKind == .bitmap)
                                XCTAssertEqual(header.colorSpace,.linearSRGB)
                                let resource = owner.resource
                                let encodedOrdinary = bits == 8 && alpha && !custom
                                let color: RBColorSpace = encodedOrdinary ? .sRGB : space
                                let format: PixelFormat = bits == 16 ? .rgba16Float
                                    : color == .linearSRGB ? .bgra8Unorm_srgb : .bgra8Unorm
                                XCTAssertEqual(resource.texture.pixelFormat,format)
                                XCTAssertEqual(resource.colorSpace,color)
                                XCTAssertEqual(resource.usage,0)
                                XCTAssertEqual(resource.swizzle,0)
                                XCTAssertFalse(resource.isView)
                                let parent = try XCTUnwrap(resource.parent as? RBBuffer)
                                let buffer = try XCTUnwrap(parent.buffer as? TextureBuffer)
                                let packedStride = 128*(bits == 8 ? 4 : 8)
                                let raw = UnsafeRawBufferPointer(start: parent.contents,count: parent.length)
                                var packed = Data()
                                for y in 0..<128 {
                                    packed += raw[(y*buffer.bytesPerRow)..<(y*buffer.bytesPerRow+packedStride)]
                                    XCTAssertTrue(raw[(y*buffer.bytesPerRow+packedStride)..<((y+1)*buffer.bytesPerRow)].allSatisfy { $0 == 0 })
                                }
                                XCTAssertTrue(raw[(128*buffer.bytesPerRow)..<raw.count].allSatisfy { $0 == 0 })
                                if bits == 8 || linear {
                                    XCTAssertEqual(SHA256.hash(data: packed).string,Self.linearStorage["\(bits)-\(alpha)"])
                                }
                                let repeated = try prepare(image,custom: custom,context: context,space: space).0
                                XCTAssertTrue(repeated.resource === resource)
                                XCTAssertFalse(context.drawingBackend.renderFrame.hasInvalidResults)
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testLinearPublicDrawAndShaderOutputsAcrossDirectAndRecording() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let library = ShaderLibrary(url: shaderURL)
            for bits in [8,16] {
                for alpha in [false,true] {
                    for custom in [false,true] {
                        for linear in [false,true] {
                            let key = "\(bits)-\(alpha)-\(custom)-\(linear)"
                            let stream = OutputStream.toMemory()
                            guard case .success = decompress(input: InputStream(data: Data(base64Encoded: Self.linearReferences[key]!)!),
                                output: stream, algorithm: .zstd) else { return XCTFail("Invalid bitmap reference") }
                            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                            try withBundle(bits: bits,alpha: alpha,sourceLinear: true,independent16Bits: true) { bundle in
                                var first: [UInt8]?
                                for recorded in [false,true] {
                                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                                    let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                    let targets = try XCTUnwrap(RenderTargetSet(device: device.device,
                                        resolution: CGSize(width: 24,height: 24), colorFormat: .rgba8Unorm, colorSpace: space))
                                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                                        viewport: CGRect(x: 0,y: 0,width: 24,height: 24), contentOffset: .zero,
                                        contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                                    RBDrawingStateSetDefaultColorSpace(context.storage.state,space)
                                    context.clear(with: .clear)
                                    let image = VUI.Image("source.png",bundle: bundle)
                                    func draw(_ context: inout GraphicsContext) {
                                        if custom {
                                            let shader = Shader(function: ShaderFunction(library: library,name: "bitmap_source"),
                                                                arguments: [.image(image)])
                                            context.fill(Path(CGRect(x: 0,y: 0,width: 16,height: 16)),with: .shader(shader),
                                                         style: .init(antialiased: false))
                                        } else {
                                            context.draw(image,in: CGRect(x: 0,y: 0,width: 128,height: 128))
                                        }
                                    }
                                    if recorded {
                                        var recording = context.recordingContext(size: CGSize(width: 24,height: 24))
                                        draw(&recording)
                                        recording.recording!.moveContents().draw(in: context)
                                    } else { draw(&context) }
                                    context.finish()
                                    let done = expectation(description: key)
                                    commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                                    XCTAssertNoThrow(try commands.commit())
                                    wait(for: [done],timeout: 15)
                                    let output = try readGraphicsRGBA8(context.backdrop,device: device)
                                    XCTAssertEqual(output.count,reference.count)
                                    let maximum = zip(output,reference).map { abs(Int($0)-Int($1)) }.max()!
                                    XCTAssertLessThanOrEqual(maximum,2,key+" recorded=\(recorded)")
                                    if let first { XCTAssertEqual(output,first,key) } else { first = output }
                                    if let directory = ProcessInfo.processInfo.environment["VUI_LINEAR_BITMAP_CAPTURE_DIRECTORY"] {
                                        let url = URL(fileURLWithPath: directory)
                                        try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true)
                                        try Data(output).write(to: url.appendingPathComponent(key+"-recorded-\(recorded).rgba"))
                                    }
                                    print("LINEAR_BITMAP_PREPARATION \(key) recorded=\(recorded) max=\(maximum)")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testGrayscaleOriginalBitmapRequestsAndStorage() async throws {
        try await withGraphicsTestDeviceContext { device in
            for bits in [8,16] {
                for alpha in [false,true] {
                    for declaration in Self.grayscaleDeclarations {
                        let sourceLinear = declaration.sourceLinear
                        let additional = declaration.name != "srgb" && declaration.name != "linear"
                        try withBundle(bits: bits,alpha: alpha,sourceLinear: sourceLinear,
                                       independent16Bits: true,monochrome: true,
                                       sourceGamma: declaration.gamma,untagged: declaration.untagged) { bundle in
                            for custom in [false,true] {
                                for linear in [false,true] {
                                    let referenceKey = "\(bits)-\(alpha)-\(sourceLinear)-\(custom)-\(linear)"
                                    let key = additional ? declaration.name+"-"+referenceKey : referenceKey
                                    do {
                                        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                                        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),environment: .init(),
                                            viewport: CGRect(x: 0,y: 0,width: 24,height: 24),contentOffset: .zero,
                                            contentScaleFactor: 1,resolution: CGSize(width: 24,height: 24),commandBuffer: commands))
                                        context.clear(with: .clear)
                                        let image = VUI.Image("source.png",bundle: bundle)
                                        let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                        let (owner,header) = try prepare(image,custom: custom,context: context,space: space)
                                        XCTAssertTrue(header.sourceKind == .bitmap,key)
                                        XCTAssertEqual(header.colorSpace,sourceLinear ? .linearSRGB : .sRGB,key)
                                        let resource = owner.resource
                                        let color: RBColorSpace = bits == 8 && !custom ? .sRGB : space
                                        let format: PixelFormat
                                        let swizzle: UInt8
                                        let packedStride: Int
                                        if alpha && bits == 16 {
                                            format = .rgba16Float
                                            swizzle = 0
                                            packedStride = 128*8
                                        } else if alpha && color == .linearSRGB {
                                            format = .bgra8Unorm_srgb
                                            swizzle = 0
                                            packedStride = 128*4
                                        } else if alpha {
                                            format = .rg8Unorm
                                            swizzle = 4
                                            packedStride = 128*2
                                        } else if bits == 16 || color == .linearSRGB {
                                            format = .r16Unorm
                                            swizzle = 3
                                            packedStride = 128*2
                                        } else {
                                            format = .r8Unorm
                                            swizzle = 3
                                            packedStride = 128
                                        }
                                        XCTAssertEqual(resource.texture.pixelFormat,format,key)
                                        XCTAssertEqual(resource.colorSpace,color,key)
                                        XCTAssertEqual(resource.usage,0,key)
                                        XCTAssertEqual(resource.swizzle,swizzle,key)
                                        XCTAssertFalse(resource.isView,key)
                                        let parent = try XCTUnwrap(resource.parent as? RBBuffer,key)
                                        let buffer = try XCTUnwrap(parent.buffer as? TextureBuffer,key)
                                        let raw = UnsafeRawBufferPointer(start: parent.contents,count: parent.length)
                                        var packed = Data()
                                        for y in 0..<128 {
                                            packed += raw[(y*buffer.bytesPerRow)..<(y*buffer.bytesPerRow+packedStride)]
                                            XCTAssertTrue(raw[(y*buffer.bytesPerRow+packedStride)..<((y+1)*buffer.bytesPerRow)].allSatisfy { $0 == 0 },key)
                                        }
                                        XCTAssertTrue(raw[(128*buffer.bytesPerRow)..<raw.count].allSatisfy { $0 == 0 },key)
                                        XCTAssertEqual(SHA256.hash(data: packed).string,Self.grayscaleStorage[referenceKey],key)
                                        let repeated = try prepare(image,custom: custom,context: context,space: space).0
                                        XCTAssertTrue(repeated.resource === resource,key)
                                        XCTAssertFalse(context.drawingBackend.renderFrame.hasInvalidResults,key)
                                        print("\(additional ? "GRAYSCALE_DECLARATION_STORAGE" : "GRAYSCALE_BITMAP_STORAGE") \(key)")
                                    } catch {
                                        XCTFail("\(key): \(error)")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testGrayscalePublicDrawAndShaderOutputsAcrossDirectAndRecording() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let library = ShaderLibrary(url: shaderURL)
            for declaration in Self.grayscaleDeclarations {
            let sourceLinear = declaration.sourceLinear
            let additional = declaration.name != "srgb" && declaration.name != "linear"
            for bits in [8,16] {
                for alpha in [false,true] {
                    for custom in [false,true] {
                        for linear in [false,true] {
                            let referenceKey = "\(bits)-\(alpha)-\(sourceLinear)-\(custom)-\(linear)"
                            let key = additional ? declaration.name+"-"+referenceKey : referenceKey
                            let stream = OutputStream.toMemory()
                            guard case .success = decompress(input: InputStream(data: Data(base64Encoded: Self.grayscaleReferences[referenceKey]!)!),
                                output: stream, algorithm: .zstd) else { return XCTFail("Invalid bitmap reference") }
                            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                            try withBundle(bits: bits,alpha: alpha,sourceLinear: sourceLinear,independent16Bits: true,
                                           monochrome: true,sourceGamma: declaration.gamma,untagged: declaration.untagged) { bundle in
                                var first: [UInt8]?
                                for recorded in [false,true] {
                                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                                    let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                    let targets = try XCTUnwrap(RenderTargetSet(device: device.device,
                                        resolution: CGSize(width: 24,height: 24), colorFormat: .rgba8Unorm, colorSpace: space))
                                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                                        viewport: CGRect(x: 0,y: 0,width: 24,height: 24), contentOffset: .zero,
                                        contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                                    RBDrawingStateSetDefaultColorSpace(context.storage.state,space)
                                    context.clear(with: .clear)
                                    let image = VUI.Image("source.png",bundle: bundle)
                                    func draw(_ context: inout GraphicsContext) {
                                        if custom {
                                            let shader = Shader(function: ShaderFunction(library: library,name: "bitmap_source"),
                                                                arguments: [.image(image)])
                                            context.fill(Path(CGRect(x: 0,y: 0,width: 16,height: 16)),with: .shader(shader),
                                                         style: .init(antialiased: false))
                                        } else {
                                            context.draw(image,in: CGRect(x: 0,y: 0,width: 128,height: 128))
                                        }
                                    }
                                    if recorded {
                                        var recording = context.recordingContext(size: CGSize(width: 24,height: 24))
                                        draw(&recording)
                                        recording.recording!.moveContents().draw(in: context)
                                    } else { draw(&context) }
                                    context.finish()
                                    let done = expectation(description: key)
                                    commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                                    XCTAssertNoThrow(try commands.commit())
                                    wait(for: [done],timeout: 15)
                                    let output = try readGraphicsRGBA8(context.backdrop,device: device)
                                    XCTAssertEqual(output.count,reference.count)
                                    let maximum = zip(output,reference).map { abs(Int($0)-Int($1)) }.max()!
                                    XCTAssertLessThanOrEqual(maximum,2,key+" recorded=\(recorded)")
                                    if let first { XCTAssertEqual(output,first,key) } else { first = output }
                                    let captureKey = additional ? "VUI_GRAYSCALE_DECLARATION_CAPTURE_DIRECTORY" : "VUI_GRAYSCALE_BITMAP_CAPTURE_DIRECTORY"
                                    if let directory = ProcessInfo.processInfo.environment[captureKey] {
                                        let url = URL(fileURLWithPath: directory)
                                        try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true)
                                        try Data(output).write(to: url.appendingPathComponent(key+"-recorded-\(recorded).rgba"))
                                    }
                                    print("\(additional ? "GRAYSCALE_DECLARATION_PREPARATION" : "GRAYSCALE_BITMAP_PREPARATION") \(key) recorded=\(recorded) max=\(maximum)")
                                }
                            }
                        }
                    }
                }
            }
            }
        }
    }

    @MainActor
    func testRGBNamedDeclarationsRequestsAndStorage() async throws {
        try await withGraphicsTestDeviceContext { device in
            var canonical: [String:Data] = [:]
            for bits in [8,16] {
                for alpha in [false,true] {
                    for declarationIndex in Self.rgbDeclarations.indices {
                        let declaration = Self.rgbDeclarations[declarationIndex]
                        let sourceLinear = declaration.sourceLinear
                        try withRGBBundle(bits: bits,alpha: alpha,declaration: declarationIndex) { bundle in
                            for custom in [false,true] {
                                for linear in [false,true] {
                                    let referenceKey = "\(bits)-\(alpha)-\(sourceLinear)-\(custom)-\(linear)"
                                    let key = declaration.name+"-"+referenceKey
                                    do {
                                        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                                        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),environment: .init(),
                                            viewport: CGRect(x: 0,y: 0,width: 24,height: 24),contentOffset: .zero,
                                            contentScaleFactor: 1,resolution: CGSize(width: 24,height: 24),commandBuffer: commands))
                                        context.clear(with: .clear)
                                        let image = VUI.Image("source.png",bundle: bundle)
                                        let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                        let (owner,header) = try prepare(image,custom: custom,context: context,space: space)
                                        XCTAssertTrue(header.sourceKind == .bitmap,key)
                                        XCTAssertEqual(header.colorSpace,sourceLinear ? .linearSRGB : .sRGB,key)
                                        let resource = owner.resource
                                        let color: RBColorSpace = bits == 8 && alpha && !custom ? .sRGB : space
                                        let format: PixelFormat = bits == 16 ? .rgba16Float
                                            : color == .linearSRGB ? .bgra8Unorm_srgb : .bgra8Unorm
                                        let swizzle: UInt8 = 0
                                        let packedStride = 128*(bits == 8 ? 4 : 8)
                                        XCTAssertEqual(resource.texture.pixelFormat,format,key)
                                        XCTAssertEqual(resource.colorSpace,color,key)
                                        XCTAssertEqual(resource.usage,0,key)
                                        XCTAssertEqual(resource.swizzle,swizzle,key)
                                        XCTAssertFalse(resource.isView,key)
                                        let parent = try XCTUnwrap(resource.parent as? RBBuffer,key)
                                        let buffer = try XCTUnwrap(parent.buffer as? TextureBuffer,key)
                                        let raw = UnsafeRawBufferPointer(start: parent.contents,count: parent.length)
                                        var packed = Data()
                                        for y in 0..<128 {
                                            packed += raw[(y*buffer.bytesPerRow)..<(y*buffer.bytesPerRow+packedStride)]
                                            XCTAssertTrue(raw[(y*buffer.bytesPerRow+packedStride)..<((y+1)*buffer.bytesPerRow)].allSatisfy { $0 == 0 },key)
                                        }
                                        XCTAssertTrue(raw[(128*buffer.bytesPerRow)..<raw.count].allSatisfy { $0 == 0 },key)
                                        // Cross-encoding sixteen-bit conversion retains its
                                        // separate scalar/vector diagnostic and public bound.
                                        if bits == 8 || sourceLinear == linear {
                                            XCTAssertEqual(SHA256.hash(data: packed).string,Self.rgbNamedStorage[referenceKey],key)
                                        }
                                        if let original = canonical[referenceKey] {
                                            XCTAssertEqual(packed,original,key)
                                        } else { canonical[referenceKey] = packed }
                                        let repeated = try prepare(image,custom: custom,context: context,space: space).0
                                        XCTAssertTrue(repeated.resource === resource,key)
                                        XCTAssertFalse(context.drawingBackend.renderFrame.hasInvalidResults,key)
                                        print("RGB_NAMED_STORAGE \(key)")
                                    } catch {
                                        XCTFail("\(key): \(error)")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testRGBNamedDeclarationsPublicDrawAndShaderOutputsAcrossDirectAndRecording() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let library = ShaderLibrary(url: shaderURL)
            for declarationIndex in Self.rgbDeclarations.indices {
                let declaration = Self.rgbDeclarations[declarationIndex]
                let sourceLinear = declaration.sourceLinear
                for bits in [8,16] {
                    for alpha in [false,true] {
                        for custom in [false,true] {
                            for linear in [false,true] {
                                let referenceKey = "\(bits)-\(alpha)-\(sourceLinear)-\(custom)-\(linear)"
                                let key = declaration.name+"-"+referenceKey
                                let stream = OutputStream.toMemory()
                                guard case .success = decompress(input: InputStream(data: Data(base64Encoded: Self.rgbNamedReferences[referenceKey]!)!),
                                    output: stream, algorithm: .zstd) else { return XCTFail("Invalid bitmap reference") }
                                let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                                try withRGBBundle(bits: bits,alpha: alpha,declaration: declarationIndex) { bundle in
                                    var first: [UInt8]?
                                    for recorded in [false,true] {
                                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                                        let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                        let targets = try XCTUnwrap(RenderTargetSet(device: device.device,
                                            resolution: CGSize(width: 24,height: 24), colorFormat: .rgba8Unorm, colorSpace: space))
                                        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                                            viewport: CGRect(x: 0,y: 0,width: 24,height: 24), contentOffset: .zero,
                                            contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                                        RBDrawingStateSetDefaultColorSpace(context.storage.state,space)
                                        context.clear(with: .clear)
                                        let image = VUI.Image("source.png",bundle: bundle)
                                        func draw(_ context: inout GraphicsContext) {
                                            if custom {
                                                let shader = Shader(function: ShaderFunction(library: library,name: "bitmap_source"),
                                                                    arguments: [.image(image)])
                                                context.fill(Path(CGRect(x: 0,y: 0,width: 16,height: 16)),with: .shader(shader),
                                                             style: .init(antialiased: false))
                                            } else {
                                                context.draw(image,in: CGRect(x: 0,y: 0,width: 128,height: 128))
                                            }
                                        }
                                        if recorded {
                                            var recording = context.recordingContext(size: CGSize(width: 24,height: 24))
                                            draw(&recording)
                                            recording.recording!.moveContents().draw(in: context)
                                        } else { draw(&context) }
                                        context.finish()
                                        let done = expectation(description: key)
                                        commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                                        XCTAssertNoThrow(try commands.commit())
                                        wait(for: [done],timeout: 15)
                                        let output = try readGraphicsRGBA8(context.backdrop,device: device)
                                        XCTAssertEqual(output.count,reference.count)
                                        let maximum = zip(output,reference).map { abs(Int($0)-Int($1)) }.max()!
                                        XCTAssertLessThanOrEqual(maximum,2,key+" recorded=\(recorded)")
                                        if let first { XCTAssertEqual(output,first,key) } else { first = output }
                                        if let directory = ProcessInfo.processInfo.environment["VUI_RGB_NAMED_BITMAP_CAPTURE_DIRECTORY"] {
                                            let url = URL(fileURLWithPath: directory)
                                            try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true)
                                            try Data(output).write(to: url.appendingPathComponent(key+"-recorded-\(recorded).rgba"))
                                        }
                                        print("RGB_NAMED_PREPARATION \(key) recorded=\(recorded) max=\(maximum)")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static let rgbNamedStorage: [String:String] = [
        "16-false-false-false-false": "3eb189e59e05ecce59959296039a557047a6e5df25a2af206855110f88e3ad77",
        "16-false-false-false-true": "fc11e7876e999aaaadbc3f8f193804aaa64a5e1065874cc58b3b94df854e60c9",
        "16-false-false-true-false": "3eb189e59e05ecce59959296039a557047a6e5df25a2af206855110f88e3ad77",
        "16-false-false-true-true": "fc11e7876e999aaaadbc3f8f193804aaa64a5e1065874cc58b3b94df854e60c9",
        "16-false-true-false-false": "b3795d79b34a31c355312278e75f11f7b839fb96b39500dca370be31a3d877a5",
        "16-false-true-false-true": "3eb189e59e05ecce59959296039a557047a6e5df25a2af206855110f88e3ad77",
        "16-false-true-true-false": "b3795d79b34a31c355312278e75f11f7b839fb96b39500dca370be31a3d877a5",
        "16-false-true-true-true": "3eb189e59e05ecce59959296039a557047a6e5df25a2af206855110f88e3ad77",
        "16-true-false-false-false": "c108215f7d504eb99413fcb2771b312c493e697ca6ce41d07a03e922ce4ce20e",
        "16-true-false-false-true": "2f051903730420ef62e43b614db266799ea14e8f19721b1ca8a77dcd422324c7",
        "16-true-false-true-false": "c108215f7d504eb99413fcb2771b312c493e697ca6ce41d07a03e922ce4ce20e",
        "16-true-false-true-true": "2f051903730420ef62e43b614db266799ea14e8f19721b1ca8a77dcd422324c7",
        "16-true-true-false-false": "d9750ecbe20c12503d9312fdfbb369a4d3d61ec1d9270237b2f12d0272737ffc",
        "16-true-true-false-true": "c108215f7d504eb99413fcb2771b312c493e697ca6ce41d07a03e922ce4ce20e",
        "16-true-true-true-false": "d9750ecbe20c12503d9312fdfbb369a4d3d61ec1d9270237b2f12d0272737ffc",
        "16-true-true-true-true": "c108215f7d504eb99413fcb2771b312c493e697ca6ce41d07a03e922ce4ce20e",
        "8-false-false-false-false": "97475f9dcf3a3a5e1abfee84521368b94ae212a9cadb86d3491578035ebdf187",
        "8-false-false-false-true": "97475f9dcf3a3a5e1abfee84521368b94ae212a9cadb86d3491578035ebdf187",
        "8-false-false-true-false": "97475f9dcf3a3a5e1abfee84521368b94ae212a9cadb86d3491578035ebdf187",
        "8-false-false-true-true": "97475f9dcf3a3a5e1abfee84521368b94ae212a9cadb86d3491578035ebdf187",
        "8-false-true-false-false": "0f3f2864f18345260691af01a3ca57f1c37c0e0744c6f0e8712fd60e6928f05a",
        "8-false-true-false-true": "0f3f2864f18345260691af01a3ca57f1c37c0e0744c6f0e8712fd60e6928f05a",
        "8-false-true-true-false": "0f3f2864f18345260691af01a3ca57f1c37c0e0744c6f0e8712fd60e6928f05a",
        "8-false-true-true-true": "0f3f2864f18345260691af01a3ca57f1c37c0e0744c6f0e8712fd60e6928f05a",
        "8-true-false-false-false": "788b58f80b1a46d68c74b71fdfc471f0d215ef5a818869b55d93e551b1801f13",
        "8-true-false-false-true": "788b58f80b1a46d68c74b71fdfc471f0d215ef5a818869b55d93e551b1801f13",
        "8-true-false-true-false": "788b58f80b1a46d68c74b71fdfc471f0d215ef5a818869b55d93e551b1801f13",
        "8-true-false-true-true": "788b58f80b1a46d68c74b71fdfc471f0d215ef5a818869b55d93e551b1801f13",
        "8-true-true-false-false": "acd7da5542e75c8fd0f0f018b7307070c1c48d4be3d8d2dfd26f12b17953b374",
        "8-true-true-false-true": "acd7da5542e75c8fd0f0f018b7307070c1c48d4be3d8d2dfd26f12b17953b374",
        "8-true-true-true-false": "acd7da5542e75c8fd0f0f018b7307070c1c48d4be3d8d2dfd26f12b17953b374",
        "8-true-true-true-true": "acd7da5542e75c8fd0f0f018b7307070c1c48d4be3d8d2dfd26f12b17953b374",
    ]

    private static let rgbNamedReferences: [String:String] = [
        "16-false-false-false-false": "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",
        "16-false-false-false-true": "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",
        "16-false-false-true-false": "KLUv/WAACJ0dAEb/4ycAoAf8//f/9L+8r0iDiONpO5o1IDH7oZhflR5zRaPhKLUdrweAM1nWANgA3ACSZD77ZnnDI+5PjLMfIfa4j+HqvYSkawncfInf9x97hs/I07vzbsSOJMruk+PaDY5qsDanucLdQQzqfvWn5CY+2AuYaB0P3ulm6j6vMlc57YjFXd0Aj8FWN2ba2olmYeeRYa0mBjVX2NLbHZbD6JxMFSd7g7fXB4io8Ry10cGcaR4lRIqLjBWOw0PeLzq8TdlFduEWh+uypi67ajqrCunnNbTcu8pqrwBCyAs+5BgIzPQ2Xi3uwoHyWy3FhWD5XcOK7k+qtL9SYAdGXR33RGExJwZbQSgKiEqALoFkzmizZ94qwmUKsVFGCkL7j48fr+Fx4y07SmeSo3MgNlSsSuNwz1S+IU3l/is9G270i/BHnule2Uzm+mWsVio7sS7ZwOqQ86ju+Axq6lZkuDgJqeU8RBs3BRVc0/PuRU4R62WKvWap9UdDznCpZfZgqmUMpU92MHrkoVAf0/m0sZhOGOdqci57GXlrJYpJJfeu/MaN4tFsO0avzRKr9EB7Z/Pk3YtzyhYybU+yjD1oUsdvIlHfhQQdt3HFsYqM2zgM3EWh3ZGDbAsCfliuL+sxvai7eZhDEE4UMjoPKGi1PnXm0pPmqDteVkAnd6A4tbNxI2Qua3LcJI3pQcx4TmPM5C3AJJ5i129ALnSUdpIulEN03Zs9l7Fxc5YaMUs4c2UEZG7XE8bIaHh5fKWL6rVaRH+9gvkplcc3cwlnhFLivVu3bxkEB4oBOu4LncW8oNlqS5cfYJEyUZUk19EN8pgorOvixni2CYt12EoOIwnilkf6PjQyN14sWqOVofmm6LlNSpu/noRZ6tbKSkuaHKC2yHBoXeeVnfETIqEPgb38BhDHQ18Hl3TFm7C1bTrWsT+bpnGdaUa1IpnTJsSQXgsTuuvrzhW4el+wgfcgDVN2Y2W7F6rYnUjpGDYK9dUn0EEjrPjLxDjahXXlFtSGWQy2uyrarKrPWlNwnmCBzEZQWeYjAXc1TbNnedBj26XVfSSRnppgc06j740GDEGlLhwZxbTg09FyEQI8xmTnDA7UzKS0e5EC3e8cKbnMAdipFLVOO3T6DqHPS4Eqv3xxxD1/nUtPOyYp3ZeAwG5GfAYr8OYpojEvCcCygCAnywEg+xc+r0PJU2MidkZnnaO5KBzIJ9uc+ERvEKgQ/n+/AdDXDBD+/2cEev8NAUf/7/9/////049HAcgy",
        "16-false-false-true-true": "KLUv/WAACMUcAEY/3TdAKA/45KJ8Jwqhm7NOK+qP/6/Ppx/UjsM9uOwmEggsz2d3c3d3d3d3dzdlRaCkpKSkpEz///9/yADTANgAbWeOqk1ZeRZktyzxVezDk8AIl9Pl95StunFkqR3i6msFVVbfTT19FgUda7pcKj3edHKhvLr85FocqVXjFsvw1arwRVSCp5HKWwnU2zCeyNYg1RqwKeq5JabHos2roMmZnO/LZiudinIz6sfHKeKttMOrk4MFMfEtZonuItC0WTy9ptCsmo8p3W0J/Uu5XCppPIp0Tx5ZdaYlxZfRGb9PE7POCqvNwPMwB5xF6baP5NgmkFk7OEadd2Razdh860U+dd+dLvuxXQNiNdSpYgh6KXHNyhVXfg+JzJKAsQpCxHU4RNjKhb91ULh7BAS2FzQIG0/B1WgIpmf9RZf2Mb1EMDqqg52hGcCcLFSyKyHHK2GKGy3AMBvBwZsAEliGX9wc9swO1OOaDm9qMrumreicN8UltRoA+mkwzc7AKh//htzyuXgtAGJCeRAmc3dgxQB2I8qtXfgGdl/b1W9r08HQok+VLY+OHa306NyE92VmHZKNczdm4Q5X3S68hy3BXNL0BmIG9wmysh+EbU3gS2q2rqa5tJxPsZI/rd6pVXNr+5i6XqWqM1Uq9PLRm19FWmYJKa7+mfEdPSXGUofCPN4EXkIN3g3MAHhAmLHVuGStdSXKzRD7V6B1KT6Qht7RczIOmV02Tl7P9PjRGBa78bLhJ1kYTIPK3h6czC2YBO06xa7LhlB95UOqlmZ9q4z6FAyhnVvafLSC5TaKkdclMTa0SGIzRSa8CATwxB0CvmCj7QMxxI5rgXUYC6inDpfMmqxfIXG00xE8M4WI2diDySyOHaszVOznhYa/IC5YSAoDozCUO4KIswt46LpNA9VdFpyGmvAM6oFLy+mix8mg7lZO9qam+pKp6Hc5Z1b5ZTWJZD3IG2s5Hv7DaGHDN8GEr956LtxrbVnfEvmb8h0syS6FXI8eKZ00+tk1nnl9pRzJDTIcN3Ep7YdttISDYP0eZOu2W9U2W7/0jMbX3nYud33qqj9bRCPbOLdsl1d28URrjdGshidZC3exIhiDmvef+rbcZItB0rpj389Ydix23WmVdHPds3E1M6tCWVV/DEhFHIykDhNp5GAVh/ieMIjuvT5pA8DjtZecEKgQ/n+/AdDXDBD+/2cEev8NAUf/7/9/////049HAcgy",
        "16-false-true-false-false": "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",
        "16-false-true-false-true": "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",
        "16-false-true-true-false": "KLUv/WAACDUdAEa/4EBg3B5rogBGPRpZxiRVJlUWx1KxNrQqmQtvqdaiKICSwNryDvDIBCWkVoAvv2jLk0eHgbKxvj6LCYAGD+/gHXYv0QDNAMwAWXpfOd7NxJidpqp6iOLaE5/3RYl9B5X8+nR8rYl42RLTX0pbNh5Z2akIZ6GhIOdomTGSwrvKkG4jwuszukzfwAQ9kAvZe0jKtUZbW7dQHRUS3gxC2usHy0WfKS/xIBlIR8c3UloIJdkt5Si7DVH1FkPSI2R5/gfEvHsF+ZyVq6k7UqdNWZoZZegtHJ6JTZyMlMTmHiM0ViJkBICx/NCN0wM3jyptm6CS9oCc5t8nyrlOtMYuKd525OknkaOVNkAffeQMpePIRDlq1plZMZEYGQJTVwJzsf79U927CXV7zVTumDbrAdbY9kbR3qqNHZf2NdtZ1mVmU4OVdfmKrOinsSsPMaFEsQl+JPXOo9YdCVT7DFrcHZ5uC5apved0XtcM2yrWdfSL1c3lcCSY0lTJLDN56RzUtURo5vcWp95TmncLGZP7BfNtCmFrAyrPzvsSew6ZvNqFddqWl5lZTXMdifZi7Dmp6sk+RSFNy76DwPB+ktTuw+u6DNd0BFrQv1jOuVfLs1ZcT6mqPpuCeklMGmsY9FBI5SKnJO8w8VAKS14SYlxkAPPSgQQDDfiNIN87ArmXAKR7gB/c3m/bW2/aWL7mbXtgm+VprewWP3KfFm6PtABllvqrMNJ38B7v9yR9ed/Yq9uDHnbBLnU+vOh2W7Ph7r4srfOaTGs8ORd1lRyXm7BCR70PQ+UVmKgLuA6XbyLb7TDs5rZQZx2Qju28ObTpss2rcWBDr1mLWafmenN6imq0ktuPVd2Eu2gFzzLnPYpc9x/YulPExb0AjrrfW3S8atlybmG7Tbs+YzMeJh2eFVU6CqplI7SdAG4C3Yz0sZmKp8ZMOjFjkeJgHCiB87jp+wQTvBEg0f4tcp0bZDr2B/TpDudPmuVLG1xjyahi4hx5q0nNRCUrTjKiYZ8hvwSI3zl66A1Tc/cgjux8NKrbwZB+bfF8TYa5kwTyJMxxqw7E5Q8gY+2Y8ZBGxEUzC96REXgRF33LUMEdgwm6A0XAredhujYD9DcKZKs1UD5mYOuuqS4OCr9Y0GxEkWKnmAsLgRg8h8N3IBbyZgHB7gcKsv8JqN4dlC4naDY1kDnaH/IvfldreaWW6gsQqBD+f78B0NcMEP7/ZwR6/w0BR//v/3/////Tj0cByDI=",
        "16-false-true-true-true": "KLUv/WAACJ0dAEb/4ycAoAf8//f/9L+8r0iDiONpO5o1IDH7oZhflR5zRaPhKLUdrweAM1nWANgA3ACSZD77ZnnDI+5PjLMfIfa4j+HqvYSkawncfInf9x97hs/I07vzbsSOJMruk+PaDY5qsDanucLdQQzqfvWn5CY+2AuYaB0P3ulm6j6vMlc57YjFXd0Aj8FWN2ba2olmYeeRYa0mBjVX2NLbHZbD6JxMFSd7g7fXB4io8Ry10cGcaR4lRIqLjBWOw0PeLzq8TdlFduEWh+uypi67ajqrCunnNbTcu8pqrwBCyAs+5BgIzPQ2Xi3uwoHyWy3FhWD5XcOK7k+qtL9SYAdGXR33RGExJwZbQSgKiEqALoFkzmizZ94qwmUKsVFGCkL7j48fr+Fx4y07SmeSo3MgNlSsSuNwz1S+IU3l/is9G270i/BHnule2Uzm+mWsVio7sS7ZwOqQ86ju+Axq6lZkuDgJqeU8RBs3BRVc0/PuRU4R62WKvWap9UdDznCpZfZgqmUMpU92MHrkoVAf0/m0sZhOGOdqci57GXlrJYpJJfeu/MaN4tFsO0avzRKr9EB7Z/Pk3YtzyhYybU+yjD1oUsdvIlHfhQQdt3HFsYqM2zgM3EWh3ZGDbAsCfliuL+sxvai7eZhDEE4UMjoPKGi1PnXm0pPmqDteVkAnd6A4tbNxI2Qua3LcJI3pQcx4TmPM5C3AJJ5i129ALnSUdpIulEN03Zs9l7Fxc5YaMUs4c2UEZG7XE8bIaHh5fKWL6rVaRH+9gvkplcc3cwlnhFLivVu3bxkEB4oBOu4LncW8oNlqS5cfYJEyUZUk19EN8pgorOvixni2CYt12EoOIwnilkf6PjQyN14sWqOVofmm6LlNSpu/noRZ6tbKSkuaHKC2yHBoXeeVnfETIqEPgb38BhDHQ18Hl3TFm7C1bTrWsT+bpnGdaUa1IpnTJsSQXgsTuuvrzhW4el+wgfcgDVN2Y2W7F6rYnUjpGDYK9dUn0EEjrPjLxDjahXXlFtSGWQy2uyrarKrPWlNwnmCBzEZQWeYjAXc1TbNnedBj26XVfSSRnppgc06j740GDEGlLhwZxbTg09FyEQI8xmTnDA7UzKS0e5EC3e8cKbnMAdipFLVOO3T6DqHPS4Eqv3xxxD1/nUtPOyYp3ZeAwG5GfAYr8OYpojEvCcCygCAnywEg+xc+r0PJU2MidkZnnaO5KBzIJ9uc+ERvEKgQ/n+/AdDXDBD+/2cEev8NAUf/7/9/////049HAcgy",
        "16-true-false-false-false": "KLUv/WAACF0rALpW/BNCUOhNAKvona/3DkB0W0Dw/RcuYQllBTSoXTA4iYIj4QMi4ICPWKB1UmN02SwLnMAJiZBhILVH7PpNO6WUUqbInX4KLAExASgB/r5vSwptA3RXdNQZiYepmJ62cH5jA8fe0aZBUzjgfCrjkrPsIikTNhYXTQ0XwemXVq+/LuqhB6AdJiKKfhoL8a7U0jP7pigbOhn7hoULWsJX849NRWfXXz4kxMGuIrelQZAtvfLY+tumOa/Z8dnONSa66fnhWyel51WNm4t9Z4amIWwtf6oIwFmV0J2CHYUNqd2e+FpQrLssaiEOz+6CcEQvdXl4dknLs/rmUZjbMQqcaQdWWS81HPr6y4DmDOwmaQI0mxPps5hUd9eMtjZnbyEQoolIDa8CSDr6y2QSxO26JZkug8J6YxDJ157vkZ82505CZtQclMFHFn3u/tA050dnZm92coAPnTSF4X9CLEd9bpqiOedHX5hum8URgWZApHoo131Ne2lG0YwGqpID8x3rtCv0YL2V0x9+Afd5MNCgL9sJlzrdNnf2WWBHd+OloN3+tWmahY/rnZnoQPSXZhQGIuJGC7NqrRV2jxQW5r3gnzxY9pInK3SHEWWfbEq5C2TTnCY5UrFTMxC0ChfK93omOTDook9wP6CSNVKuxQu9wLwXx3vcQNlHhpzQG9oUPHJp9BYOBpLbZ7SY6TkUyB/wheRw7KOLw24zJGa01RvdB5lO7wHTPGWSbCI54nQGDAj+KuvJ23d174TYZJqMaRNwVt/VFDoMTE2gSfcCPDGaagOKj5Venr7ANKN1qgzZQOpCaDU0A2911eSt+2vjYYMJ8lqO7fjMZdBhuDeCi6KNYAYXPZUm90CspqdunCJ4G68Em65QFvZVRyZvWzVnMhg2lxsENAm1qOdKAgNmn41SHmTZJ3EMdlyEpP6u4jMtsa6qcJqeXaYAEn3Ciu2bQy2Hf2+aszPFlN2UlkK3Tgb/TFEeXJWsHdgiElTpZ3L4AQCo/vutY3S2mCURXQJqw3cFkw77mB+YbCUyOa0qE7yBIpTH6mqkAdh285LSYFP+SsKf/3xorwvO9iLgh44rZniuF+lv6mYtNCM76QmnfVUH/jl08tiXgRBgbg9YTdrJBH8R7vmv10iKzdaixEOPiC38Ur3yN6NXYj+2b7np9On5YTGTx70eWMitwamom0jtE9nsvtQTCdFsK+8NHUKl8Ftplb8oelzu2PAUB21HBHsCbgCPUzVNcywdt5ojaWb7ewC+d19G0UK5zJaSN0O/1UV4ZQEB7gbbDGW82y0Rg34BHPBgAY8yCLKzvbYY0UwoOnz7leU5RiPnxKaBpIF+ACL5U8yhr0CkGXcj6cjTaQYV/8z68vitcCfOZjoJopVGrP3aRHoGnkkDt2HgLdANNlx9lFLoK0xVpbdjuzEaRZt7AldeHruphDZutlJID01kU3t1ieUo7I7p0rZfzBDTZRUEvBEZ9NWNKsJouya86LqyEg92bDqwBaYOyKzZSBw59FAt7X9JK0dfL0zW9gq6ML3gTOqhqGJf215uumFoqx+w6BZicf9l7HIgu2BK3q56caeFEtDeZ0Xl7rZZ8NL2HJyXHht7+icp2FWWqELQ7lmYold8iXhnE5cDV1hsiJh9lNM6Jnvw6fHowTZTsXuwS2jg0mJPpm96cl1dU1T45mfnmTnRKZZvP0Bpy2H1WUPLNrK10PCBZKhROACEf/J50JWQAFBgmAEhwA4kDOYiCrSI37hw0vBpJZR0jI223PAsfZKMFDWeJakATZTqy0/l+IgiNwSJLoQxE66wQzWADdrR4kUoIbP1fF6uc1kiCN/ANUC9Qj96rgr4VIEvDDY=",
        "16-true-false-false-true": "KLUv/WAACHUnAJpSsBFHkF4RAAhAESBVgKlArimLVKQEvFSAto8zc1UUyQtm2AkzVbhFZ7aGPFluNKzkALhEiuWU1C4y2CbAboJt85Tf+fv//7/33gcFAREB/gB+VTQ7aGf+sNK8zpMQN4UV+u4AcyVtkgMIfoNR0Ik8W9dkZx7xmw+4NzIVcwlDsoFuN5uk/Yki8zNiDy97Vm1nv1zH89YgR8XHAvr5kY3WNNRc86D2QAqgXhU0dk9n3Cl9+RRYw8lcg7YwX67Y9AFEfAk5Hy+a5dYxy4wvGqf8O4pOb7DD7ZPiyhPM8rDdCx9pCtqePrleHDijr8o9PoSmPSPJjMkYpW+jV7rUzm0eanNpbzsoj9ZOOI5121JXzpgFfwGKc2AJaxke87VzwvTQl4EjHUp2W2fWTN56a712To2W5M8UhOOTqevIk6sl763WzmFxAr2CsuY//OrU4nyrvbVWWwMtwJrVyeL3VeuzWptspmxnqZkzKz6HEgY+tSVsHlEnlzFslb7annPV3Ei1zGitBNjc94liPT0ho0elpWzT2K13jBYR7zqgPEEFYO+Es0yi+MpB+ppl5yVcyNqoSOaX7BLB2NcBqR7TsKLH4YBcYTDr5UiHf4HCgCOYAuqenyyTJy4j/C1Icr6lFWuiAGN+xY6c2M/FyOLoAxKNgUi5vuwWt/BcGJbcqcmnc7xYJk17Jeir3LC5hwloDw2h1hLtqH/LiuIvBFqNf4xyPdFKBUTVj2AgwItIur7hYHkkh/z8kxI6niHq7CAQzucZTOHma1ZL/EzS0JdnKNfy5cRK6rWYilwJmGsb7ZXH8dYu3S+5mgUiZlRdZPry68YMmPixKMrtLtg1zVmGNwDIv7Q7XUfDjZ4231tzXP5K7vIsVKqF5I+JDrV+9LVb268blWELu/SJO6bzxHC/SlvtbMpLQbl8Q/nUQbzLpy1P34XHuKJbWa+dzDSn10Kgwf4oJf123j5HW+uLyTcpQzgWdmqh22PNW4S/eYBXdNfFEeYAdj7ROfoOadu8NccZhTwS3MEpXAL9sziylDX4iw69ljxNAKM5ZqPK8gGM2GnXdmnrrI3d8UHslVtVYvuqLZu1jifUW3LIZ+BbJ9kzw+p9uuQH3es6th7ItsrSVH8fXKycCsawf5pquZSN197R6e0V8he2FnN0Zqx8mqSFkyCg2grg5Rrj8YToI3TxOFFV2jlIZvyyJQ37NwMXr00mugAvQI6ZMJvD4uRhOEr4OOFAW6EuV7S0NnoAn0rr5gCeYD3rjRmfltyqbxlQ8Yq01Uq4YYaVqI3IkX+ZyHIsVWz7y+V6kraLy/dTEGgulPRqWQ/OtxwhwHnb1MRjADk0kSbMsPF1ra3J+PEnFgbHxaSuu1uuJqniwu6hnmb+E5qd7pAWt5qvwyK+gnfVAWTBjOKcZePNKQl+j5C63nbyjLQkpHLfA1Lv+cqO5ZvveJHMfAX64SdsEXqIBp2yKhhfFqn8ChF1pdHybBzvrVpLO88URJ3HQzYaw7X+xHyXHA4PbqgBUCMIgiBoDtFssJdAAXAAiAIpBDMByEQa/fjfCGRTLHlEx6CT8yQXgVFgJx0cYWisgmR5ARSE7mhSRll9uEsePTlvDCgrH7NcESVZBmGujE02vkSbV/jlGJJb75AegQweGgnBweGuLTogdX6U0s4FKlTNRs8a4KkmuleE",
        "16-true-false-true-false": "KLUv/WAACIUVAGbnmUuQFhYACEw3gRGYL+HdkHENbFwVxuO3jDeetRN64aWGNnOy+/WMtJmkWG2pennP2qh+xTKMKzLNjJwTR4CDNckeompy///v/f29/wGEAIgAiADaZ+DCtzE8jmlEnqx2lpBTDxWND+S5ODszejLZPUNgutfT9Gxvx/HsFUJEtUP8NPWDG53/tbQ4bcVOJSW7yEyhd8Sln7nkeLriHwieO2psoINmhk+D0zlNlaVjTaEjO2fACQ0AiPRrbuipzM05xRiP8Tg+bQ9BpmawE/6M607LasZpitM+tJCpw994fDy/tozTJTa+tlc0Sh85gf4Gx+etKyWGZTOxxDRwwtTbhkjPbpIVXbtLgwVdFLR8myCMt+0MQ4VV2UBQHDpAM8PXhEfPbQ0fGUFil3Ba0kQHki+k6TnLNnFJ2UsMM7RMgqh3f0bH7JvTIlARW8uIgpZAAPlBH89Z2oqVrp7spNKLWWzMLlJruojzt/yPyxw3hQqPDUMsqp2omq+jDLp7A2Flt509aHqn6up1y6WruChNcuywGFW6glTQ5yB/7trYjLMVFNyGUANr4tSHz/koXb3dnBiRscG+OGgmJwVPNNJ4W4MmYbdQiyD6Bgr6uGPSVVtuAsTFVrH11ElIzMfRkfH2pW0YkveCrukYCwfK/eTz00qg/0tu9VWWqj1I9o4aFPrJS3oBL9Hf7GKvAsfdNPTpJEzteTXVVzXLr8jW8WJCS92M3jjD8RenXEPiXorhaaSu/R2LXZb9Sm7IvvFq6agZ0Rezjb9putUL7iPX6WO7vovsXYbTtAoGsmkIwdJQ0QjP81PjLq7FAS+gIUwBEf7RpQPgkQA5Wn3IeJK7fhwABAkADpdKB5sm2ZBHm4G3mjwoY1MJ9udgaG6OAYCS3+wgICTQbM3YOdhvKmA0CCI=",
        "16-true-false-true-true": "KLUv/WAACN0TAGZmikjQ8ggA6KeffOjDN/pj0Qms8WQHHGhue34cG9NMBkTVvAew2x1iB3ixJL8Ry7DkQIYaXwsSOCU35bCAK8U2Jf+k/ZS///fe9x5yAHwAfACsXAn/aAyaxZO6E4V0430Ems1XxtouFFinFNE5vVgzcvrKaQ5tdaWJGcv31BFHUbF6/L46ZbUYr4IR+Vx1M0gCkhh1v0A18xwodmvSKnmfYK+lD1lDPsOZXipSlz8pl/kJRHj7HBDmuJlqFs8ql+Xu8gb7sgtNnroR6mnCUjdUrYyhnt/AQ8BlXEhaNhMr/XQegDys58JDA0AtRVDqgimmnoIXmlnxlxytY69UpVTKZdxPj3fhKDkqxadlSK7ux0s2N2+BRee8kljDWmGl00RHx4+8FA4C6DWPuLo0lJu0k/mfG853sVe/VKjay40Pyz7u9tczlUfWDh5Ff6IFj+9gSOkSnquCqxgf8m1N7CyiEU1fYCqzVnJljhka3lEg8AQ+ua6ljPVTTcnMw8FPomJ9BVTUtKVAXVFkGyuC3qjDAb/ZufUIrlW/cO6Y+GkinFz1gEPPnEvdFNPwCf+hAozX0NiaVrKqH0rlKPsE4SX+jvW5LJQdUt5NvXgYYAb/mTUtQI5wAzF8lZB6yMeNkluDUKVnMYNcgoxpHM++1QHBH0CnvyQ3yDv+4KNPYgreW16fbKyidnHk9wGkdBevTeVtyV3Juz3WH6lGzx2EaGkTGlgFW1SyrOH5JwEwoCFIIjwiJAJJZOoB4JEAOFp9gM9ZQAM5Bof3COwAGEIxYIOhHW8zQ6y/8jYaHVg3CmbdVEchAba+QWwjjt1cyicKKB342A/QbyohN4gi",
        "16-true-true-false-false": "KLUv/WAACKUqAOpRaBM7AOASAPxVVfg7vP/h/XshMQyh5odQAPQtCANXKWhwyRFpiSzxBm6k2cpWkgcS44KDCIuw6N492aNq5A4pASYBJAFHRLgE+jpCJbvre+cLsLbaKHbGeQLlFWkAbrazMceqRunpNFoIDOEvMWzbduAIrs1SoOXYSMiUPy8nmGRLQKtzqpVWF01lJ/NNpJNPbOFig8c++NUUlJ5KB1258ZGD31235vWsNYETcZLPh2Mg2V5G5wiosrpIKlsuSj4QvxXbRFiYW6GctDQa6AMfMjBt05ltHVtN0vG0iGloJM+zpXDc3Q9ynhSF1URseED+IR2KXSJDB7diatJSKLT5B9LFP7Io23IhtBw7VUDHUqIdP+r8F6/I3n7BOZLTVQOIppFh5A1N9G0SEzZ4VemBlj4P9VHcf6RPbMeBWfn1SYCOo04cgnJezW1xYyuEncCSlm5CY6ez6Tx0Zm/xC8nwttoWg1dRHWjp0dPZZAZUFWDsPyoQ3i0Apeei6FudfYsE1x0Wy87kXPqpLwGd+Ucmhntu7+vYrnWsa/KVqljsPgRivhV90rOTSTko7FdQPu0OfX/+wOv1k2fMH4Es3HJ3a37lWul4njqdHA5FvoDKFJvPD8y3uJq0rKGSfLoeRaTeX3l+vrTV1c95T5wv71hEx4abS/OrtqrjrssjXynpt/f0vpzbZYqkY30/x8qtoY7PHWy7edRs+cZEHPstPMK1sFV6KmfxMH6TR72tZ5fBudwlLc9PJJYEfm8I5faC0/MG2S19JM/MO2KwPKOhje0GNvOsLCo9jaVNb4Q8JaPdzpO74FutkpblRjOFHg+RybbQlucMtLhNOlmo/GKOwN22JsKxrqSc0jSHzyQxbt+Fu1x7ZRBb6oyEP6tWradTL441HocKtW32getTUQeKvIV63gmd49bLIOdcJqyWUSQJ8xxaEO6mMTX3KSs9S7cgwngbeWa77AvrUk5IOholYlbNsPOUJhp33gQ43yo9+YZ0eQx9g7sBGJpzQVXpOZrlhoqvEQaxySxYPWppgIZCATSpfHN+UgSRjcd98y31quUjO0It3zUnuJMwnDkXE5WeodKmlRV7H4jWYY9xTTkUg1lDjwx937ykl+K+q7q5FilLy0Wx8w2wynu/NbaWUOZepSk9P6fEzT0g2IUNIovJnw5ANdSoScirzSu5CrLrFrB5NsbSsZMJ1pPy1zEZe2vJ3EuV0vNRlBDgf+H1LdZEdScBrqFEmiloVvNJKn9suj+wZ7mudKzR1P4Dh35c4vmwpJHte3GOoIu1rPP4iI5/+1vHwa1bJqicmuxDEFK5B4T7nAvb1bPcAw+dP/HIuLt3b57EvWqieY1l4x8u7u0ScBrcKrukpTKbGOpvfTTZRCf23Ju1ped41gEnzpcoMmRv5dwcSaulAcgxGjOKb4h4t9favLyq5eC5lsXQW3NM7j8Sed694jpvpHHzaYmJ+xpmcwLXLN2Uz3BB/EIec1vtS8GrsBpoaXxUBkXQN9FYsv3O8Lxb3ep5SiPMmjczBLKxwGAPkIWldUxmSuHvEAxvtDQJTmW1QEenHpRcvgEXkbtvzM63prRalsbAgubJBg93de3rsfXKGYZy8HMAgveIMi6nqqLqqNTIa7HP/9/j5gujcy5UVstRmcWXebHAHgFkqEFA4RegsRuQSQEFYAAKABAE1sSRguhp5AxL2o4Yk3KqBNEr8bFu7fBXOg05HzPYbavXq0JXHWhYe/LDHIEbx2wSCZELZDCh60oryNG5U9kLvQUY9aNx/O3TLCv44HVI0Y64Kl72PkOAXrSxTx2++gHn42cW",
        "16-true-true-false-true": "KLUv/WAACF0rALpW/BNCUOhNAKvona/3DkB0W0Dw/RcuYQllBTSoXTA4iYIj4QMi4ICPWKB1UmN02SwLnMAJiZBhILVH7PpNO6WUUqbInX4KLAExASgB/r5vSwptA3RXdNQZiYepmJ62cH5jA8fe0aZBUzjgfCrjkrPsIikTNhYXTQ0XwemXVq+/LuqhB6AdJiKKfhoL8a7U0jP7pigbOhn7hoULWsJX849NRWfXXz4kxMGuIrelQZAtvfLY+tumOa/Z8dnONSa66fnhWyel51WNm4t9Z4amIWwtf6oIwFmV0J2CHYUNqd2e+FpQrLssaiEOz+6CcEQvdXl4dknLs/rmUZjbMQqcaQdWWS81HPr6y4DmDOwmaQI0mxPps5hUd9eMtjZnbyEQoolIDa8CSDr6y2QSxO26JZkug8J6YxDJ157vkZ82505CZtQclMFHFn3u/tA050dnZm92coAPnTSF4X9CLEd9bpqiOedHX5hum8URgWZApHoo131Ne2lG0YwGqpID8x3rtCv0YL2V0x9+Afd5MNCgL9sJlzrdNnf2WWBHd+OloN3+tWmahY/rnZnoQPSXZhQGIuJGC7NqrRV2jxQW5r3gnzxY9pInK3SHEWWfbEq5C2TTnCY5UrFTMxC0ChfK93omOTDook9wP6CSNVKuxQu9wLwXx3vcQNlHhpzQG9oUPHJp9BYOBpLbZ7SY6TkUyB/wheRw7KOLw24zJGa01RvdB5lO7wHTPGWSbCI54nQGDAj+KuvJ23d174TYZJqMaRNwVt/VFDoMTE2gSfcCPDGaagOKj5Venr7ANKN1qgzZQOpCaDU0A2911eSt+2vjYYMJ8lqO7fjMZdBhuDeCi6KNYAYXPZUm90CspqdunCJ4G68Em65QFvZVRyZvWzVnMhg2lxsENAm1qOdKAgNmn41SHmTZJ3EMdlyEpP6u4jMtsa6qcJqeXaYAEn3Ciu2bQy2Hf2+aszPFlN2UlkK3Tgb/TFEeXJWsHdgiElTpZ3L4AQCo/vutY3S2mCURXQJqw3cFkw77mB+YbCUyOa0qE7yBIpTH6mqkAdh285LSYFP+SsKf/3xorwvO9iLgh44rZniuF+lv6mYtNCM76QmnfVUH/jl08tiXgRBgbg9YTdrJBH8R7vmv10iKzdaixEOPiC38Ur3yN6NXYj+2b7np9On5YTGTx70eWMitwamom0jtE9nsvtQTCdFsK+8NHUKl8Ftplb8oelzu2PAUB21HBHsCbgCPUzVNcywdt5ojaWb7ewC+d19G0UK5zJaSN0O/1UV4ZQEB7gbbDGW82y0Rg34BHPBgAY8yCLKzvbYY0UwoOnz7leU5RiPnxKaBpIF+ACL5U8yhr0CkGXcj6cjTaQYV/8z68vitcCfOZjoJopVGrP3aRHoGnkkDt2HgLdANNlx9lFLoK0xVpbdjuzEaRZt7AldeHruphDZutlJID01kU3t1ieUo7I7p0rZfzBDTZRUEvBEZ9NWNKsJouya86LqyEg92bDqwBaYOyKzZSBw59FAt7X9JK0dfL0zW9gq6ML3gTOqhqGJf215uumFoqx+w6BZicf9l7HIgu2BK3q56caeFEtDeZ0Xl7rZZ8NL2HJyXHht7+icp2FWWqELQ7lmYold8iXhnE5cDV1hsiJh9lNM6Jnvw6fHowTZTsXuwS2jg0mJPpm96cl1dU1T45mfnmTnRKZZvP0Bpy2H1WUPLNrK10PCBZKhROACEf/J50JWQAFBgmAEhwA4kDOYiCrSI37hw0vBpJZR0jI223PAsfZKMFDWeJakATZTqy0/l+IgiNwSJLoQxE66wQzWADdrR4kUoIbP1fF6uc1kiCN/ANUC9Qj96rgr4VIEvDDY=",
        "16-true-true-true-false": "KLUv/WAACCUVAFQlAAECCAcLECIcLkBLOmOAeFqdwKp72/8CAQICDQkBEDUjFEBuRzeAqm1jwOmUlv8ACAsQJCEvQE5EZYB9aJ/Ar43eCgMQNicWQHBPOoCteGfA7KKaAQkJCxAmJTBAUUxmgIF0ocC0nOEEEDcqGEByVj2AsIJrwPCvnwoLECcpMUBTU2iAhH6kwLmq4w4LBRA4LRpAdFxAgLKLbsDzu6MLDBApLDJAVllpgIiHpsC+tuYAAg4MBRA5MBxAdWFDgLWUcsD2xqcBCgwMECovM0BZX2uAjJCowMLB6AINBhA6Mx5Ad2dFgLebdcD50KsCKzIzQFtkbICPmKrAx8zrATs1H0B5bEiAuqN4wP3argsNDBAtNDRAXmltgJOfrMDL1u4ADw4HEDw4IEB6cEqAvKl7wBTjsg4MEC43NUBgbm+AlqauwM/f8D06IkB8dU2Av7B+wDHrtg0QLzk2QGJzcICZrbDA0+jyDwgQPTwjQH55T4AQtoHARfO5AgIMDw0QMDs2QGR3coCdtLHA1/D1Pj4kQH99UYAovITAU/u8MT03QGd7c4CfurPA2/j3EAgQP0AlQA4NU4A2G4fAXzDAEA0QMj84QGl/dICiv7XA3w/6ABAECRBAEidAHCZVgEA+icBpWMMAAg0QMw04QGsedYClMrfA4kr8AQYJEAkZKEAlNFeASVKMwHNxxgAFDhA0FjlAbS93gKhKucDmZ/4HCRAPHylALD9ZgFFhj8B7hMkHDhA2HDpAbzt4gKtbu8DqfBwBAwkJEBMjKkAxSFqAV26RwIOVzP8AL6BBTOEfRDrHsEdBAjmyMhiazEjJGFw+gbYWOAl1AwCDZlqOUZ6hWcoiav4GYXaNxYwDIYM32fRovJmjb7478EmTeezDimw1oKKLFQE=",
        "16-true-true-true-true": "KLUv/WAACIUVAGbnmUuQFhYACEw3gRGYL+HdkHENbFwVxuO3jDeetRN64aWGNnOy+/WMtJmkWG2pennP2qh+xTKMKzLNjJwTR4CDNckeompy///v/f29/wGEAIgAiADaZ+DCtzE8jmlEnqx2lpBTDxWND+S5ODszejLZPUNgutfT9Gxvx/HsFUJEtUP8NPWDG53/tbQ4bcVOJSW7yEyhd8Sln7nkeLriHwieO2psoINmhk+D0zlNlaVjTaEjO2fACQ0AiPRrbuipzM05xRiP8Tg+bQ9BpmawE/6M607LasZpitM+tJCpw994fDy/tozTJTa+tlc0Sh85gf4Gx+etKyWGZTOxxDRwwtTbhkjPbpIVXbtLgwVdFLR8myCMt+0MQ4VV2UBQHDpAM8PXhEfPbQ0fGUFil3Ba0kQHki+k6TnLNnFJ2UsMM7RMgqh3f0bH7JvTIlARW8uIgpZAAPlBH89Z2oqVrp7spNKLWWzMLlJruojzt/yPyxw3hQqPDUMsqp2omq+jDLp7A2Flt509aHqn6up1y6WruChNcuywGFW6glTQ5yB/7trYjLMVFNyGUANr4tSHz/koXb3dnBiRscG+OGgmJwVPNNJ4W4MmYbdQiyD6Bgr6uGPSVVtuAsTFVrH11ElIzMfRkfH2pW0YkveCrukYCwfK/eTz00qg/0tu9VWWqj1I9o4aFPrJS3oBL9Hf7GKvAsfdNPTpJEzteTXVVzXLr8jW8WJCS92M3jjD8RenXEPiXorhaaSu/R2LXZb9Sm7IvvFq6agZ0Rezjb9putUL7iPX6WO7vovsXYbTtAoGsmkIwdJQ0QjP81PjLq7FAS+gIUwBEf7RpQPgkQA5Wn3IeJK7fhwABAkADpdKB5sm2ZBHm4G3mjwoY1MJ9udgaG6OAYCS3+wgICTQbM3YOdhvKmA0CCI=",
        "8-false-false-false-false": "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",
        "8-false-false-false-true": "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",
        "8-false-false-true-false": "KLUv/WAACKUdAEY/5CQQgB/8////7//5ft/n+3yfn5OIQAEASgFQiodH2yR4HGmugjXVANoA3gCcYmbLtLKX5ZKlKIF8FGnjPY4sRrMoYiuIpxsp1PzGoOMoAAVH9bPbcm9tQjyx5+omTMYhCo/x97RE3ykYFvnJQ+4EAm238zf7GD7Wo+SBLsSO8hlzh5eI45t0A9ySbGYDaqjwG1rVYWUK5vqqTKbHu4Q73Zvobg8gR3uct9i9tJnuRC1zH2mNwzALHBZD3Z9iajd+hc3XhfXaFtRdWUk/v7n1Hra2e1UG3BGc1f5DJjubsdW1gH2uxGtyXC7DabX2ZsV6W/OqbMQqru+mqEaLalrrqSiPu+8nJM5tumS20APLU7lNRsohZD42cJyGhouvxCDxERio42jBeYoVkKei8PClLN6FJNqmi72geOPOeTXUnEFGl7dqo9zAxZGLaHl8J4WMycyiWEoJ14eIEJ3G64dNtCZequr3JAi5A0vRhhP1KlQBZ7oTYy4zcWWsEUxWABvkIdcby1lt8RfUET8xBfGP0c1rQR+P7RwcVPNux0u2+yrHZpPMCmRNM1wql8VOoWxFamSl0B0Deca4zeaJt2C2zvsh9NzJyllAIt7a2PemYtyJh2fjEXadJmjVF4CiAZyGDDLw30C77ZnzFx4zP6ij5QNyntznDZHVsNExljQwRmLGxDnGqK4CjOeqXSTH3FK4IRa9zjlKL8IhWq9NnjWoYTPXmS9DkZlygTBJxuPFx2V+aTwli4qJWHm9xhTSZaFcbvpkcUomHRZUMocpxmjDLz/XcZGzmZYyT7iS5QVUnEwUZchzenMMpsmLe3lLrIskddsinYsYEnkoEMIffeTtt8ONUsrQgr54jnOy5rElXoaQRMpLRpAcRKTHboLM+PdHipfwCPEO3NFb4LDc9VZxzhl/K9pyOO9FWj+TaPt6VC3CkWlPdzBDegMGocHE6kz1heakrt/f8n1NVpGzSMg9CQTbdVDNvkKK9VUo0DMZUL6CUdjTa2pGLqb3tAashrXnCldujqoKs9FUlfNE8W7mSXcqC27fTUD7rVLsswdMPzWQeWVR46rV1ZkPGHzo4Gi7BkGfOdE5q+nMTktbFpDUO52j3cMUwN13QO1AhmSPIbT6iJ/PRflMDpnH8JRJ6koESw8iCVjOSM8XCLT5igjMTACoLASk5Dd9fsxFT42Z3FkxDzqwu4hTegg3mHeuYXwRTRCoEP5/vwHQ1wwQ/v9nBHr/DQFH/+//f////9OPRwHIMg==",
        "8-false-false-true-true": "KLUv/WAACIUcADb/2kWglBYArxHjCf0awXs0fpycZ+EXOGkDXo21tUaOmqUhwSCq5DgMVgHrpYEU50GMBBCHBW0URCg1ssheMHJik91k7///9z/DAM0A0gDLHBYPoyDu1VSYhSr4yhy4SAyBZTifBtEkGgJL9DJmzFYpzIuWyGuUw1eSv02Ou4ElbPJlbqGL3LyWB68raV+Vr4GgVN3iJOkNyZ4ZIKGHmTSXMp4cVDQ+MwyeQsK7KGz3BU2WHwYq4dYh3VaPZKclWu8oOo2CODSGYXQ2IcxdQZWbgMd5fsNhfL5PerqHvPXeTk0vEuP2Dd9uSdBWg16nQKpt/JAm4eOZQo9mNF7LWjvlSbriUV3wZssbybYLWfXdegPC59svGeyY6ObiXgIRs2kXvmcMNnLA7BliXIcAizpCV9FmWzlfZT03slrZhio5SxTxoxPQWRbk5BiNSQycmOe14ZUrwldr7SBXBnZRZTUHqaUbPP0sxgTgKSWXhY6W0wQoWUVIuPGnx4Kl4+OAFgenQqyDsrDatOB0qWweSFunKII6w1CA24Bw9up57qTDvCeKPMZm+BL6ezizU0masdHIxD8iDbdBEFZ91E53wL6BM+ASN0rDAfA5jQY6gWdzJZjlOE7jLs3gyZXeQmYbMlJ+0vVnekc5nVikxz4hMGZ/kPjyyPCRHA6mYQPBImZ0LQHG1GctjsZSsfPRiZlvSrDcIkKp00PdqeOuvDFkEho25sVI8eqiw3fFhIWgYPvFnNgdRmDtAATTYx2CptJg81AG51ALKTMpmNywuLekSD+a4HGQxIt3IUa8esDw3dDgHnFnq7hQ4Dg4qd0kGP31QOenBjL7KFj5yZZ8qUaEckhnygnZiKHGvwoobidwWIUg4dRBgnEsCHuu7eoKawJWQwN6y6zmJTLnOWEoO79KThYI6VFE30BD3TLC9ZTgvQhM9/1+3PpkrPbmnid3jd2DR+jSntB+jaCtOotNGmntObpCmXy8d3rsLzx15e4+1BWZp8Mx2674sh8ewsINY3Xbw0r2m6o1mep01R2a6EaHXhikVneUXW+yd+SaHlx9vFNjvKolvmrcPu7bKy7actdrBSnVYCnSUCnPP0Zofg5pIVLZoao6895LLpGB98a6q2I19XCaUjjHkbZNEBnbQpCs13w0zbVDaAE4btap8bIzEKgQ/n+/AdDXDBD+/2cE9vpnAUf//7//7/9/J/6RKABZBg==",
        "8-false-true-false-false": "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",
        "8-false-true-false-true": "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",
        "8-false-true-true-false": "KLUv/WAACOUcAEY/3kSgVB5/JQCGCJABiSyWwEQAYkAPHondKRpSp16Hyg2cwRnEW5qVT41kBxfGjgIVmjWC9+iXUmBfprXi7DgWjpc0nsL0AdAAygDGAEC43lHSukYnHUPu6gM4qsduUHvZiqy1Y2kso91URbeNOYhmCpqto8FYh8/NPbMPq6jR4tMjew4P6iFqR2YpWk5gSOqvUPEtjuDVn97OWe5kT23iDBwLkckYt4NzjhcjlrV42cSKCD1AWqugRfdwozkEG8oD0HgaTCZ8i+d3lo7SVjm3kThDC1PMDnKj883GxDhoYoYhwsI0MgpIlsWYbgLG8xcXyxewQE6iwunuCeDYEkGO1iC9nKn9BIJ2MEb2DmbFO15mvuGi4RYtEAbBohI+nh/kBJunuZ2E1XWXZdYIqpyPURmZm4z6OjUcC8m0ESggG49HDzEWrXPy2WjIsw0hChtV2D9K7i6mthaBrF4hCmuVJ+Zhxqm3ReNVIpGdRXwnm35MDPL4BwwaiYnGQ78Wy/DVGB3BtlHcvoJ4PWYoPYLwahQiVHuBUGuZhk9/TDd9u5E9Hwt5Rfd2N77pdgbKnXgHJzMU5C5jSPabJeobhGDNoMe8hDd1d1ccmxQ8+qP3Eik31NGOgzegd7YZ86ix2EcHzTlEG4ACOXwBJnxkYmChS44x5t0mrOsMX+wJvNP/es7tVn3lIod2Ea/aAj9qeQO3cCdhja5daTwvg21gKdO6Yr/gdp/x0m5ha70AF/SwLau7ssmt2ONPraaVViE7UXX/prZzUqGJoj1JXCvXtCTPst5xsF1/uGKXYM06percO61amxX1NEq8CR2y1BHeRZy4e1c69mH1cxAzRq6KMhE17BlZ3E9It+YArd4AC7rJ0+qvq+TZpnEps2nm0jeUEd1ElLaBJIW2SdX4JyonJA95bPbpdBiXw7IQDoJlKU4ucfNdg43XCmiyL4I6V+bIWA/LoRykrtJQ/IghONBCbyUKuaYSIebVuNxjxsE0EAPWiRl7BMzXLS9cr7hoLdYSvYuluVWC8ueDp5UMhBcT/F4yoHRO5QbcALNSBgrXLhx4VsFkFhO+y0DwekID7AIUTP8eeM5VYDl1APIrFKenToAPSYLsG0P6SKy25ADDuQUNLkIgYBorYqMg0B0mRbsDANZPSqJ/3Twrplwadpz5FR4F9rvpK2ket8c2rxCoEP5/vwHQ1wwQ/v9nBHr/DQFH/+//f////9OPRwHIMg==",
        "8-false-true-true-true": "KLUv/WAACN0cAEb/3UOgVB6C35JsK66rCuy0aEvpqMCqwKpHClsQmIomknqiqTMAiONoM1FuQkL54HIEnVc88HlDggv9qBc2b+AOzfsWC+Z10ADKAMYAQLjeUdK6RicdQ+7qAziqx25Qe9mKrLVjaSyj3VRFt405iGYKmq2jwViHz809sw+rqNHi0yN7Dg/qIWpHZilaTmBI6q9Q8S2O4NWf3s5Z7mRPbeIMHAuRyRi3g3OOFyOWtXjZxIoIPUBaq6BF93CjOQQbygPQeBpMJnyL53eWjtJWObeROEMLU8wOcqPzzcbEOGhihiHCwjQyCkiWxZhuAsbzFxfLF7BATqLC6e4J4NgSQY7WIL2cqf0EgnYwRvYOZsU7Xma+4aLhFi0QBsGiEj6eH+QEm6e5nYTVdZdl1giqnI9RGZmbjPo6NRwLybQRKCAbj0cPMRatc/LZaMizDSEKG1XYP0ruLqa2FoGsXiEKa5Un5mHGqbdF41UikZ1FfCebfkwM8vgHDBqJicZDvxbL8NUYHcG2Udy+gng9Zig9gvBqFCJUe4FQa5mGT39MN327kT0fC3lF93Y3vul2BsqdeAcnMxTkLmNI9psl6huEYM2gx7yEN3V3VxybFDz6o/cSKTfU0Y6DN6B3thnzqLHYRwfNOUQbgAI5fAEmfGRiYKFLjjHm3Sas6wxf7Am80/96zu1WfeUih3YRr9oCP2p5A7dwJ2GNrl1pPC+DbWAp07piv+B2n/HSbmFrvQAX9LAtq7uyya3Y40+tppVWITtRdf+mtnNSoYmiPUlcK9e0JM+y3nGwXX+4YpdgzTql6tw7rVqbFfU0SrwJHbLUEd5FnLh7Vzr2YfVzEDNGrooyETXsGVncT0i35gCt3gALusnT6q+r5NmmcSmzaebSN5QR3USUtoEkhbZJ1fgnKickD3ls9ul0GJfDshAOgmUpTi5x812DjdcKaLIvgjpX5shYD8uhHKSu0lD8iCE40EJvJQq5phIh5tW43GPGwTQQA9aJGXsEzNctL1yvuGgt1hK9i6W5VYLy54OnlQyEFxP8XjKgdE7lBtwAs1IGCtcuHHhWwWQWE77LQPB6QgPsAhRM/x54zlVgOXUA8isUp6dOgA9JguwbQ/pIrLbkAMO5BQ0uQiBgGitioyDQHSZFuwMA1k9Kon/dPCumXBp2nPkVHgX2u+kraR63xzavEKgQ/n+/AdDXDBD+/2cEev8NAUf/7/9/////049HAcgy",
        "8-true-false-false-false": "KLUv/WAACIUrAPpWBBRCQOZRADGeUmEU/R1s//v3ZoHrEYrDpZJ8X6FikZ8MO7tDST6zYld2I3pgbzWJLTSslBidogTDaaiTyJSSdkr2Tj8FLQEzASgBQYfhNyODNtiJKBppFuLhAleuunFmQ6PGvuGWQaMdgL4SWXQgEJFehB2lxVPHQRDwVEvY4VdN2XL42VxxevqIAO5fAlWegbCapkFxt/EqWNBn0Oc/GZkc2K65EBAG28kIp/YwVnxn0vXXzVnNTs/OwoBEG73e3j06Pbdn3lpsGWUS9AOqqk8yLXnLBoqBYC9pM6A5RJdeqqn1F5hSCHFnWz0YogFctX1blPLMwmPQTOwXXw50g6XUE0hK8nbNfei+NhK0J71BC+mbRtZfNp+pydnOsDxNjFp7dqnp6Zq9iInYdlRjuqyJ+cghkre+396eDVmbyFiT1jAl/Cjiz981VXPea1DWZkdh8dBJTmm/OtPT36uqac55L4tVh70iKaYXEAt80+veqj41p2lOA7pFjPVbK5MHM4zVuNFUWDt1/qTol/v8DyAsW0kVO+1mwuyltpL+Colx3VZbNK3CV/VaecmD6erCkNI+07LqZgq7P+rqct+Qz50o24gSFZoNBNlHYRHwNwhUs3q06MQmA8aBRtFi6rO+lDwertAT3GZOUs2UY/GuxeW+oDDPmiVbSN6cXnNT8MwqpLtx7GfEBjOFTNPNMR8LiuSx8GciDrvJhoDRyw4ofmgFdV+sqjm986XIzrMhQqulhb2B5gB34ba142F3QYJAl/iw/OfTPQ6qcmX2dgIdW7Ryje6FU1muwkE6TvL2Dzs4fSFC9KGgBLj7qmnYdpYfYHpEW/KtqIQOx74PVRDtsDsr2mmC3MfMp6tvnCA79g4SbpoCWdcXeArgQJfNjLhc2FXwtnSIC8ivagbRsk+bnHzYApGASLBBOGBqsCviBygCfWVdCXi2Fy8iem654Z9JUx7/YDXn55zeLqLR6TZLwUcDIH3IDkkD2x7ClLqLifRFJdbXNatp/oXN2VqceVpuwNpfCZse+5xtRvbSghF6nRJ7MOIAF65tHpnWdsNC6i2n4QPwn6+/dK/Kzb6S7KFFENXe6mU6rL6ZCSHIPuKK06oy+l5IAlz4yz2gVJsNKoDOKsJPjFX/+VwRMs2eQsShPwQrPBUL5XBOlVEeWyjlpvXR67uERhf6WBxLAxuDcUk/j4C/BMz+Uw8Ny+wnLp6GW9HeqS4dTl3klI39Ite0nRL0udyiB9VVVfGITtuC0HUV8PdKvqj/8lBN01RQoy9bT8ydfquD8FNfSn+HxiOMzSpdCHsV+tDZV1KC6OKchgdCm56FZODI7TshZdqsQ9Q7WSF5Gy+9tHtYI4zOaSneqwl1IaxGqPNmO4/40MQ4tWefTE+Dr/plw20XORLosgzLR065t7BTk3TDdVy0izO654LK8uAbVFUzNGp280cOrdRm4VcqA57GWqi0bRZ3UT024embmENvX98xL9EGyl3RdWQkfusJy4NuHttiZkPRwNNHFtD+F7V0h90qRdI2ihNcOkED5A9QBp11M4AZhPbPLYpe8SEe2nTlQWAstgTMfmIBQw8hnL1vqfThCwWHhD0Hh6XFEBz/SAB2Fph04s9OKTDRKaBxr2Ws8rgF+5FlI0W40PECs8/JpA/drFfXYMupOfV3Fd94dJ1tVSGHPVsMWRJtwvn2WExOj9ktGFL2kU2FfgNgqFEwIADCL04PsJdIAUBAHIIZwR0I5eSrP0jiCVjSx+RzfUDIhxHIAkywEww2+WxY7bzo/UR57ZKqgcCFFOhwm0ByZUND8wND5HBs8GWxhTQcLTJsuQSoHCmEb8BuWH178Jg6FUipAg2XNw==",
        "8-true-false-false-true": "KLUv/WAACLUmAPpQQBFGkJ5NAJgAQGZS0kbdABEBSAAgS4UlqUOJiQRBBUbFRSyIAmUkoNG2EsBaM0VzwDacaIjMvtDWFeZGCa7cb6IkaaeUUvr/+/0ACAH3AGMP4UYAWWn+thEfjbK68hRdBkklUv0cfEXOFFRr2km62aq9kQcxn4AU9q5W7yiy0BSZP5l8eKjDarozxESSoF4LwM6TarOeleO1dk2E2Qd5gvlVALB1MpBSICcwbxLd8NDHqmlMd9n+AND0FHyE3LdzWzaK19YzB3a+x9HoEIBsB+lY9iHS8jEgGA7KppqSQZfriKPH91f35r1Sp3fC8Fo6xmf+jZzoDnhq40p6xVoDkvIwGgq3ZjcVcTLOoq8qbU4kxvq0IP0Kk4N9DBvoC07aN5GvSLkyV8oz2ZInTRBex1+z/blMxVqZKf1aQe6+QUjzIQtrHWqvZa7MTDn2c0z9dO5Q6nf5ljGj4nUsqXKqEEYdtCS7olkpgWea8xN8O4nFW7ITm/pBUdjNEjEadHK6fIrRMuJr6GDgDCzw+na0c8XSxkF6L1lu7sXibN8vvOS5BIb+LQh7bIOKtklNl0vzCxIP3wJFlDfVrn+GzguSZHqfJUmPd3HF+kgJvKRJfU/4e2Bk8TKCV1ue0mWyVspaaFx4FBoKeNRPqH1w5gVHS7Hs/soNHt+iUHavZy9Z1h6Pr+fhmuKw7mqb810eyypdV+9VteRQA4DaZisvKDIRoYfidT3DFNm8nb0jyTPh5mlYTXxs2tD1p3dZfIL14Lt+Pnfi9TTPDHYtWKmcFz+/ROv0LKh9NOouWcsfiQeNGDgFImrWufe0GXg7T+BG+k1mG0ZWauPyWHZiOFfpoHth7pJ0hAnYeptD4JS2aynYec9a4Wa+Ek30nlhtMqR8UvkoMBS+QewusrhL8iiU9dX25HzmOko07ZWsfJ8Zem2sPVrKXySTdxKGcC0b1Tz6I4o8WF9PJmcYUBsAaVVJvtFonQZWvnBAIp+kdnAKtEDvqI1DHaqnMJ976NNOtrwm1wah+ES2+qzSFim3oTx+CNVyLGZqHdfuyCA4KngaFnkMW+smStYEFfwdpX4pS13KJ5o5NN5HFyy3eoHUuR/tiqe1v+c65CzorJd4ZP5xXz5jqnzsSAoHuRY0VcJdNnM46T1WCx83imD25YHXkjSUQZ9i2OL8K9EGcErXHGvNSpOH2SDhdkJU097P5VKstdLYMfRWWzxOlKDsMzeCH/gpVRWfkdTVTTbfLcWyVpqQIk96bbmdemre+VwmW5QQ+iksmQdoIlvnx14r2qs3T6Gc+Ateh16aHd0SpDIXPX68oOX1ian5Vrt3BE1cuL2CPl3XG9ukgRSBmmefEU+By2olnaJbWvL0UOPFKQlekZKaa7R7iiIa2D5qyfScLuzYTuWKVOZZB8RL1CZ0Ujl0SWtarfiwgJXTIaNmmeyeIN0iMHsoHsxxPWCXMXqrpbow36UHh4c4rQJoqCFEIwACICiCBoENA5AZgQBgQMoAwIAdMREaYtU/I/UdELENiZD5x48UsgVZVmanYRroEDSwRSfDHtlVWi0sUf9nFDkrmY8xVCyMkWmAJzsoDEdMoAJabUShCF9uiiIjx2ffldhoLdFfpWor2pQ6W/rUiJUkVoAd/dbGZw18BlkB",
        "8-true-false-true-false": "KLUv/WAACIUVAJZnmkuQ2hEAguTt1SdzNaZb/iZ/VdDfdxkA/wRUn+nOcFmWbhCCdBiB6kUji0lUgLAHgFaBiQIRyQbmcIKmcBCCiOIGepP2//Q//f+99wGEAIwAiAAzfjcAS89qhI5VJFgdtggmB/80JGpfTM5VWRTX2C4+wXgZIAlanfFxLGuNIL82CKQF3/Tz0Tc4nKsphko+2UIl5ut4rLQs1+M3xUKWuvZyqOCZbIKadwPg6oneZhMTk80jtOJxPSqdetAvyuZ8McbNH8WsvcG39Al0OtqGdVfzmfG9+AZHmvtAiiCfY3VB236GPLc1KDeYu8VS6yE0SNJAYACfsVs7tmylMB7fe+ClacEgz6wTFyq2igrKjzoeaR0cGl9nMowlA8smgCHH85y4dKsD5HlGw0tGkNgmlBEeWcCoc3gzvq5XKKhsowk2vsaAlmZviI7XNt8kYGFbTGrqoYxBGmcX46ua4uRSyh6qCjnO3kKku43M7Qsfa1wSkp9exYqPTWPH8pVfTtqnyOes7UMWmA0FJP2eDEv9cnTk523KWI4tg4aGv6Jw1DxCN87W1ozzBim17XTjftCLg3YiIz9rtihKauwXTAtvpUSgg0Sez2hfTmT7CIPI/7LA9K1o9JOWM75jQ2JsZomuT1Ip6Z0eAT5rVa+3yTwSbaUQ74t6Ny3jqKfobRKb7B4+Ft+lS+oiG/Q2s5iFcbivgDQ/NNNqHS07ejoXXpKtQ3fit2pSeigDeovvid/OrtrlPuhl1bkVO5q13I5sHDOx10qRWph/3t5ZxldM19tTNn/iimqYM8lRfMv33itdhmwbRcIeywMD/YMULKBBOKERfu310JcAOao8ZvNwyqpPIw+wlAEMbCKz+eSHOGxmYKYmDzbLYD8Ph3pzHAAo2ZscA4QC1q1H52yy/cDRMLQ=",
        "8-true-false-true-true": "KLUv/WAACL0PAHadakMQkQQKKE6DOASBEAlUBTHUZXB8Nwkdvz6i8SCRIWlBSMZ4nF4MWbz2mfcCoYb2wiK2bCW/2WVk8yW//PS//95773sPVABcAF0AkUmYSH6B1+GeWkMhsK8eFIcVQDPMRoBWn4DrOMfMWsLPl+Kz7uWQjnohiC71rMpxL9KWDDfG4Z14qkVwKD16mXJ2OdahgvyI7JwDZ0dmDu/C3eUNczSgOVPB8noJrJOLOjY9J8plxnctDS5BqmaqyUwweRNVyUOeJppSYDy3anHZCWmeJhj0Oyh9OGiz9ZSkByxeE2DF48apWdYYkda7QiL/bFrLyB9r5rXPgkfO1BygZc8QbMMN18IFh1dxYXlp1elsOxAD/scDAVazZgWs5VNUCjgJ5TXVRmb4OyzrVEXSvGm+xIWn8BLgoxKnaZUrmX0PJYRPEJHmusFeKvyrQco/j64pZRVM7DcgfPAbe3nblzTpm9xYRfEb5Imn4NeV6clWnzSja5CGjPkMsMRRHOq6JZP+F6FrzA15ZTDMY2CXnxbU2U52QfkiZq+8DXfzosbLr4houcmApzNuKtj4ASmgMSzBMYKDjMDctRjAl1AAHNcJHMUIpTfaPKDWbPh5o2d1VAC8j543esSmideRzAFstOeomYA3B5pMJ2aORN4cHQHJhjbyDiQI",
        "8-true-true-false-false": "KLUv/WAACC0rAKpSlBNAMN4SAM/FN5nwCE6bH4NjhMvNxutdZHfxMkmjh27O0IoLLrgsQ4QQ1tCjGs1uspse3TmyAnzSMNPL//lNV+FTCikBJwEoAXI621/jPwC/8aEo7vah5TL9SM+hl/diXB441JN0Q6HPOlX+emPg2LeBMeBa69CmaR/CJJId7cXiNxDRxoWo290DrWUlJGORTpgC78OysHi1aWlD5zlN+DpjH/jZvL5cWzWwaWiPLMuDQ9j0sjzFn9Ja4wactJtnrsUYivuNuhNPQsMGXl2gtOcnnDGLDqRF169tbXl2GsSjDOwR2cNMJL73Ko0HSbOb5/kFcLEPrv2DqTJwKhLSnp3O5RsgKLri3YdX82DlWCagTc8A/AbRdHCYx2+rzjgBJeyWnV5WJHZBEnP/5aCKPxEd7bk52SaHXfchx+HRrJ44duln08+lvOR7UaaPIDN8rAQzLsDoupVNWpaX8iSXuB098EP4vbgV+PRA0Z6ZTXmpDHVMWPw7YMGO9oyTQPS7H6jX8EyOxKd2c0vC2dIVxYKvFgfm2W8VuuEr7kBLdz8HxIF7mUq7VjrOwdBNOBp9hjk7fiQltZtuIrH0H0BmfJrbF8d2qZuOzrJMwc5i7+MSL1dnxbtSSbvezkY2vD+j8qvCdLzI+93M6BoyVHoiD78/UxvBr9unTddfycQ+FkL3cXFVvOs9Wjwj7XSJ46dik+NEXG9UGfkYpSMW9r2ZGRe3YqfzVM2OTkQx/HBuVJzLLdp1tOkDzGSPM3R8CmdxXEG2u5l1LS/TXHHSDwX3viwsBLdamzaUJgBJ2B15tH04bQLnaol2XSNqqdPfbIhfwliYI7h2zzxR0g1j6P3YlxaPqjLJd7oIdjHh2b+VPeBbbIJd00xDKQFKIb64ckqdgtii85UQ8SGutpxJGrSfzx7lFTCyF1FLfDgqNc5Fyu6aTrFKt3Dn90QdRvAppqcdnaHUSNH33rReq+rKpUlA++nkKcpD0x3BiB92gMa5RNhdN98KpfQIcn0vZNXFp5amO/p0svddj+zqsyJQ+YKiANvZlJeTcGa6OGvHv23N+PbAddfMNBlPOkd78T8VtrjUkdOOOuflkhLhzoKr6jt8pXwJAb2dTDtekF3IhBzv5kTGtUDWTffQshjekq790vtnoMWlFDDtaBNJGVrPwxDhr6KMuFKQz3b6bDoQwPQgU8JvExLj2jlq07LSy+1Ip2KteLtsFv8KSXfU52lkA7jjcb/P4agAT9o8SmWcyce+OLbxa3VgPDsFtekNgmvckx7gfZM03qTpYkIQ/wuHxoO82M0T/XLGRx9MrHswWxWnbo/KvEx7t3D8zLI5LoWN/qUx08GKh89tM+MEuNcN4BHMYRfUAfdfZ1T8KWu057oJtqLsVhpE3i4sjn+t3h2lYUCO6V6HOj6bRsYHaK17WdNctBT2wMG29xqbwKdXoj3TXE7qdGkM8dd9hfm32t1R2UWXMJ0LB+FHkYnxH2yUlig1OuAf2osAQ+BTqAR7hjKxupw+pNf4dFtv3PvE3TV0BZXH/iHQxlPBwHgdBbU3jQUJYPfbI/uuLgbciTq0n1CfC4uSXYmC8ec8tHFv03bXcwomXDpWn+AzeYH5s1rdGwqtIubrMVSAf0vry5uchPZzbqCjTR/TKb6chjXeXdLu+lmbGGfpVi1mfGKoUTjhVxyid6CZsgBgAAgAaAI7YmOkv4WqwcgMjcZ+Mu0IQVBbj/tuOOi4jw0MMrIbj6SQW0RDjBNwgCEbQYmLvI1WA3udV4ULYAAGwdoD68aEzKKYV7G2kxNNZLhlnhr0IjfrYHDCLHL6bdPSCAC8MaZSh1xqwPn0SAg=",
        "8-true-true-false-true": "KLUv/WAACP0oACpSqBJLkFRWAAgBMBMJzKiYiRlJAMxAAAm48pxP0byLi2lbKJ5PHQBuXYFp12xFkO6s/mcX8LfZYjXmVphIrWX5pInDAQlm/6TTOa2gtZRSGAEYARIBZx6EVvUKcZnZl/3BAezDok2O5KPTNkFf1una9QkLoz/bKuBSRb9WFlfy+7IqhA9u75xq4QCApPoV3uRVB7MqGwavB2uw5EY7zB7S9LLObTJG9C6kSY8K8rVyqJJfHcukwcjnNJn5zBOqVX7KvLowDyiu30B05AqSNz2M4WW3VfJ14FU8CXCo5jUS6K5qUoW2xykq85jlU7s+ZF7bHEdY72UA6lAigRa+vGQ3l1uTXBl4M6Qaj+q49FGmza+rLmAS8skfMucZm7rlHbOaw/FT9VNlkA8BjR3cubwdiZDzJxIA3QkZ97GXy2+rsirR0I8fwBTzlyFTp7QYs4p7WVZl1/WtBs6E36r58aBegAa+Obs4HKuq6rqqAV0ws50pMTleVfUrZeaR2BVP+tovzZNx2U0JjTdDm3r0CtpI51DXg7medZFcC4fTzZWXYXXaBOaL0lKcgNa0XZ5PJG0xPoWKDP5ENdRHpjC/sdsCBet/TYFndSGb+YTJcM5pGWF5qAvVjdKtzk1nxsVFfKz4MjIsb4oiaONNML8w7Fb1azOE/OrK2MymC1aQ9oXK1pwYldW7ZTNW29ROPAkPUmdi8uniEei6RCb8DbMft6Ii9nKZMxxb0PH2QGJpbtN01TGSmXHwkBdkPzaN8iWjni4WabLuZdkgfBpZu/SpppfKXYbhKRlP3ucLzYdJ0oaNzCAlxF7sQtSThp5NHMqwUWwoPRrYjlctBfvmyJLhFweFgsnzZAUZ/O0ZahUoTDEF9FQKjN6z5LWMz81tu6oqR22v9ixzK2K0ly/IDOdWphWL9yFhuZuDoHlkgjl2TSzxfJSPjT+NLu2DaXObW3M+Qj4tScKlQKde7o7JJxTPSyD1FORP8/SAOW7JhHQ+ygz6jnDXMTmnrm83QB5tKMKreEx98xozjDMWlfgW55SzAbqfLr8c59wQTeU7FWU8x7fSPZjNORyUINvP6IU5FYtSK9tifteXtekJ8SwEou6/Zz9jmRzjwogCvmmG58sWXfPcNefY7GSn42GogLlUClIrWWJ+VTWIBPs3+MCnMDvtfH05Ztu1Q0/4S3F2HF2uYXCrqi55U/sWa18O1VXUSB6b/OaZ39e3MEsebw2SDPnlDBLus3Jqt3nMa5wjiIX3KiNyaJSxhTcuRBzu7zys+bqk1c9jbDQEyCfNxrwnxdTt0qimg8JPQRzwoSZiB5Et2YWFLdRf4brhU6OrdhabOX6hbD3+OAbCYZ6UOkVZzCr81pDx9Fte7UFJNQ007rL7/sievO4CmncNSds5ZOaYDbKx44scwLxFCalzR6KME0uPIcvpQNBgA21YsqvDsSobw4HJ56JnvtVV3QwuM6z7WaH2NVtfvisqahzRJuc3RtjRY0Ux/efn1z/hSm517AuW26sMXLiWjlQ3aW4y7PKMqPFB6dThIGivw2HOOh0LLqK/4CDp/fQ1ze/NrRtLOPJrQmaelYRqZk+Z4Rbe+Tr731NjqAFI4VcowOOQGYEAYGBoAhgI7IIDNOQfG4eIG5yPfmcnMUl6HBfDRQFlermchMeOiI6DRdSokbILj9aYk0XTaEMbcAhzrhvDFxRFIjDYCKCABwM+MZC4RzYY0iDccHgLHiwqQh2IYfRcbfyuDK2AiA==",
        "8-true-true-true-false": "KLUv/WAACFUVAJQlAAECCAcLECIcLkBKOmOAeFqdwKp62/8CAQICDQgAEDUjE0BuRzaAqWxiwOiTlP8ACAsQJCEvQE5DZIB8Z5/Ar4zdCQIQNicWQG9OOYCseGbA7KGZAQkJCxAlJTBAUEtmgIBzocC0m+AKBBA3KhhAcVU8gK+CacDvrp0KCxAnKTFAU1JngIR+o8C5qeMOCwQQOC0aQHNbP4Cyi23A8rqhCwwQKCwxQFZZaYCIh6XAvbXlAAIODAUQOTAbQHVhQoC0k3DA9sWlAQoMDBAqLzJAWF9qgIuPp8DCwOgCDQYQOjMdQHdmRIC3mnTA+c+pAisxM0BbZGuAj5epwMbL6js1HkB4a0eAuaJ3wPzYrQ0MECw0NEBdaW2Akp+rwMrV7QECDg4HEDs3IEB6b0mAu6l6wP/hsAsuNjRAX25ugJamrcDO3u8ADzw6IUB7dEuAvq99wCrqtA4NEC85NUBicm+AmayvwNLn8Q8HED08IkB9eE6AALWAwEDytwICCw8NEDA7NkBkdnGAnLOxwNbv9AgQPj4kQH98UIAju4LAT/q7DDE9N0BmenKAn7mywNr39hAIED9AJUAHgFKAMhGFwFwmvhANEDI/N0BofnOAor60wN7/+AAABBAmQBkkVIA9OojAZlPBAAINEDMLOEBqG3WApS62wOFF+wEBAhAGCRAGGCdAIzNVgEZPi8BwbcQABQ0QNBU4QGwtdoCnSLjA5WP9BwkQDR4oQCo9V4BOX43AeIHHBw4QNRw5QG45d4CqWbnA6Xn/AQIICRASIilAMEZZgFVsj8CAksr/ADGgIVjhVxzB2QHQlZAAOa5HhsZmkmSMLuZjC8hCAgIChmxSFhja/F2YyboZuJcFrEaxNz2BFRq8Z9CrwU2ONitj+sDlcPQHkNRqSKPrWAE=",
        "8-true-true-true-true": "KLUv/WAACNUQAGbdc0rgsDoA6MB0dBgHvHCTVgMzblOQj0c9iEFsEUOJ9szXRs5Z0G5h8Qp/lKbKHeppKBLXHLQIppsaqeu6r/E9T4KcZTBT/vyUlJTpB14AYwBiACeLne8foBDwVCjU2HSREHxVCs9V0UiLZl7RoPc5WM1RIKDGZdmSe/GomYznz6vFUsUB3uNSJn7q+PRJ3jYBi86bWDtHWVeLJMreNgUt5l1EZn5KP/ocSTYMQ/HeG967n3+8aE3mtIVR4uYj4Fa8pQLQKDpzAsfLXnzOrmY9ojshPvxuwc1XJ1JjvBtR42MMbNwDJUt1NHB4mJvNV6VR49PUeej5F0vPO0yxHnFOTYbXGVBx1Sgkh4HnWzYaX0mwHgMwlFTnFViSvkCIPVQLu1zXnhkonsaHcxIaqrP6swH6lB/pIBMBMoImnkIFBz5Scmo0xTY869dqrn9mJ02qMVqQeJ5Mi79ITI3m3o75Jzygg8RSNYgj4mcgKHCXq3RO+PZpAbe9Wan9jSXyEYvbJMXbBnDxvlGMy7Kr84iCGDB7BKWPh6hml2OY45TzF1gYLzlZnUW0Q+v1NhDrIkx2Kd4bHv8WTp3HxlXn8G4IoV4lVV1Eil2Gl0aL8z3giwcooDEoIzzjhKq81aBJQQA58lUAH6qjRswZNQ9ws8CyR8w9wrdRzy56QOYAgBI90lGPHgk4b8QeOnkuatYI6K2xZVByaIMsZoQ=",
    ]

    private static let grayscaleStorage: [String:String] = [
        "16-false-false-false-false": "0f103628b33731c9a7193d00b7816c7175de53e91c2e7b56556032438bdad0f3",
        "16-false-false-false-true": "17f494641add7f0965826d04309dba7835bb3c5bcc8be92b979d4876ccbc8ca8",
        "16-false-false-true-false": "0f103628b33731c9a7193d00b7816c7175de53e91c2e7b56556032438bdad0f3",
        "16-false-false-true-true": "17f494641add7f0965826d04309dba7835bb3c5bcc8be92b979d4876ccbc8ca8",
        "16-false-true-false-false": "4b921fa6c91d80bc9b58b0633472f7d778c08850e13c19b72aeff9b0809c356a",
        "16-false-true-false-true": "0f103628b33731c9a7193d00b7816c7175de53e91c2e7b56556032438bdad0f3",
        "16-false-true-true-false": "4b921fa6c91d80bc9b58b0633472f7d778c08850e13c19b72aeff9b0809c356a",
        "16-false-true-true-true": "0f103628b33731c9a7193d00b7816c7175de53e91c2e7b56556032438bdad0f3",
        "16-true-false-false-false": "c37a66b29b6110b2c63bcbc885031d0a6f6c5dbe229747626cf6d40a14a97d84",
        "16-true-false-false-true": "ead5432b7da9638223952f905d4d7bcb6212e8515dac1c037622d92d1759b68d",
        "16-true-false-true-false": "c37a66b29b6110b2c63bcbc885031d0a6f6c5dbe229747626cf6d40a14a97d84",
        "16-true-false-true-true": "ead5432b7da9638223952f905d4d7bcb6212e8515dac1c037622d92d1759b68d",
        "16-true-true-false-false": "2294f1910eccaf2763e5469f8644284ed4a49146b53faeb3c9aad9fb6c4cd471",
        "16-true-true-false-true": "15b5dad3145e9f738c47b6ae4f7c007390bc838357e282865dacfc1d13782136",
        "16-true-true-true-false": "2294f1910eccaf2763e5469f8644284ed4a49146b53faeb3c9aad9fb6c4cd471",
        "16-true-true-true-true": "15b5dad3145e9f738c47b6ae4f7c007390bc838357e282865dacfc1d13782136",
        "8-false-false-false-false": "eb836035d86c3faeca948c54be9cdb02505312e13486cfaa8be8cadb8c57ca22",
        "8-false-false-false-true": "eb836035d86c3faeca948c54be9cdb02505312e13486cfaa8be8cadb8c57ca22",
        "8-false-false-true-false": "eb836035d86c3faeca948c54be9cdb02505312e13486cfaa8be8cadb8c57ca22",
        "8-false-false-true-true": "ff678461843e17368dfe2885148b4042d08bf3af1d5f663453f67ee41c465512",
        "8-false-true-false-false": "c8e8ae68a2b674add3d944f9aac4571e8c9a51e33db15e407bda6bb60491e380",
        "8-false-true-false-true": "c8e8ae68a2b674add3d944f9aac4571e8c9a51e33db15e407bda6bb60491e380",
        "8-false-true-true-false": "c8e8ae68a2b674add3d944f9aac4571e8c9a51e33db15e407bda6bb60491e380",
        "8-false-true-true-true": "6bf7ee85b191951cf70d5eadb65b3fa4db80eb432aed76b0cd5d37051000ae46",
        "8-true-false-false-false": "07304f122c218686e9f3aa7d01d80fb5f45491e60baa44836b6064c979d5f878",
        "8-true-false-false-true": "07304f122c218686e9f3aa7d01d80fb5f45491e60baa44836b6064c979d5f878",
        "8-true-false-true-false": "07304f122c218686e9f3aa7d01d80fb5f45491e60baa44836b6064c979d5f878",
        "8-true-false-true-true": "3424370bd63397bfc0dcc1610b870f456852653132f8d7d0d90e67b2678d2c1a",
        "8-true-true-false-false": "859ad5029780a1533ff85d73ea187e9a1b2a28a7fc094cb342b68910a5bb0ff5",
        "8-true-true-false-true": "859ad5029780a1533ff85d73ea187e9a1b2a28a7fc094cb342b68910a5bb0ff5",
        "8-true-true-true-false": "859ad5029780a1533ff85d73ea187e9a1b2a28a7fc094cb342b68910a5bb0ff5",
        "8-true-true-true-true": "13e859ec435d6db47b307428abdbf92f45aeadcd5ce92edc55e16416945f9390",
    ]

    private static let grayscaleReferences: [String:String] = [
        "16-false-false-false-false": "KLUv/WAACJUgAKZ94yYA4Af8/////////////w/v////M////////5+uqqqqqqqqqqpPAdQA1ADXAJcpU2YsWLC8ZMmSffjwcYwYMSZBgsQYMGB4wYIF+/r6HhsbOykp6ZeXlysqKt7X1zccHNxjY2NbWVlRUVF9dHQ0Hjx4XrNmzV68eDlKlCgTIULkGzdurEKFijt06HCECBEmQIDAt7e3q6qqzsnJ+ePj44KCgtvZ2Z2WljYXF9dPT0/X1dV9dna2lpbWTU1NAwEBHSdOnMmQIfOVK1dWokTJPXr0GAYMGI8YMeILFy6sQIGCe3t7h4WFXVRU9MrKyhEREefj4/vt7W0xMbGrqqpGQkIKV1crKSnt4+OzGzduBgMGzFOmTNmIESPnyJFjFixY/OHDhydMmLABAwbOzc2dlZX1z8/PJSUlLywsPC8vbzY2tiEhIR8cHISCgnpoaGg6dOhsxoyZs2TJMhMmTP7x48cyZMi4RIkSZ8iQYQYMGPz7+7usrOylpaVjYmK+uLj439/fcnJyk5GRnZiYmJSU9D8bNmz+8uXLUqRIuUiRIuPAgeMVK1bswYOHJUiQcIECBcbFxX11dXVPT88jIyMnJCT87u5uNTW1u7q6nJycDgoKWo4cOQGhoVNSUn54ePj19bWUlNRFRUXbsWPnNGnSzIULl588ebIQIUKuUaPGJ06ceMOGDTtw4OAAAQJMS0v76enpmpqaNzY2HhgYWFZWNhYW1ktLS//8/PzmzZvFiBFzlSpVRoIEyTp06LhFixaDAAFiChQofODAgXV1dW9tbR0UFPTJyckNDQ3X09PDw8N7bW1tLy+vo6KiJiIiuk6dOqNBg2YtWrTcpEmTgQAB8owZMzZhwsQaNGi4QYMGAwAA4NnZ2U1NTc/MzJyRkXFAQMDn5ub8/PyOi4u7ChYsWBAhQgQKFCh27NixCxcutmzZshMnTg4SJMg0aNAIEybMVKhQ+ciRI2fOnOnp6blNmzadnZ1CQkLPmTPH0tLyPHnyQIAA4QEDBqChob21tTU6Orq3t7ebm9thYWG2tranpqbS0dElSJBgXl7eX19f29raBgMDe2pqaiMjo+/cubMaNWru0qXLUKBAeciQIduwYeMUKVLMgQOHHzx4sAABAq6trR0VFfXNzc0dHR3NzMzOysqaiYkJDhw4jxkzZitWrJwkSZJ58ODxixcvDhEixBUqVBgBAgTv7u7u6up6aEagUUYIogsrIh8c0Fpu4CC6Mu1uARFwX75usYPDLCCC9sv9FgvQqaTCl2lzSQPaU4EwS5MB9EGDoX2p6NDHyWiExzQeSodKAUFo1OIc5tp9N+lgHNVZaNyycI5o6VLBMl7g0pgDh6swje5X6INFi6/TPF27cnLp+ehi7qNzNXsdjQ8=",
        "16-false-false-false-true": "KLUv/WAACLUbAEYwsipwiAfF4gN1IA1Ig6RB0iBpkBTJQZkjpjStkPooLLdGMVtxxfM8z/M8qbWgAKMAoQCP//39/fb2NhgY2FFRURMREY2Dg7OLiwsFBcX3+71ChQobMGBgWlraS0tLt7S03NDQcDs7u83MzL66ulpJSemenp5lZGROSUk5JCTkjY2NLSwsHh4eKioqjoiI+Pv9zsDAcIMGDd7d3b21tfXOzs4dHR338/Pbzc1tLy+voaCgHhoa+ubm5paWlktKSvbw8BgDA+OJiYkhICB2cHC4oaEhJycnCRIk+Pb2dlRU1DExMU9MTBwPD++0tLS1tLRmYmL65+dnGhqaV1ZWHhkZmYOD48GDBwMAAODX19c/Pz+HhIQcEBDwuLi4w8LClpKSuqio6JycnF9eXjYxMfnj4+OMjIwLFy584MCBa2trPz09/fLy8sPDw+/u7j47OzsrK+ulpaV9fHyemZlZRUVlERERCQkJBw4czMvLu6ur656enj8+BjMyMs7HxzcbG9tdXV07OTkdFBS0jY3NLCwsk5CQ3NHRIUGChAcMGHBsbOyhoaFPTk4+ODg4HR3dZGRkV1VVfXR09M7OzjExMaOgoAwCArKGhoYCBQrGxcU9NTX1zMzMFxcX19PTW01N7a2trZuamgYCArqmpubi4gICBAgHCBBgWFjYQUFBj4yMXFBQcDk5ucXExJ6amtrIyGgdHZ1hYGAOr66uzsnJeWNjIwUKFERFRaekpJyQkFBXV1dTU3NtbW0uLi5ZWVlJScm5ubnHxsYWLFiwt7eXl5cXIUKEBQgQQEVFdWBgoKKiIhoaGgIECLa1tUVERMTCwurt7YWDg7NgwYKpqenX11eBAgVISUmTkpJYWVn7+vpua2t7enpaSEhowoQJEyBA4NnZ2UdHR6+srLywsPC6urrLysq2srIaCQlpHh4eBgwYnJubu6qq6pubmwFzqIFGL1ZU/uYBADchaDISIMUEDAFRaFhCxoQkhRONJO8bdGUhsqdJcjzasdL+h8sZXjECcTkrYAWFVRM7MgD5KrdEm8QigethQKc4X2zgyLkSiiULZF5Ea/K+JfFAyOH/QKv2VwNdo4s7Ce4LVHH6meiP7KlAZ00Cxns3yVPMMtrd3tFrilTkfAnXi/iaqC4l0ny5Zet2wx9Rb++fKjUCr+3Nd/k1J2jStSo=",
        "16-false-false-true-false": "KLUv/WAACK0YANYxsyhwyAeJxEskYCMBGwnYI7/+PBNHSTnq/v89E0lABotlKt2WcPTqxZ8hpQCmAKgALZuYmPzx8aGrq/vr6+ukpKRnZmbu6Oj44ODgeHh4s7Gx/fX1tZSU1EZGRu/s7BwTE3NKSsoiIiJvbGzQ0tKempq6p6fnk5OTIyIi3tfXd1xc3GVlZWNhYb20tDQQENA1NTWzsLBcUlKyh4fHFxcXAHZ1dX10dHRMTMwbGxsXFBT87u7utbW1vby8hoKCuqioaB0dnWFgYEZBQTkkJGQNDY0nJiYCU1FRjYSEdE9PzzMzM6+srDRo0GABAgRsa2v76urqoKCgV1ZWrqio+N/f33Nzc5+dna2lpXVTU9NCQkLf3Nzs4uLyycnJgQMH3t3dHRYW9tLS0jU1NX98fJyQkPC8vLzb2toGAwN7amrqo6OjeXh4lpGRWUVF5ZGRkQABAlxbW7uqquqfn59TUlKemJi4n5/fcnJym5mZnZWVNRMT00FBQdvY2NzSEoyMjAcGBl5XV3daWtpcXFw/PT1NRER0Tk4OBATEFChQOEGCBPf29i4rK/vp6emcnJxHRkZuaGj43t7eb29vi4mJXVVVdVJS0j4+PtPQ0DAwMOzAgYMHDBjw7e3trKysh4aGbmlp+eLi4oCAgNPR0Y2GhvbW1tZOTk4PDQ2Ng4Pzy8vLhAkTRoAAwby8vMfGxm5qavrm5uaQkJAXFhaup6e3m5vbYWFhAQB+eHhYggQJX7hwYQYMGJCQkNzR0bGFhcUODg5HiBBhAwYMREVFgYCAnJGRsYSExBYsWHjBggX//v6SkZF9dXXFwcFxRUXFDQ0NQ4AA4QIFCpybm2tnZ7eamtpdXV0YGBhHRERcoUKFFShQsK+v77Ozs6Oiot7Z2bmkpOSHh4fz8fENBwf32NjYVlZWKykp/fPzQ0FB8eDBgwkQIDAuLu6tra2Liop+eXl5HCAAT3FKDxy5kltiMJcWX2DLGDXgFh6Yq8stQx4bPCPH5iwWZGx/XyARviPExrgfAb4R/hH+Ef4R/hH+Ef6O8McjBM08Aw==",
        "16-false-false-true-true": "KLUv/WAACEUWAJaplS2w+ABW61wndR6k1dOjZb7Rdume+uHVS8yLqKBYiTnP8zwPJzMzM7OEzMzM9I+FAIoAiAB6t7W1LSYm9tXV1UpKSvv4+CwjI3NJSckZGRk/PDxMp9Nmszk3N/fZ2dlcXFxDQUE9NDT0zc3NKysre3h4PDExsYKCwgICAmez2alU6lAodKfTCTAbG9thYWFbWVmdlJQ0Dw/PMTExk5CQjIGBsYODwwYGBnO53K1W61Kp9OfzOZPJ/H3fESMgIDQ2Nh4YGLidnd1paWl7eXktJSV1UVHROTk5t7S0DAICckVFxQwMDBMQEKzVag8PD9/b29vNze2xsbGxsLBmYmL65+fnmZmZTUxM1tDQGAIC4oODg7vd7tfrFRAQ8Lq6utHQ0O7q6joqKmoiIqJxcHBmYWH54+NjCgqKFxYWHhgYiEajenoBNzQ0XFBQ8Ha7fd93SkrKExMT7+vrGw4O7rKysrW0tHZycjooKOiamppRUFDm4OBYQkLihISEAwICxmKxjo6OCwoKfnd3t5qa2l9fX09NTW1kZLSOjs4uLi6HhIRsYWFRrVYnJydHREScj4/vt7e3ycjIzsrKuqmpaSAgoGloaD45OXljY+OIiABLSkpuaGi4tLT05eXljIyMdHR0kZGRFxYW9vT0bGlp+eLi4n9/f8vJyamoqEBCQk5ISHheXl5VVdVISEgwMDCPjIxcWVm5oqLifn5+x8XFbWZm9tbW1k9PTwsJCW1jY3NKSsodHR2Pj48PDg6Oh4f32traYGBgU1FRfXR09M7Ozi8vL4uIiHxxcREyoAGKwAqLIomROCkf0BCxFnYcefWW8c/2BfAcCB5prrttL0D8uHELrfPD+YeRNGC3iP3vAuGOPPrcYPgpe2WuC5A7zgDuz4XeU9f6nAH/sdm5EodGo3E4B7w+Rt89Biut7hgD9w/X7cj5WZWg4VU=",
        "16-false-true-false-false": "KLUv/WAACM0aAIZtpB+A4AMDAAAAAIC4jXqNREA0ng3klrNe55GUsZwjUnXOlQCWAJ0AMzOTkJA8MTFxgAAB3t3dvba29tfX11NTUxcVFX1zc3NKSsoZGRknJCR8b29vOTm50dDQ9vLyWkpK6qOjo3d2dmZhYdnDw2MjI6NzcnJWUVGZg4PjhISEfX19x8XFXVZWdlZW1ktLS/f09Pzy8vLHx8cRERH/+/vbzs7utra2x8bGxsLCmomJ6aCgoGloaC4pKZmCgiIHBgaOh4f329vbZWVla2lp/fT09NDQ0Dc3N01NTSYmJldUVPzPy8u7ra3tsLCwnJycjY2NFxYWzsfH99zc3GlpaX99fT01NXVSUtI8PDy7uLjo6Oi8srJyR0fHCwsL//7+npub++zsrKmp6Z+fn2NiYg4JCQkICPjd3d1ubm6TkZGdlZW1k5PTQkJC19TUfHJyAgQE9EyxsbGkpKR3dnZuaWm5o6PjhoaG+/n5XVdX99ra2mFhYVtZWb20tPTy8nJISMgODg4DAABgXV3daWlpT09PBwUFPTMzU1FRcUFBwfPy8oaDg9vMzOytra2hoKAuKiqysbGxsLBYQEBAVVX10dHRysrKvr6+6ejoVlNTGwwMbCoqqpWUlO7p6UFCQmppafnj4+OGhobW1tbIyMgTExMDBwcHEBAQGRkZGxgYXFxcPDAwAAICEhAQwMDAoKCgICMjIyEhsbGxMQICws/PzzExMY+MjBwREYGKijo5Ofni4uKDg4NxcXGfnZ3d1dWFg4NzSkrKGhoaFxQUrK6uHh4esrGxLSYm9tXVVVVVlY+PzzAwMIuIiPzw8ODq6hoaGrqmpuaSkpJ6enpcXFxHRUURERGhoKCMgYExAQHBvb29397eHnuoYUYspJDi4sQo0FZCMhhyEGABxPCEqBI4gUQllAqEkkyQAqUDSr5o5koeF2hUur2g/NPyCyNYPgti6UlX4l7uOkIKYzHXyukflLwkO3ScyyXi6nz2Z9i5HNBhgZAX/7be4qxr5V6OjnOFyTpGMK9fiDUX6vpDjHhZX/OiJfSzN/+SkrbeP7IL9EGiTPHo8hEKvfS0kowrJEThm1934rlvWlEE8zoJoisx3mwAyU+4zWLpli+aedfM5pPVQaHcr6vda0b6",
        "16-false-true-false-true": "KLUv/WAACJUgAKZ94yYA4Af8/////////////w/v////M////////5+uqqqqqqqqqqpPAdQA1ADXAJcpU2YsWLC8ZMmSffjwcYwYMSZBgsQYMGB4wYIF+/r6HhsbOykp6ZeXlysqKt7X1zccHNxjY2NbWVlRUVF9dHQ0Hjx4XrNmzV68eDlKlCgTIULkGzdurEKFijt06HCECBEmQIDAt7e3q6qqzsnJ+ePj44KCgtvZ2Z2WljYXF9dPT0/X1dV9dna2lpbWTU1NAwEBHSdOnMmQIfOVK1dWokTJPXr0GAYMGI8YMeILFy6sQIGCe3t7h4WFXVRU9MrKyhEREefj4/vt7W0xMbGrqqpGQkIKV1crKSnt4+OzGzduBgMGzFOmTNmIESPnyJFjFixY/OHDhydMmLABAwbOzc2dlZX1z8/PJSUlLywsPC8vbzY2tiEhIR8cHISCgnpoaGg6dOhsxoyZs2TJMhMmTP7x48cyZMi4RIkSZ8iQYQYMGPz7+7usrOylpaVjYmK+uLj439/fcnJyk5GRnZiYmJSU9D8bNmz+8uXLUqRIuUiRIuPAgeMVK1bswYOHJUiQcIECBcbFxX11dXVPT88jIyMnJCT87u5uNTW1u7q6nJycDgoKWo4cOQGhoVNSUn54ePj19bWUlNRFRUXbsWPnNGnSzIULl588ebIQIUKuUaPGJ06ceMOGDTtw4OAAAQJMS0v76enpmpqaNzY2HhgYWFZWNhYW1ktLS//8/PzmzZvFiBFzlSpVRoIEyTp06LhFixaDAAFiChQofODAgXV1dW9tbR0UFPTJyckNDQ3X09PDw8N7bW1tLy+vo6KiJiIiuk6dOqNBg2YtWrTcpEmTgQAB8owZMzZhwsQaNGi4QYMGAwAA4NnZ2U1NTc/MzJyRkXFAQMDn5ub8/PyOi4u7ChYsWBAhQgQKFCh27NixCxcutmzZshMnTg4SJMg0aNAIEybMVKhQ+ciRI2fOnOnp6blNmzadnZ1CQkLPmTPH0tLyPHnyQIAA4QEDBqChob21tTU6Orq3t7ebm9thYWG2tranpqbS0dElSJBgXl7eX19f29raBgMDe2pqaiMjo+/cubMaNWru0qXLUKBAeciQIduwYeMUKVLMgQOHHzx4sAABAq6trR0VFfXNzc0dHR3NzMzOysqaiYkJDhw4jxkzZitWrJwkSZJ58ODxixcvDhEixBUqVBgBAgTv7u7u6up6aEagUUYIogsrIh8c0Fpu4CC6Mu1uARFwX75usYPDLCCC9sv9FgvQqaTCl2lzSQPaU4EwS5MB9EGDoX2p6NDHyWiExzQeSodKAUFo1OIc5tp9N+lgHNVZaNyycI5o6VLBMl7g0pgDh6swje5X6INFi6/TPF27cnLp+ehi7qNzNXsdjQ8=",
        "16-false-true-true-false": "KLUv/WAACO0UAEZliTHQ9gH8////////////////L7V7dP8T9kRjdTl7/YjwV/urYVB+f+Hqq1umcLl4gO8wdwB+AH8AHk9MTJyQkPD3+x2LxQ6FQtPS0h4bG5uLi+uqqqqdnJw2MjLax8fnmpqaWVhYFhERGQMD44aGhgcGBt5ut0+n05fLJcBmZmZ/fX2NhYV1VFTUSUlJCwkJnZOTMwwMzCcnJ3d0dCwhITECAsJer/fr9frz+dxoNAYuLi6TkJCsoaHxw8PDBgYGd7vdubm5s7OzpaWlh4aG3tnZWUZG5pSUlD8+PqagoFhBQeGAgICz2SwcHNxqampWVlZHR0f//PxsY2NzS0vLIyMjZ2Rk7ODgcEFBwVwu92q12tbWBgYGdlZW1lJSUispKeno6BwTEzMKCsoeHgFbW1tTUVHNxMREQ0NjYWExAwODz+f77u7uuLi419bWvLy8vrq6GgoKaiQkpIGAgMbBwfnl5eWSkpI3NjaGgID44OBAT09vOjq63dzcwsLC1tLSempqioiIaB4enmdmZlZRURkEBOSKiooXFhYWEBCws7MjIyO7q6vr6enp5ubmABMQEFCp1JlM5kKh8Hg8/mu12qVS6Uql8mAweF5entVq3el0XiwWo9HoyWRyIBDIxsbWbDYnEonv7e1dV1f329ubmJhYU1PTRUVF9/T0rKysHBIS8sXFBRKJ/Pf7jYeHt5ycXFlZWVBQkImJyRwcHEdERAyHQzQ0tDmgcYVeIIISrpDCkkQdoB7iFHYc+WKu1P6ZwAJZNmK0uZb7tAfHLLhAuvqIw1PCcgm18Uc6rUpoaA00Cy+gAzlcXM21N1pYuaeaasKY13eKUwhHNIRjlEB7rfGr2rwaGi3geaTjKN42jwok9rPL/7FRDRpVBQ==",
        "16-false-true-true-true": "KLUv/WAACK0YANYxsyhwyAeJxEskYCMBGwnYI7/+PBNHSTnq/v89E0lABotlKt2WcPTqxZ8hpQCmAKgALZuYmPzx8aGrq/vr6+ukpKRnZmbu6Oj44ODgeHh4s7Gx/fX1tZSU1EZGRu/s7BwTE3NKSsoiIiJvbGzQ0tKempq6p6fnk5OTIyIi3tfXd1xc3GVlZWNhYb20tDQQENA1NTWzsLBcUlKyh4fHFxcXAHZ1dX10dHRMTMwbGxsXFBT87u7utbW1vby8hoKCuqioaB0dnWFgYEZBQTkkJGQNDY0nJiYCU1FRjYSEdE9PzzMzM6+srDRo0GABAgRsa2v76urqoKCgV1ZWrqio+N/f33Nzc5+dna2lpXVTU9NCQkLf3Nzs4uLyycnJgQMH3t3dHRYW9tLS0jU1NX98fJyQkPC8vLzb2toGAwN7amrqo6OjeXh4lpGRWUVF5ZGRkQABAlxbW7uqquqfn59TUlKemJi4n5/fcnJym5mZnZWVNRMT00FBQdvY2NzSEoyMjAcGBl5XV3daWtpcXFw/PT1NRER0Tk4OBATEFChQOEGCBPf29i4rK/vp6emcnJxHRkZuaGj43t7eb29vi4mJXVVVdVJS0j4+PtPQ0DAwMOzAgYMHDBjw7e3trKysh4aGbmlp+eLi4oCAgNPR0Y2GhvbW1tZOTk4PDQ2Ng4Pzy8vLhAkTRoAAwby8vMfGxm5qavrm5uaQkJAXFhaup6e3m5vbYWFhAQB+eHhYggQJX7hwYQYMGJCQkNzR0bGFhcUODg5HiBBhAwYMREVFgYCAnJGRsYSExBYsWHjBggX//v6SkZF9dXXFwcFxRUXFDQ0NQ4AA4QIFCpybm2tnZ7eamtpdXV0YGBhHRERcoUKFFShQsK+v77Ozs6Oiot7Z2bmkpOSHh4fz8fENBwf32NjYVlZWKykp/fPzQ0FB8eDBgwkQIDAuLu6tra2Liop+eXl5HCAAT3FKDxy5kltiMJcWX2DLGDXgFh6Yq8stQx4bPCPH5iwWZGx/XyARviPExrgfAb4R/hH+Ef4R/hH+Ef6O8McjBM08Aw==",
        "16-true-false-false-false": "KLUv/WAACH0hAKYvrS2gNACOdT600wuDhWtNdmEraHEa33HMAMDgFl6xWIVByoyIyVnZn8YpnEn8iQ+nAKIAngAHBwfX09OzBQUFr6WlxVarlY2NrZWUlK6iosISEhI+Pj5dUlLyiYkJNjAw4OTk7L+/v19dXTEKCspNSEgwMzNrIyOjn5ycMAQEBA4OToeEhJwJCAhuZmZm8/HxfWpqik1MTMLCwjooKOjVapUfHh5uNiYmpjs6Ot7Q0MACAgK3bduppaVl5+Xl/Xq9crVavQgICNPs1tZW7+zsXEREhG9AQMC0bVuANkNDQ29ISMijoaFxYGBgnzc2Nm5BQUH39PScSqWyg4NDNzY2vqysjGFgYG5fX1+fMzIympkPAgLCWVJS0lZUVLyYmBjj4eE1FhbWa2pqGAMD416v16ahobmHhwcvLCyIior24eHhwcDAmIWF5SooKMzNzfV5aWmpr6GhwaCgoF1YWPiuri5+e3vrp6enu7i4MAUFxR0YGJgWFRV1SkrKLSwsOJeXl/2oqCjGYrH99fX1nJwc7jMlJWXb2dndycmJSUhI9PT0+jY2Nn2+kpKSLScndyYmJh4ZGamrq+uqqqrzxcVFnx8fHxsODu5JSUl84+Li+i8vL1xRUdHnm5uby8jI2G1tbeduamr6ysoK993c3BgREbHV1NQuJCTEHx8fNy0trZGQkG61WjkiIqK/trbGMzMzl4GBgZCQsMnIyM4d2c3NzcZisbeysuImIiJ6n2VkZDAxMXtvb+/98/PzdnR0fGVlZd/d3R0KCiorK6t1dHReWlrai4uLHxsbm5ycbDo6ujOVSpWSkurz6Ohon1taWiIjI/vc59DQ0L6Xlxf3j46O+vz5+dmDg4Pn4uLixMTEfr+zs7MBAQFvaGjYZ2dnBwIC4r6mpmb7+fmdioqqz8PDwxwcHH0OgMWoocHoUFQKGAIFUAgASE2tAVECQAATgUXAeR8gRnJnpR8NDYB74p/KfQIa11vJONw5Otlibvr23gQEegDcmDzM5pA+mDBM/Izt3+NYXh/A4wGHyb9L/hgewT/9j+HXw4h5lF5EdERycBnpf3MbZ5j4iD2fLWjcc446vs5CDyNuFXR8TvZrYpy1/Bb634HIGh9M/CAe9ytp6T5LgKlgwQ8mPKX9VA8KFmiBqZ4PKoPt/7RLDoyUb/hxv03L4g8+5JPLcfzRlHHL8i5GWVh78oOPxrMjMCL+CNbK8uS3I9kuPo7hgPnxDyKL0HeW7ZslYPvKPj+jOSzMFTli/yjXYX2ozxtAnagLQ35g1Hpw3sI34uPGtfoBGofjRf2wvXwy/4keP/5x7az7yXrEfnDZf4y2re4HdDeouREN9Ce5OiqgR//sbf7fVs3HclCS+w3G7wYoJQZKrvWRUUXBcEFch6iYY5GHTyrBL7EaKQWWGLi5vQHAv2vvvA==",
        "16-true-false-false-true": "KLUv/WAACJ0dABYlgzXw3CAAcB1kVTG4MIEAJqxu2AwRIL+sDSYMquQKxvBB/ikmp8PBsXJVtfwpSVxERERERMiWP3kAdgBvAE1NTXZxcSkDA8PU6XQcHBx355zf7XYGAwN7UlKSVVRUmpCQcHFx8YKCAhcIBH5ra+tFRUWugYHBzOVyEhISFxAQsM/n6+12O/Z6vbskSU6SJI9WVlb38fHxyMhICQgIJg6HAzg2NDS8WCyax+PVZrPNWq0GQJJkjQwU9y0kJNSMjIyampqDgIC4Dw8P9/FcXFzu6enphIGB+cbGhqugoPDhcGg0NLRfXV05JyenExMTk4WF5RYWFh4YGOi8UCi0mZnZp6amTEND04iIiJOTk7ssy/73+7lkZGSPiopyTExMp4iIyB0cHEwkEnuLiYk9XV1dNzIyMgoKSm9ubu5iYWEdCAjIlZGRuX+HhIR03r07oaCgbmNj45ZleQcEBNzExGTavjEwMDpJSEgOAQHhu/MtLS3ux8fHFxYWbiYmps6goKCnpKS4Pzg4sI+OjtrR0TF3dnZeUlLiBoPBSUERx6+vryMhIbkICAi3q6GhoaWl9aGhIf9eXl7++flpVVXVeXh43DstLe1ZWVnW0dHpcXBw7OHh0bOzs1NRUblOTk6fmZlx77KysktJSblKSkp3RUVFjUbj2NjYn56e/PLyQkRE9JWVFTcsLOxLS0vu2/oBgN6oocUAigI4BSgBBDAIwIxRmQFhAkAgE1YEmsA0KRsEo778T8dfzek/nPslj5Sfp2Gvsq3OcQC9vRuhjLT8KNfIoPqJWuArNGN/swcTwWn+8wfBV2IfbPjUvznZd/vtjdQD8gezRGZiU7shw0hTjvHX5kY0OvgYNscOxz3Y+peUy7jSB9tuEK9zRlK3GE7ZM65+9PLkgf/VjiT4IvzmU7LRn1tI72jbZDLYtqC++RxHv+DjJGhrNh5Hud/vbjw5NOL6+PQcpB0AjOrD/EFusj9VIbPbONoH/5rEx+GHyQe+yJhR7IF3gPhzpNcfHo20L+A49AzBpn+we2tHaSvA9m+ONv50HDsHndH2byC1Ot7N7/jzyGMxjuW8oOo3ynH/I0Bbzd8CRniw48844ml+UOt80x0qo3QwrA7HRVp7v68G0t79I67dAsRB+AH754rth4UP1LzuCR535FX+dhxGfWfDwX48jS+6I7bqkgrLgz56Z9vHHszMQjp+i3D1kIM/YBJcHoQrr6/uuvJfEAHtlJI8oXf4aHhh7b8DBLgLigbe9NcO",
        "16-true-false-true-false": "KLUv/WAACHUSACZdbjggiwEpheAq8TuFnpti3Qdr7DUfnAnU9xwnULLSzCITlo5iQ0FaGC8ns2YSEWpkF92airYzqyqR/V8AYQBfABwcv7Cw4MlksmezWdZoNNFo9IPBoMtksgaBQBsbG5+QkODv+3YsFovj+H+/n7dt25/PJ08mEzYkIyPjDw4O/Hg8dtu2OZPJRABYlmVDmEzmu67rrVars0QiibAsC8AGbWBg8Eql0ne7XZdKpVypVD4+Ph4CAsKbzWbbbLa82WwICAj+fV/P5XJNIpE8PDz+4eHBYRjugICANxqNfrvdejQaZQqFEuno6PiGhgZfLpdNo9Gq1eoPh0Ov1WodCoU4AtPp1IFAYKtUquzxeN6pVGrrdLrc6XQcHBz++Xy6z+frVCp1uVzewsLCpVJpMzAwfBzH7rpuo1CobLFYnoKCwqFQaONwuMzhcCIKCgoPw7D3er02mUwgICAvISHhTqczbMh7Zw0NjUdAQHAkEtnvjYGB8QUFBV4sFvv1esFgsPfOFxcXPzAw4EQisV0u13tXVFS8gICAC4XCZrFYGYPBnE6n9+bxeHliYuKtVqv3arUSiUTv1+u1IyIiPkSoEUEgYEYEEFmUOwDATABAnAfyCyqChtDgBGH4Z4QjGtR7Bhz5P5EuIFTWR2KUfkFhpKwea2+ZZaIPu7NSmDsuF0usDn8ROuU4PmKXiJftEPImOY7f2+TPDBmIf5XCCx76T7cxT7RSsANOBf2RGKlMM1/Gu0nj11/RvjRT9p8DIHfXp+qHUSb4RhiNvEzBnTgj",
        "16-true-false-true-true": "KLUv/WAACI0QAKaYVitQGQBwbe/r/3QPvrBKZEyGZDAyBkJmM4NBBQHYKGxNATnFsVUW6iwfj74PTABMAEwAqZZIJBqN5iORiCMQiD7Pk0gkfi6X81ZVlQUCwbqu73A43GAwdCAQsMtgMPi1Ws1Ho1FDIBA+zxOwpFAo32g0HEXRvveyaZoAa61pA49GUZSTyeQDgUB/vV5tsVhOp9Ov6+ppmjYSifzf7+cul6uZQCCIRKKvVCrOYDD6eDx+r9dzFovVk8mEB4OBx+N5Z+Y2Go2/2+08lQrWuk6n68/nw7PZ7EulkncikeB77zsOh2sOhwODwR4EAnkfDocvFotOo9GaC4VCq9X6Tqfjqqq2Uql8oVDoMpmsL5cLq1Sqz2Qy/ngEdvk+HA7fZrM5iUTq5/dQKNT83tZa9vl8H4vFvNM0fZPJxAB3f99sNs3W2uZfrVaOwWB6sVi883i85tvt9igUyluhUNhbqJExCE5FhmSJIgBgksAI0TrSFIUEiAjCSCr+kVBCa9sBHNlPaX4w/xEmv7fJHayf1HPLQ7oD9qPt6OJ3dBvBZKJj473xmyOiH2xquyMd33ei0sgPknVhdD633EMMtzCBf/KB2OsuXBE7+uZTR9wCp74dA6AIX+WYBO0atm4K90KOQvVd09zh96WWH1Ig+lsLls0mg7S4ilpzUmN7OunlHX1bUiCpK7XnRpdbBnxHA2/D4gU=",
        "16-true-true-false-false": "KLUv/WAACHUhAAZzwClwgEMAP1lU4jUeXDyiDsOBQBj2tCXwRDYiqDteMCrtGcL8eRMrTP7/AbcAtwCyAFhYWI6Dg9MXFxe8vLwvKSnpY2NjLSMjMzs4OGRmZn5cXJwjISH1yMjI3d3dU1FROQ0NTVdUVMwFBQUCdHV1HxIS0sPCwjomJoaSkvLd3NzcyMioRURE5oSEhLm5uX96evJwONwTExMzAQHB7e3tOzo6+tfXV4vF4nK5/Gtraz40NNQgICAF3P2TkpKchYWlISAgZlpa2veurq4Oh8NzQ0NDAUZGxjczM3MgIKD28PCYERAQBAQAEM/Hx+dSUlKtoqJCJpPfg4KC+uPjQ0JC4jk5OR0NDa1tbGzmh4cHUlLSz8vLcygoqE5JSZkXFhYSExO/rKzMfXx8uqOjY8CAAa+pqelnZ2ddU1MjKir67uTk1CcnJ4ODgw8GBuY8PDy9sbExHxwcAAMD/+XlpY/H4wYFBf26ujpnYmJqExOTWUFB4e/v77e2tlxHR6czMjJmAwMDX1/fr6ysdDIysp6ZmfH09HxXUlLqkpKSvb29D7Kyr6io6FxcXA0DAzM6Ovp4eHjeKCgoYmJi7w0LC/uHh4eupaXVLy8voaGhb2dn501NTe8YGBg9u7q6PiEhoWdlZbWLi8vT0dH50tJSVFTUi8Vi75ycHFZW1hcUFPTe3Nx8OTk57ychIfG2trZWVVV9QEBAt7Ky6pmBgcHS0vLf3t786Ojo53l2VFTU9/Pz815ZWYmMjHw2NjYnIiLqkJCQlpaW//z8dDU1tb65uTE1NQ0FcnNzv1wu+3tRUZGtre2TyeR3ISGh7+zs9NnZ2V9cXPzxeOw/Pz8ECBD42NjYR0RELCwsfO/p6WkODo7g4ODHxMT019fXNzQ09PednZ3W0ND4/f19b21t/ffu7e39ycnJ1dXVDwwM9Kurq/e2sLDY3d1NTU19r6qqem8KCgpcXNx/fHw8PT39vr4+n5qagoODe++IiIh5YGCgtrb2Gxsb3cvLq7S09PX09DwtLe29ZQOAlKhBrQBQEAyCYCQdBnAKAMgAnQHREQBCImgieJFzCb8Cg2IHznPEOA3Dv8NysLQfbGykpOO0M4gOmy/e0m2YPRjRuBDuGMMBzAjwHQkMRtW4bNC80fjEk/3bxmD5XzCIOyw8uaD3b/ZJyGD4G2fjpoOYB0HAKfyj45Gi22CIQbGzI4d6gmCAPpjoH02D6uPucfIw4CiMHw7DEoO5HTc/Azi9h9eRuB1E484pksfuJDDeGM0/qI/OIeJx7mDpzFEyiGlRIkslj+YoCJfHMUbUX3/a/WLf+YN+o24HtsvQn76Z/+r/cTKuBmunn5zji64mxZ+PHToO+lTTEQACPzhHUQL/1FZSkVcdBhjwpdnS0RPxLreqqaU3hSiOHhXCNmjmyyIbARuBfYUE",
        "16-true-true-false-true": "KLUv/WAACH0hAKYvrS2gNACOdT600wuDhWtNdmEraHEa33HMAMDgFl6xWIVByoyIyVnZn8YpnEn8iQ+nAKIAngAHBwfX09OzBQUFr6WlxVarlY2NrZWUlK6iosISEhI+Pj5dUlLyiYkJNjAw4OTk7L+/v19dXTEKCspNSEgwMzNrIyOjn5ycMAQEBA4OToeEhJwJCAhuZmZm8/HxfWpqik1MTMLCwjooKOjVapUfHh5uNiYmpjs6Ot7Q0MACAgK3bduppaVl5+Xl/Xq9crVavQgICNPs1tZW7+zsXEREhG9AQMC0bVuANkNDQ29ISMijoaFxYGBgnzc2Nm5BQUH39PScSqWyg4NDNzY2vqysjGFgYG5fX1+fMzIympkPAgLCWVJS0lZUVLyYmBjj4eE1FhbWa2pqGAMD416v16ahobmHhwcvLCyIior24eHhwcDAmIWF5SooKMzNzfV5aWmpr6GhwaCgoF1YWPiuri5+e3vrp6enu7i4MAUFxR0YGJgWFRV1SkrKLSwsOJeXl/2oqCjGYrH99fX1nJwc7jMlJWXb2dndycmJSUhI9PT0+jY2Nn2+kpKSLScndyYmJh4ZGamrq+uqqqrzxcVFnx8fHxsODu5JSUl84+Li+i8vL1xRUdHnm5uby8jI2G1tbeduamr6ysoK993c3BgREbHV1NQuJCTEHx8fNy0trZGQkG61WjkiIqK/trbGMzMzl4GBgZCQsMnIyM4d2c3NzcZisbeysuImIiJ6n2VkZDAxMXtvb+/98/PzdnR0fGVlZd/d3R0KCiorK6t1dHReWlrai4uLHxsbm5ycbDo6ujOVSpWSkurz6Ohon1taWiIjI/vc59DQ0L6Xlxf3j46O+vz5+dmDg4Pn4uLixMTEfr+zs7MBAQFvaGjYZ2dnBwIC4r6mpmb7+fmdioqqz8PDwxwcHH0OgMWoocHoUFQKGAIFUAgASE2tAVECQAATgUXAeR8gRnJnpR8NDYB74p/KfQIa11vJONw5Otlibvr23gQEegDcmDzM5pA+mDBM/Izt3+NYXh/A4wGHyb9L/hgewT/9j+HXw4h5lF5EdERycBnpf3MbZ5j4iD2fLWjcc446vs5CDyNuFXR8TvZrYpy1/Bb634HIGh9M/CAe9ytp6T5LgKlgwQ8mPKX9VA8KFmiBqZ4PKoPt/7RLDoyUb/hxv03L4g8+5JPLcfzRlHHL8i5GWVh78oOPxrMjMCL+CNbK8uS3I9kuPo7hgPnxDyKL0HeW7ZslYPvKPj+jOSzMFTli/yjXYX2ozxtAnagLQ35g1Hpw3sI34uPGtfoBGofjRf2wvXwy/4keP/5x7az7yXrEfnDZf4y2re4HdDeouREN9Ce5OiqgR//sbf7fVs3HclCS+w3G7wYoJQZKrvWRUUXBcEFch6iYY5GHTyrBL7EaKQWWGLi5vQHAv2vvvA==",
        "16-true-true-true-false": "KLUv/WAACFUSAJaedjkAjwG2mIGP2SZvd2t509bBQyBChmJ0bQAWWBajPjhyzdo07O10ygNQL19nVlVVVVXNU2exdubOriRoAGkAZwCj0cjDw+MTEhI8juNmsVgwMDCfkZHhWq22eTzexsbGHxwceDKZ7NVqlT0ez8vLy19cXHg2m+3dboeBgfEEBASORCI7lUptalpaWt6v12vrdLosEolqKioq/vv9+vF4bBQKlTudTgDAJk6ns2UyWQaBQDQ0NP/x8eFgMLiBQCAJCckzMDB4s9lsGAw2MzPzHR0d7vV6+/f7jYyM/MLCgjOZzH69Xvnz+QQAyMjIPAcHh3e73fb5fCEhIa+goOBKpbJdLldMTMxraGg4l8vtXq+XAxE+nU47juNvtVpuYGDQw+EQBQXlISAgXCqVdq1Wy6FQqFgsfs7ZCwoKTk5O/uHhwaPRaNNoNJvN9iIiIj4wMNBCodDExOQdHBwcCoX2bDYzmUwPAgLi4XC4g8FgJpFIJSUl39DQ4AGbGgQEhF8ul96lUilzOBwXF5e3sLBwLBYrICDwHovFmoWF5SkoKNxqtXYul9tut280Gl2lUvXKyspPTEx4tVptHA733e2n06mziorKS0hIOJVK7dvt9nw+35tIJKakpHxERDKosSChIkSABAQpIRvuEA8BAuYxhUhIBE2IvFDilUACkai8Zxz5/LRNqkaSwk/cKfknvOCMoQ8MPXwOaQQLncwnDaO5fPl6Mt13Q6vr4uPGelOGHYIAIB6DPGgq2HhThICxCQAtb3NrgR/SeEU=",
        "16-true-true-true-true": "KLUv/WAACHUSACZdbjggiwEpheAq8TuFnpti3Qdr7DUfnAnU9xwnULLSzCITlo5iQ0FaGC8ns2YSEWpkF92airYzqyqR/V8AYQBfABwcv7Cw4MlksmezWdZoNNFo9IPBoMtksgaBQBsbG5+QkODv+3YsFovj+H+/n7dt25/PJ08mEzYkIyPjDw4O/Hg8dtu2OZPJRABYlmVDmEzmu67rrVars0QiibAsC8AGbWBg8Eql0ne7XZdKpVypVD4+Ph4CAsKbzWbbbLa82WwICAj+fV/P5XJNIpE8PDz+4eHBYRjugICANxqNfrvdejQaZQqFEuno6PiGhgZfLpdNo9Gq1eoPh0Ov1WodCoU4AtPp1IFAYKtUquzxeN6pVGrrdLrc6XQcHBz++Xy6z+frVCp1uVzewsLCpVJpMzAwfBzH7rpuo1CobLFYnoKCwqFQaONwuMzhcCIKCgoPw7D3er02mUwgICAvISHhTqczbMh7Zw0NjUdAQHAkEtnvjYGB8QUFBV4sFvv1esFgsPfOFxcXPzAw4EQisV0u13tXVFS8gICAC4XCZrFYGYPBnE6n9+bxeHliYuKtVqv3arUSiUTv1+u1IyIiPkSoEUEgYEYEEFmUOwDATABAnAfyCyqChtDgBGH4Z4QjGtR7Bhz5P5EuIFTWR2KUfkFhpKwea2+ZZaIPu7NSmDsuF0usDn8ROuU4PmKXiJftEPImOY7f2+TPDBmIf5XCCx76T7cxT7RSsANOBf2RGKlMM1/Gu0nj11/RvjRT9p8DIHfXp+qHUSb4RhiNvEzBnTgj",
        "8-false-false-false-false": "KLUv/WAACDUeAJY/5iQQgB/8////////////////////MwMAAAAAAAAAAAAAAAAAgDDaANgA3QBbtmzZiRMnBwkSZBo0aHzixIk1aNBwgwYNBgAAwLOzs5uamp6ZmTkjI+N/f3/LycldVlY2FhbWfHx8v729LSYmdlVV1UhISO/Zs2c3btwcJkyYqVCh8pEjR9ahQ8ctWrQYBAgQT5gwYQMGDJybmzsrK+ufn59LSkpeWFg4Hh7ea2tre3l5HRUVdV1d3WhoaG9tbe3k5HRQUNB06ND5zJkza9Gi5SZNmgwECJBnzJixCRMmzpAhwwwYMPj393dZWdlLS0vHxMR8cXFxPz+/4+LiJiMj++rqaiUlpQgQvLu7u6ur66GhoVNSUn54eLient5tbW1HRkZOSEj43d3dampqd3V1DQUF9dDQ0Hbs2DlNmjRz4cLlJ0+eLESIkGvUqDEKFCjesGHDDhw4OECAANPS0n56erqmpuaNjY0DAgI+Nze3mZnZioqK9/X1DQcH99jY2FZWViclJc2HD5/fvHmzGDFirlKlykiQIHnHjh27cOHiECFCTIEChQ8cOLCuru6tra2DgoI+OTm5oaHheXl5s7Gx/fX19eDg4HZ2dqelpc3FxfXT09NCQkLXqVNnNGjQHMPCwj46OrqlpeWJiYlSUlIXFRWNBw+e16xZsxcvXo4SJcpEiBD5xo0bq1Ch4g4dOgwBAoQHDBiwra3tqampc3Jy/vj4uKCg4NLS0v9x4sSZDBkyX7lyZSVKlNyjR49hwIDxiBEjtmDBwgkSJJiXl/fX19dFRUWvrKwcERHxvb09IiKi79y5sxo1au7SpctQoEB5yJAh27Bh4xQpUsyBA4cfPHiwAAECrq2tHRUV9c3NzR0dHQ8MDJyOju4+ffoMBw6cx4wZsxUrVk6SJMk8ePD4xYsXixAh4goVKowgbm5uh4WFTUVF9dHR0Xr06LlNmzaDAQPmKVOmbMSIkXPkyDELFiz+8OHDEiRIuECBAuPi4r66urqnp+fZ2dlaWlo3NTUNBAT0nDlzNmPGzFmyZJkJEyb/+PFjGTJkXKJEiTFgwPCCBQv29fU9NjZ2UlLSLy8vwcDAnpqa2sjI6Dx58syGDZu/fPmyFClSLlKkyDhw4HjFihV78ODhCBEiTIAAgW9vb1dVVb2zs3NISMisrKyZmJj++flZjhw5lylTZixYsLxkyZJ9+PBxjBgxJkGCxBcuXFiBAgX39vYGHqiQ8//rNfD1ORD+/xE0/zyBYDAEDgoGQ+AMjvnAYQMGDRx+CJ6QOAFkCg==",
        "8-false-false-false-true": "KLUv/WAACKUXAOYsnySgOgDkWO9cXeZcMeOKBiatpG66bENUnCmCJsUmKIqiTRLrG/2TAJcAkwBbOzk5HRQUNA0NjYWFxQ8PD67rvr6+LioqemVl5YiIiO/t7e3m5nZYWNhUVFQfHR2to6Ozi4vLIyMja2hoLCEhcUNDwwgICAMDA23bXlBQsICAwNlsdlRU1Dc3N3d0dDwwMHA6OrrPzs7W0tK6qalpICCgZ2ZmRkFB2cPD44qKit/3XUFB4YODgwkICA4ICBgAACD39fUNBwf32NjYVlZWJyUlzcPDMwwMzMbGhoODQ0REhKqq6p2dnUNCQj44OLidnd1paWlzcXH99PS0kJDQNTU1p6Sk/PHx8cXFRdu27/vCwsI+Ojq6paXliYmJ8/Hx/fb2tpiY2FVVVSMhIb2zs/PLy8skJCQTExMJCQkbGBgwMDCkpqbOycn54+PjgoKC19XVjYaG9tZWJqysrH9+fi4pKXlhYeF4eHivra3t5eV1VFTURERE39zcvLKyckhIyBgYGP+lpaVjYmK+uLi4n5/fcXFxk5GRfXV1tZKS0j09PcfExFxSUjIHB8cUFBSu666uru7p6XlkZOSEhITf3d2tpqZ2V1fXUFBQDw0NbWNjs4qKyiAgIBAQEC8sLBwbGzspKemXl5crKioGrq6uh4aGTklJ+eHh4Xp6ere1tQ0GBvbU1NRGRkbn5OTc0tKyiIjIGRkZp6ena2pq3tjYOCAg4HNzc5uZmZ2VlTUTE9M/Pz/LyMh8cnJyR0dHa2vroKCgT05ObmhoeF5e3mxsbH99fS0lJXVRUdE4ODizsLCYmpqemZk5IyPjf39/y8nJXVZWNhYW1ktLS/v4+JiYBEKoYUYrpBDiZ8wAUCkhYBsSYIAKGAYl8AgaiiE0BEcAnfjvAwuWYGVD6hJJn9TlQ06pAHJMXHuoYNb/Ouf0E5m5Sen4deekMHzXRY77MEpuKt/cPMF44oRySEf7dH1YZMBGuIt6+zWv/uh+yMwnfv78oWnq/Q==",
        "8-false-false-true-false": "KLUv/WAACC0bAIa4zS1A1AcAOImsNsBrDfBaA7zWAK81wPMAAAAAAAAAAKB1zCt79aXk5UspoWwT+T++AMIAvwCVlZUjIiK+t7e3m5vbYWFhW1lZ3dTUNBER0Ts7OylSpJgDBw4/ePBgAQIEXFtbOyoq6pubmzs6Oh4YGDgdHd1nZ2dvbW0dFRU1EhLSPz8/29jYiBAh4goVKowAAYJ3d3d3dXU9NDR0SkrKDw8P19PTu62tbTAwsKuqqmZiYnpoaGgdHZ1jYmJI3rBhww4cODhAgADT0tJ+enq6pqbmjY2NAwICPjc3t5mZ2VpaWkNBQX10dLSPj881NTWzsLAEY2NhYf309DRkyJBx4MDxihUr9uDBwxEiRJgAAQLf3t6uqqp6Z2fnkJCQDw4Obmdnd1pa2l1dXU9NTa2kpNSjR49jxIgxCRIkvnDhwgoUKLi3t3dYWNhHR0e3tLQ8MTFxPj6+397eFhMT++rqaicnp4uKim7cuLEKFSru0KHDECBAeMCAAdva2p6amjonJ+ePj48LCgpeV1c3GhraXFxcS0lJnZSUNBAQEAwYMB4xYsQWLFg4QYIE8/Ly/vr6uqio6AEtWgwCBIgnTJiwAQMGzs3NnZWV9c/PzyUlJS8sLBwPD++1tbW/vr5aWlomISH5x48fz5gxYxMmTJwhQ4YZMGDw7+/vsrKyl5aWjomJ+eLi4n5+fsfFxU1GRnZWVhYKCspEiBA5R44cs2DB4g8fPixBgoQLFCgwLi7uq6ure3p6HhkZOSEh4Xd3d6upqe3l5TUVFdW/Dx8+liFDxiVKlBgDBgwvWLBgX1/fY2NjJyUl/fLyckVFxfv6+oaDg3tsLCQvLS0tJCR0Tk7OMDAwn5ycLESIkG3YsGFkZHRPT880NDSvrKx85MiRefDg8YsXL4KCgsbBwfnl5WUTE5ODBAlyjRo1RoECBQ8PzzMzM6uoqGzEiJF37NixCxcuDhEixBQoUPjAgQPr6ure2to6KCjok5OTGxoanpeXNxsb283NzS4uLpeUlAwECJBp0KDxiRMn1qBBww0aNBgAAADPzs5uamp6ZmbmjIyM//39LScnd1lZmYyMzCkpKRcpUmQdOnTcIhOoYOL/IRP1AZDbLAcQ/v9nBHBwvwNxnC8mOgytx/jff73n//779GOHABgZ",
        "8-false-false-true-true": "KLUv/WAACN0WABarmSmg+sA9NPdmsWPOFXfcIW4MXbK7apZFnX6hqT55WV6WT+mZmZmZmZnpB4sAkACNAFTq4ODgdnZ2p6WlzcXF9dPT00JCQtfU1IyCgnJHR8cTExMrKCg8MDDAx8f329vbYmJiV1VVjYSE9M7Ozi4uLouIiHxxcbGDg8MGBgZ/v9+1Wu1Wq/XpdApwXV3daGhob21t7eTkdFBQ0DQ0NJ+cnMzBwbGEhMQJCQkLCAjc7XbHYrFXq9WlUunRaDRra2t7eXkdFRU1ERHRNzc3q6io7OHhMQUFBQEBweXl5YuLi/v5+R0XFzcZGdlXV1crKSnd09MzDAzMIyMjZ2RkREZGTkhI+N3d3Wpqand1dQ0FBfXQ0NA2NjanpKQsLCx4vd6z2ayiouJ9fX3DwcE9Nja2lZXVSUlJ8/Dw/PLygoGB8cPDwwcHB9vt9uv1OjUNFxQUZGZm3tjYOCAg4HNzc5uZmZ2VlTUTE9M/Pz/LyMhcUlKyhoaGp6fnk5OTGxoanpeXNxsb219fX0tJSV1UVDQODs4rKyt/fHxcUVExAwPDPyYm5oyMjP/9/S0nJ3dZWdlYWFgvLS3t4+NzTEzMJCQkEBAQIyAgHBAQMJfL7ezsXFJS8sLCwvHw8A4AnJycQ0JChoaGbmlpeWJi4ubm5o+PjwsKCoKCgl5ZWTkiIuJ7e3u7ubkdFhY2FRXVR0dH6+jo3NLSckhIyBYWFpqamjs6Oh4YGDgdHd1nZ2draWnd1NQ0EBDQMzMzm5iYvLGxcURExJ+fn1NSUn54eLient5tbW2DgYE9NTW1kZHROTk5s7CwDAIC0tAQMaAxigAJS2ihxImsB4AShFWBBxx5matt/4h8DMnj45at+4n7mJJGjLfk3Y+vx0Cm8XNAv2JwzLkf6//4F2BFw9wfF78Kxhx/BlyvchwwL78Mo4fQYwxFiE6j6G0cO2W7K7EHKPal8+g3hHf8/F7joFFV",
        "8-false-true-false-false": "KLUv/WAACGUXAAZsniagOgAAwzCD1eaSJEmSJMg0TBJdMeOtLrtzCmfx4se9l6Z5LZjzB44AlACUABcUFPz6+npqauqjo6N3dnZuaWn54+PjiIiICwoKrqen99zc3Gtra4uJiY2FhbWTk9NCQkLX1NSMgoLyxsbGDg4Oy8jIXFJSMgYGxgsLC2u12llZWTc1NR0UFPTMzMwlJSVnZGT8fd/9/Px2Xfe3t7fNzMzu6upaSkrqo6Ojd3Z2dnFxOSQkZAoKig8ODgJeXl5TUVGdlJR0T0/PMDAwj4yM6Ojo3NLSMggIyBMTExsYGFxeXg4JCXliYuKDg4Pv7e1NR0c3GxtbVlbW0NDQNjY2p6SkzMHBMRAQ0DMzM5uYmJyRkTEDA8Pb7VZTU/PJycnCwsL//v6+u7sbDg7us7OzqampkZCQ5uHh+eXlZRERkSsqKs7JyZmFheWPj48lJCQCPz8/CAgImJiYR0ZGrqioOCEhYVtb22RkZFBQUBcVFY2DgxMQEHBra2toaOibm5uAgIDj4eEdFxc3GhraX19fV1VVraSktI+PzzExMf+rqqpOSkq6p6cnHx/fdXV1Y2Nja2lp/fT0NBER0Tc3N6uoqNzU1HRQUNA0NDSfnJysoaFxQ0PDAAAAp6enlJSUNzY2bmhoGCsrK3t4eBwRETEBAUFYWNhXV1ckJCRfXFysoKBwNpt939d1XS4uro6OjiEgIB4YGNjV1XVUVNRFRUXn5OQMDAyUk5NbTU2NiYnJwsLihISEsVjsq6url5aW/vn5ubi42NfXt52d3W5ubpeVlb21tXVUVNRGRkYPDw8LCAhUVlbu6Oj44eFhXl5eWlraYGBgW1lZvbS0dEKo0YVUmEIKCRTGWBAAYLcDABLoFFAEKAFDQBLIhJ+ixj8fgTLYQiIkQxuYQjf8gRdcHY4hdwB5zSZSn+gYuoCn1Ec5N7NhBIfyF9QdpxGdNbn4MMzg5sYNEpUTd+WDJf0vtFxjPtd6KeIcXX/u3wc=",
        "8-false-true-false-true": "KLUv/WAACEUXAMZrnSagOgDkWO9cXeZcMeOKBiatxdPMe8O6imnTCE0Ml4A1SJKM/f//P40AkgCTAAQEBLe2tn56enpoaOibm5tTUlLe2Ni4oaHhgICA4+HhHRcXd1pa2mBgYFtZWc3ExDQQENAzMzOfnJysoaFxQ0PDMDAwk5CQfHFxsYKCwtlsdlVV1UlJSff09Pzy8nJISMgVFRV/33c+Pr5d172trW0yMrK3traGgoK6qKjonJycW1paBgEBeWJiYgMDg1xLSUl9dHT0zs7OLy8vi4iI4ODgzMLC8sfHxxISEhcUFFRWVu7o6Pjh4eGBgYHn5eUtJye3mpra1dVVUFDQNDQ0o6CgvLGxsY+PzzExMZeUlIyBgfHCwsJarRYTE/PIyMjBwcH7+vquq6vbzc3tsrKyqKiojYyM1tHR2cXF5ZCQkCkoKL65uXllZWUPD48jIiIO9/T0HBwcWFpa/vj4OCIi4oKCgmtra4uJiTk5OT00NLSNjQ0AAMCrq6ufn59nZmb6+fltZ2f329vbZmZmd3V1PTU1NRIS0jw8PP+joqIuKio6Jyennp7ec3NzYWFhY2Fh3dTUtJCQ0DU1NaekpLy0tPTPz88yMjKbmJickZExAwPD2+22tLRUUlLyxcXFCQkJubgCKioqd3R0DAEB8cDAwNfX11VVVSMjI1tYWJyQkDAWi33f13VdLS0tDg6OHx4eFhAQmJWVdVNT00FBQdfU1Pz7+4ODgxsNDU1JSamiomIEBISv1+upqamPjo7e2dmZmJi4t7c3HR3dbGxsj42NnZWV9dPT00RERA4ODgcEBExOTs7IyHhhYeHd3d3Z2dleXl5TUVGdlJQUQ6jhhVSIQgoJFEYIAmC3AwASCBVQBCgBQwASyIR3DDX++YE22EIiJEMbmEI3/IEXXB2OIXUB8WUVkZy4WLiABGtFOfeGi3q+5C+vO1IzOjR589PEyK3Bt+MRnIhvMxLW7YXONYmWLo9Nn5zXX+rvAQ==",
        "8-false-true-true-false": "KLUv/WAACA0VAKZmjjLAtgEAAAAAAISAKoxURABACLk5Szs70zp+y96gS8j5riEG4pTvD09PTVHseAqOvqLgZHwAhgCDAPf09KSkpAwCArKFhcUNDQ0TEBBcrVbn5uZmY2O7rKxsLy+vsbCwhoKCOikp6aCgoHFwcHZxcbmkpGQNDY0jIiJGQEA4m80OhUKHv729jYaGtpiY2O/7TkVFteu6FxUVzcPD88zMzG3b/vHxcUVFxQwMDA8MDEylUl8ulwEPDw+AgIDr6elNR0cnJSX10tJSTk7OMDAwm5iYzMHB8cTExAoKCn19fWpqao+Njc3FxUVDQ7OKisohISFfXFzs4OBwQUFBXl5eW1vbZmZmf319nZWVdVRU1EpKSgsJCb28vGxsbCwhIXFCQsIAAAB2dnbDwcGdlpa2tbV1VVXVTU1NGxkZBYGBge/t7V1XVxcWFjY1NTUTE9NERETv7OwcExMzCgrKHh4ex+NxbW1tMjKyu7q6np6efn5+trGxmYWF5ZGRkTMyMn43N7fPzs4GAwNbS0traGhoHR2dk5OTOzo6pqCgGBwcvLu7Oy4uzsrKaicnp4+Ojvbx8bmmpuaVlZVFRETGwMA4wyEgID44OBiLxf58PjcajQsLCwsICDydTlcqlRcWFv7392dgYPD1et3pdF4sFhcUFJyPjy8gIGCpVHoymby5ubmlpcVqtd5sNicSie/7uq4rIyNz27bRaHQkEjkhIeF+fn7j4eEtJyd3dXWFhIQ0EBAQCQkJk8l8OBweNijAMiIKBhFkBUrgBEbAhCb+kaCH/Q458iv/AgDW6gUEAK76acfgGIKYdzFwwIDN5sexgMGHDjRF7aENjXq4W5h2O3fdMu6r3/I0phk/3ceUxobxtYkxIy4qm0v2bxc/yu8gV1E=",
        "8-false-true-true-true": "KLUv/WAACC0bAIa4zS1A1AcAOImsNsBrDfBaA7zWAK81wPMAAAAAAAAAAKB1zCt79aXk5UspoWwT+T++AMIAvwCVlZUjIiK+t7e3m5vbYWFhW1lZ3dTUNBER0Ts7OylSpJgDBw4/ePBgAQIEXFtbOyoq6pubmzs6Oh4YGDgdHd1nZ2dvbW0dFRU1EhLSPz8/29jYiBAh4goVKowAAYJ3d3d3dXU9NDR0SkrKDw8P19PTu62tbTAwsKuqqmZiYnpoaGgdHZ1jYmJI3rBhww4cODhAgADT0tJ+enq6pqbmjY2NAwICPjc3t5mZ2VpaWkNBQX10dLSPj881NTWzsLAEY2NhYf309DRkyJBx4MDxihUr9uDBwxEiRJgAAQLf3t6uqqp6Z2fnkJCQDw4Obmdnd1pa2l1dXU9NTa2kpNSjR49jxIgxCRIkvnDhwgoUKLi3t3dYWNhHR0e3tLQ8MTFxPj6+397eFhMT++rqaicnp4uKim7cuLEKFSru0KHDECBAeMCAAdva2p6amjonJ+ePj48LCgpeV1c3GhraXFxcS0lJnZSUNBAQEAwYMB4xYsQWLFg4QYIE8/Ly/vr6uqio6AEtWgwCBIgnTJiwAQMGzs3NnZWV9c/PzyUlJS8sLBwPD++1tbW/vr5aWlomISH5x48fz5gxYxMmTJwhQ4YZMGDw7+/vsrKyl5aWjomJ+eLi4n5+fsfFxU1GRnZWVhYKCspEiBA5R44cs2DB4g8fPixBgoQLFCgwLi7uq6ure3p6HhkZOSEh4Xd3d6upqe3l5TUVFdW/Dx8+liFDxiVKlBgDBgwvWLBgX1/fY2NjJyUl/fLyckVFxfv6+oaDg3tsLCQvLS0tJCR0Tk7OMDAwn5ycLESIkG3YsGFkZHRPT880NDSvrKx85MiRefDg8YsXL4KCgsbBwfnl5WUTE5ODBAlyjRo1RoECBQ8PzzMzM6uoqGzEiJF37NixCxcuDhEixBQoUPjAgQPr6ure2to6KCjok5OTGxoanpeXNxsb283NzS4uLpeUlAwECJBp0KDxiRMn1qBBww0aNBgAAADPzs5uamp6ZmbmjIyM//39LScnd1lZmYyMzCkpKRcpUmQdOnTcIhOoYOL/IRP1AZDbLAcQ/v9nBHBwvwNxnC8mOgytx/jff73n//779GOHABgZ",
        "8-true-false-false-false": "KLUv/WAACBUfABYroC+wYBMA/FZv+fny1Onz64selsfdp2jcTfn8h4VTwFRtAh0RIDAURQJRRHW+HDG+D5gAlACPAFdXV6uiooKGhvakpCSzsLAsDw/PS0pKLCEhsQYGBpaWlsfDwzMVFdVWBQUFMTGxFxUVGQUFZSEgIG5ubg4CAuItKCiok5OTv7u7c1RU1J6cnHBxcf3n58fRaHQfHh7qJwwMzDc2NtzQ0LADAwMVCoUGQEJCno6Ozk5OThuNRmtCQkLAJxYW1nd2diwiIrJVQEAgAAqFAoAGWVn3yMjI5w8PDx0WFrb1zsnJ2ampqePg4Pjj42M/PT09Pzg4aC8vr52bm7uVlZVramrWwsKiNjU1fWZmxhwcHMvAwMDJyfnAwEBvbW1tS0tLXVhYeHt7OxQUlGVkZBYJCenGwMDYqqmp+b+/P2tpaS0bG9uZmJjs4uKyFBQUlYCAIEBISOiuqKhYBAQETEzM8/HxOfdWR0fHx8XFeWlpaUlISGxsbPZeRkbGu7m5eSscHNw9PDzurQ4ODomJibeRkdGGhIS0tbXdLy8vFxcX9xYWFt5ERESblpZ2JSWlW01NbW9mZubt6OioBwcHY2NjKSkpGxERcZ+dnS0NDU318/M7GBiYfXx8tqur60BAQFdUVDQZGdnq6endOjo6q6GhUbMCn5WVlZ9Op5aSkrpNTEy+uLjosrIySUnJ29nZ/YiIiI+Pj5eTk/PeGyBAgBMSEvrr62sbGxvf2dl5Hx0d3RkZGZubmwcEBLRUKjU0NPza2trQ0FBmZub7+voEBQWDgoK2p6fnnpiY2MvLy+fl5bmqqmp/SkrKvb29OyYm5o6MjHxdXZ2fnp6m0+mlUunKykqAr6hhscBIFBANQITBQAoAQA3tARGCAdGI4ESgCYzOAeOGNekTID9z6jGY6LjEcfL3dasqD8Z9Si6Cx2Pl+hD/df9BykiJjVpGoeOwi8cVUuwTg+lHyP8qx+UnyudCRSAv8obd+DB0GYyJcfh9bYTh9fKX00jjl3sY4Sl6OHpcOx1fPQlPG6x9or+rPI5Z0yylrJEfLPk4tLL2kZNXPglidAeBNA57tYNmB/AL8Iu1zTUivsv/+mvfwR5xfJzJ8rMA9f+93H8To/KDuXHYohaJl6VvOIjP/40cN3wNI+5BPrB8PpKPIf98SLbjuMZjfr92/yWqP2AcgePKm8w/KYw8B1l8Kv9/HI3fcMfFLv8d3Wdt3E7UHWS+i8bzI7kY1NqIGcknNANU21Z/m9HuYXr4+bbR9N+CSiYEvDgRJZmg2PGoqDLfs4AacBjJhQGKgK+XGTGT1gbbAQ8A1rHdd0g=",
        "8-true-false-false-true": "KLUv/WAACLUaAIbkhDgAeQL876qKu1f9q6e+hLI01qagVUoaQsLOreO1t+hWnbWzifLdU7dmdvW8E9n7u3vT/u7eKaWfAnAAcgB3ACAITk1N3cfHp0VERPjg4ODGYrGIiIgTEBB0rVbj1+tFo9He3/dxrfXp6ek6OjrNBgYGZVk+ICCgRVHkMAxvrTW11j4Mw661sud53/ctLS2dhoamOTg4eBzHC4PBak1JkrxOp2trLYMgeD3P+zzPq16/9zZzcXG9qampX15e2MHBgYSE5C0gIMDW2juO4202W2tpaV1JSalbWlr4MvPLsmyWyWQAAAAXRbH5+z4sLKwbGRl1SkoKLywsbGxsnCTJ5lwud2tth2FoZWV1ISGhPjk5YQUFBQsLiyMgIPS9l2+32zsnIiK6i4tLV1RU8P34+PDw8LhAQEBv0zT5b76JiUk/PDwwDoe7uLh4QkLCz88PY2Bg2NjYPCQkpBkYGNg0zTcPDw/fmJiYn+fZ/EtJSTUODg5PTEywsLA8IyOj+e52u07T9FBQUD0zM8MXBQXlFBQUXVBQwLPZLCmKot/Z2WkQEJA+FRVV5+Tk/CiKJiUlvbmrq+tOTk7NEBAQRUVFW1tbQUFBV1FRaQkJiWdlZf3o6KhXVlZ6enp+dXX1oaGhm5ubhoYGvlVVVe+RkRGWkZF5R0dHVFTUNTQ0+s3ExPSampo+z/NHQkI6DAxMc0lJycDAQICpqKEtIGeCKYQxDQtgDMBMDXnyAxAQGCRUTpAKVYjRPQPjCMCvKn/XZdo6mOCJwvfrONvT6kHPDJZ9i3/0fxSjiLeFBU0+IXjIdICCK2eDZY1jHywfZ36qcPyUbO8yWJLjiPFu2/uQ6IlDhF+BrXHAIbSDZVxPfAeMg59zxd4O6Hyw4EB96joO82K9+aGtVK7+QW4T5XjccRuDSg+adHMY1aq9OSdx9jjr7dMm+36rOEfZIzCe37KMNm55kkrN/CACZ8WhmeNsa7WmyFtmj+jLoRtnrF79lfXPoIf97+RG2Hd1sDHOjDcYA2JQYX9Xdl/L1eMIa14Du/RmyB1TOBuvLZCPBf/T5MV8CxJPTt8Gb1c6jIOTgzJAVGWdx04JZNqhEBnzlnaQaiGEj1zK8jmdK+O7D2bmYTWo/QEy6C9g",
        "8-true-false-true-false": "KLUv/WAACJUSALZdcDkQjQGAwuLFCgoLfiy8xx/pzsnn78Cc3fpj1f8L/61Y+Tl95hVRDCZkdk3m9uScyKnYrE05s6oShw9fAGQAYQBdKpVGRkZ+YmLCp9Np506nY2Bg8Mlk0m02W49GIxERkXdd16VSaddqtbZt32g0+rquLRKJssViwS8ICMhHRET48/nsdV0zh8OhAGCM8RsQEPBEItFjsVjnSqVCwRgD4J+RkeEDAwMNAQHxVCrVgUBgo1CojMFgTExMHgMDwwUEBFqn02WPx+Pg4PDRaNR9Pl+fTqeSkpK/uLhwlmWbgYHhnU6n73a7NplM+XK5kJCQfEVFhVer1b7dbgoKCr9cLj2XywULCwv9CAgIfjweu9VqZY1G8xhjT0hI6N/vl0EgkIWFxRMQEHixWGwWi/UdHR1+cHDQFAqFgoLi27b14XDYq9UqZzKZ931/Y2PDCwoKmsfj5c/n47rusyzrQqGwVSrVyclJ+O31eu+dQ0JCXkJCwqFQKA6He+/88fHxDw8P3mw2ezab0Wi09/bw8PiGhgZnMpktk8nyZrNxuVyfc/bOoVCIg4PjXalUNgwGS6VS7x0MBjU0NN6RSGS/Xi8SifQeQKjhMAGgAARkAqAoxwOgDgAENRpyCyiKoCFoeIJR+GcERzCC1HsGHPmuWVuqfaDIWuJgbDwWV8r6QJIPs/scmdenFs1yjLwvjv87T/QfjtGvtLImOPaMyAPpT2oMx0FWbL6gyOBJ4Id+rf5WNXIR1Nf/z0ZS0OBfCtwBFPsg0dqv2Nd+9McAhjmjig8BLQ==",
        "8-true-false-true-true": "KLUv/WAACH0NAOaTRilgFwB/rfvAeUjo5ucucGAak9+sisMZX7g6l2qS3I4Vpn3Lo0qpR8j3PjoAPAA8AAwGw4PBAIfDXRRFVyqVMAwPgqAppft9nxxtNttPp5MlEslSSsE555jJZK5QKCwQCHbOCUopPynllAF3uVzWaDS7ewqFYoPBsNvt3mq1XGvd0Wj0SCTiQqGg0+m+Wq2MwWBCodAdDocJBEIul3sqlbLFYlmPx/Ms1jkcjjcQCHw2m/nz+axKpXoYhh7H8bFYzJ1ORxTF11qdSCR6vd5fr5c3m82aTKZfLhcfDocFAAA8Hi9y/O12OwqF8mQyea1We6lUMgQCoZTeS6PRTiKR/Hg8ZDLZ3Wg09l4EAgGDwW6RSHQQCOTFYnEvK0aooS0AAxFBsKwVAcAOACDQAHIbhiGoCBqGUBEFVXCEG8EIJsZ6Oxz5f0U+kqERchhJw95vZ5H6NFIfds8JDBker+5/5an5R/aHTo77p7ZbWRHoGL8mHQ8s7GvYcVljTNOrWzSG7OxabfLDTPkP4dRDmQVEZO37A1LhLQv0736IV1lyv1ch+DkcKdZytjeYFFJg",
        "8-true-true-false-false": "KLUv/WAACN0cAKaqozCgQAMALK3ampk7yzW1LhuW8WFDMklfCOEIImJjwhkMNdsfuAgBAIAVVIoBEd5//wOXAJYAlQA9Njb2n58f3tjYUFNT66Wlpbe0tPDDw8O1Wq0BREVF+1VVVbyyskJISNjv6enhjIyMW1BQUFZW1kVFRUdBQWEHB4dbrVZBQUH77+/vbduyiopKYGBge3l5fWdnhzEwMK5hYWENBAT0kZERZmBguFQq1dPTs/n4+D41NcUpKSk3ISHh2tfX11paWs/JyWELC4tLQEAQgAogeH0cHByuqKg4PT3t88vLS2NjY7Oxsd3IyIg/Pj7q6uq6bdvX1NQwBQXFHRgYMDU1bUNDw2dlZbGLiwsjI2OjoaF9aGiIPTw8roGBgZycXEdFRZ2GhoYnJiaugIBAaWlpHwsLixUVFfvs7OxCQkLMwcHx9vbWLMs+JiaGIyIibkBAwOjoaA8ODv7q6opZWFiugoLC4eFhEJmZmX13d/enpyfu6Og4OjpqExOT88zMzOXlZZ9lWS4pKbkICAhkZGTn4eHpi4uLs4yMTGVlZdPR0d3JyYlJSEjExMTu4+PDGhoazNznycnJjouLe1NTE399ffXi4uK7uroYBgbmLiwsREZGNhwc3JWUlFhEROQeHBzo6OhcGxER8VxcXI+Pj93W1nYkJCQGAQHBwwvX0NBQQUHBBgMD8/Pz662trU5MTOzs7Oy9vb28vLzNzU07O7u+jY3N3NxcFxYWYmJiSkhIkJKSWlparq2tNRMTk5WVFSUlpZmZWR8QEPCSkpL/Oygo6NzQ0PD5+dmQkJDt5ub2pKQkDgkJ6TMnJ2fr6eldSkqKHR0dqaio+ubm5nw1NTX7UFBQfHJykpaWdiIioj4ERICHqHGdwFkQDEGASQUPgA4AzMxsABJDDCDICFxCYIsgRXDxij4A47jt2WSwP+AgUfoaHtfr+8pLeVHISKlgnDvQswlO1VvU+3uAevquJK8XC8KqLxopqNIHC3UclYPYgcM5UgJ9z8CDRbS/idM49sAOs1zulwEZTDisfqjgBPVp/ABmrH4i2xj6H4f1Iz+KktdIfFkbC/dkHNpidCXXyG6Q7CgL4+iRWtY3Fvev0RHN/L2+6ubhsOPojlsd0Y52+OmHDJAfI3Bw2YeniI/kjPo4W8DNEbZwXtz8Sf5CbVEnXY7XBhXONNThl/2Zi7LTkFpiVVYwxD9wFmihrAvQaTyvA43BQSgA+Yck",
        "8-true-true-false-true": "KLUv/WAACG0bAMbkjD3AwBEAiFYR/ZJtshQsYxp4l+aFkDmDE/qmnVyBODp2ctZlL4YzzZIjh90XeVWYF0rIkClemkxEyEQk+d8HewB9AHoAx+ORd7vdRUND+9PTU8vIyPDCwoKPj89LSkpaQUGBi8XizcjI+MDAQKuqyjqdzszM7G3btouLCyckJOjo6DwkJKTXdWVVVaMTExN/Pp8tFAoZh8PdNE3JyMjOsmy3tLTwuq7X5/MFiNbU1Lyjo6MLCgr43m63AGmaAkgD7GdmZhoDA4OXy+XKysotLCwaCoVyMBhkY2M7FhZWMwQExNHR0ZuCgoIvCgrKIyIi2ul08u/3u2tra6+qqmocHBwuKio6CwtLS0hIMBKJJCEhOQMDQyuVSu71emlpaZeSkmoaGhpuaGi4QCBwaGjoKSkp7eDgwB4eHkdAQOjNAgICl8fjXUVFpR8eHp7L5ZqIiIivrq4eFBTUIyMjHBAQcBMTk2aj0fgWEhLii4uLqampNwgICIuIiPzr66t/fn64oqLiQkFBvTk4OPgaGBhEz8XF1T09PW3b3sbGpjc2NrjZbMbExJyZm4fDYVtb27OyspqHh4dZNtGzs7OdnZ0DAQExMTHd3NycSCS+q6trbGzsSUlJYWFhv5WV1dbWlpqa2sfHx6moqN7U1NQwMDBRUVHvsrKyLy0tOTk5PScnp/nNYmJiR0JCaj44OFBSUnrzBQMDe/PLy0u/vby83icnJ0xAQGBkZJRMJplM5ps1NDS0tLQegJyowang3ARCSkKoAGAKgEBN3QHiGwwQGEbwCIEtgovAouV6AOPY9/1MIDYDHsQ4Tv06IsA9PwOMJIKLzFbOJhps2jj8qLVCinaw7cZBJ67nsAQqqhhXAg6wWw0mnVJ7nHUdovn5wGBSx/Ef1+qUN5nC1AbbIP9ExqHrDWv4aEhbZQaTw/uNDl9f0C2Tj7McG4k30o8hcBz/AMUC89W3f24aqf7zL/xnR4NVP6XHKd/h5b6MOMX/HCmOc+Z6ERF5VX0ov2aOOwLHtfa4z7vPOPwQjqVG8G9j1ZvOn9w/9KhljnH4naC3EThKcsLtIv6XEX7ZONLLRxwR/j4f0RdL02Ea3mzOHPWdLX71M3kZQDnmBvIvQX3SXV/ov6xSpgbm3FLy7/OlSFxQRur7o+yAJ4D6TdEfKAE=",
        "8-true-true-true-false": "KLUv/WAACN0RAJadcTwQoZoAEGMRY+QsYlEURVEUQ3Fn+8U43IkxxgIIWggXagKZpAAAUxdsAkE5qVUBAEBExh4EhapWBVP+9wFjAGIAYQAajYODw1utVufxeC0SiT4+Pt6bzWa/Xi8GBob33W7XoVDorVQqHh4en5CQ4Mvlsl0ul4KCwk+nU4/juEEgkDtzcHD8wcGBK5XKbrVabyaTmREQEF6WZc/lcu3xeF4KhRIAgBsUr9VqXSgUdqlUGhkZeZdluWez2cTExGezWQcCgU0ikURERL6hocGhUGjLZDIJCYnHYrH++/0ahuHXYrHMISEh78/ns2OxGAQExF+vV/f5fD0ajUBAQH5hYcGdTmfDYLBXE51KpV4MBqPT6f7z+Xi1Wm2bzXZxcfECAgJeLBYbhUJ197uu61QqtWu1moWFxQcEBDiRSOzT6QTD8EdERLhUKm0ajfZuNpuKiorfbrc+HA7bZDK9l8tlnud/eHjwaDRKQRHu7O7f6/W8ORxOR0fHy7L8cRw7DMO9sbHxBgYGnkwmm8ViMZnMx+Fw3hKJ5NXQ0PiCggJHIpG9Wq3eO51ORkbGExAQ+PF47GAw+CqVyieTSd9uNwwMjB8YGHCj0Rg0oNGYUBIhExCiRDfc4BBpqDEc+VUPOMQkUD78LIEHa+a4zBngZowRsjz+gwDLgA5pRVs08BWAth87kCJkVuZmHcmsjryDsgk+SSL8ADArkWzuwgqM5XwDPqciPa5F8QtY5gVAZjQ3QvJNDVhgoUEH8wY=",
        "8-true-true-true-true": "KLUv/WAACN0NAIZZWy5gdwAbrY0UE+NPzDRCAmr+7Tob55Sy+a1Dz439VN2sSqvi2rqIYtnOVIL8IdMPTgBRAE4AGo3GDQZDLpd713VdIpHswWDwvu+zLOvneW4AAIDD4f50Ormqqq7r/uVycdM0c2yz2d5kMnkkEtkCgSBu2/bXdfVCobC11uX3fWDO+csBFsvr9XqPx+MKhaLX6z0Mw76uq8vl+k6n4yiK8ni8T6VSXqlUNoFAaLVaz+FwPJFI7DAMd7vdv+/rFApltVr9ZrNxBAKh0+kehUL5ZDKBYfgDon/ft0mSnM1mLxKJPE3T8zxfa+2ZTEYmk30oFPJGo7FFUSRJ8nPOjsFgYrHYg0AgZzAYYRg+i8UaxxEGg/3n8/HFYrEDgUAcx69SqdwSOWZZ9g+Hg4uiuEEQLG+327dtu67rm6bpYRjuWq32pVLJIRCIqqpflqVrrXfO+f+fRCL54/FI0/THcXQQBGk02o9GI3c4HCiKvigGJ6CRjMAIkmA3kdtqkElBDjiyIgCxhwaTz0ZI/kA0Y5j5SXM6+dDJjE6/inxQhxCadfSjs0+dnCv61dMvnZsb4T6PTYNIkxqQGhAW",
    ]

    private static let references: [String:String] = [
        "8-false-false": "KLUv/WAACIUrAPpWBBRCQOZRADGeUmEU/R1s//v3ZoHrEYrDpZJ8X6FikZ8MO7tDST6zYld2I3pgbzWJLTSslBidogTDaaiTyJSSdkr2Tj8FLQEzASgBQYfhNyODNtiJKBppFuLhAleuunFmQ6PGvuGWQaMdgL4SWXQgEJFehB2lxVPHQRDwVEvY4VdN2XL42VxxevqIAO5fAlWegbCapkFxt/EqWNBn0Oc/GZkc2K65EBAG28kIp/YwVnxn0vXXzVnNTs/OwoBEG73e3j06Pbdn3lpsGWUS9AOqqk8yLXnLBoqBYC9pM6A5RJdeqqn1F5hSCHFnWz0YogFctX1blPLMwmPQTOwXXw50g6XUE0hK8nbNfei+NhK0J71BC+mbRtZfNp+pydnOsDxNjFp7dqnp6Zq9iInYdlRjuqyJ+cghkre+396eDVmbyFiT1jAl/Cjiz981VXPea1DWZkdh8dBJTmm/OtPT36uqac55L4tVh70iKaYXEAt80+veqj41p2lOA7pFjPVbK5MHM4zVuNFUWDt1/qTol/v8DyAsW0kVO+1mwuyltpL+Colx3VZbNK3CV/VaecmD6erCkNI+07LqZgq7P+rqct+Qz50o24gSFZoNBNlHYRHwNwhUs3q06MQmA8aBRtFi6rO+lDwertAT3GZOUs2UY/GuxeW+oDDPmiVbSN6cXnNT8MwqpLtx7GfEBjOFTNPNMR8LiuSx8GciDrvJhoDRyw4ofmgFdV+sqjm986XIzrMhQqulhb2B5gB34ba142F3QYJAl/iw/OfTPQ6qcmX2dgIdW7Ryje6FU1muwkE6TvL2Dzs4fSFC9KGgBLj7qmnYdpYfYHpEW/KtqIQOx74PVRDtsDsr2mmC3MfMp6tvnCA79g4SbpoCWdcXeArgQJfNjLhc2FXwtnSIC8ivagbRsk+bnHzYApGASLBBOGBqsCviBygCfWVdCXi2Fy8iem654Z9JUx7/YDXn55zeLqLR6TZLwUcDIH3IDkkD2x7ClLqLifRFJdbXNatp/oXN2VqceVpuwNpfCZse+5xtRvbSghF6nRJ7MOIAF65tHpnWdsNC6i2n4QPwn6+/dK/Kzb6S7KFFENXe6mU6rL6ZCSHIPuKK06oy+l5IAlz4yz2gVJsNKoDOKsJPjFX/+VwRMs2eQsShPwQrPBUL5XBOlVEeWyjlpvXR67uERhf6WBxLAxuDcUk/j4C/BMz+Uw8Ny+wnLp6GW9HeqS4dTl3klI39Ite0nRL0udyiB9VVVfGITtuC0HUV8PdKvqj/8lBN01RQoy9bT8ydfquD8FNfSn+HxiOMzSpdCHsV+tDZV1KC6OKchgdCm56FZODI7TshZdqsQ9Q7WSF5Gy+9tHtYI4zOaSneqwl1IaxGqPNmO4/40MQ4tWefTE+Dr/plw20XORLosgzLR065t7BTk3TDdVy0izO654LK8uAbVFUzNGp280cOrdRm4VcqA57GWqi0bRZ3UT024embmENvX98xL9EGyl3RdWQkfusJy4NuHttiZkPRwNNHFtD+F7V0h90qRdI2ihNcOkED5A9QBp11M4AZhPbPLYpe8SEe2nTlQWAstgTMfmIBQw8hnL1vqfThCwWHhD0Hh6XFEBz/SAB2Fph04s9OKTDRKaBxr2Ws8rgF+5FlI0W40PECs8/JpA/drFfXYMupOfV3Fd94dJ1tVSGHPVsMWRJtwvn2WExOj9ktGFL2kU2FfgNgqFEwIADCL04PsJdIAUBAHIIZwR0I5eSrP0jiCVjSx+RzfUDIhxHIAkywEww2+WxY7bzo/UR57ZKqgcCFFOhwm0ByZUND8wND5HBs8GWxhTQcLTJsuQSoHCmEb8BuWH178Jg6FUipAg2XNw==",
        "8-false-true": "KLUv/WAACLUmAPpQQBFGkJ5NAJgAQGZS0kbdABEBSAAgS4UlqUOJiQRBBUbFRSyIAmUkoNG2EsBaM0VzwDacaIjMvtDWFeZGCa7cb6IkaaeUUvr/+/0ACAH3AGMP4UYAWWn+thEfjbK68hRdBkklUv0cfEXOFFRr2km62aq9kQcxn4AU9q5W7yiy0BSZP5l8eKjDarozxESSoF4LwM6TarOeleO1dk2E2Qd5gvlVALB1MpBSICcwbxLd8NDHqmlMd9n+AND0FHyE3LdzWzaK19YzB3a+x9HoEIBsB+lY9iHS8jEgGA7KppqSQZfriKPH91f35r1Sp3fC8Fo6xmf+jZzoDnhq40p6xVoDkvIwGgq3ZjcVcTLOoq8qbU4kxvq0IP0Kk4N9DBvoC07aN5GvSLkyV8oz2ZInTRBex1+z/blMxVqZKf1aQe6+QUjzIQtrHWqvZa7MTDn2c0z9dO5Q6nf5ljGj4nUsqXKqEEYdtCS7olkpgWea8xN8O4nFW7ITm/pBUdjNEjEadHK6fIrRMuJr6GDgDCzw+na0c8XSxkF6L1lu7sXibN8vvOS5BIb+LQh7bIOKtklNl0vzCxIP3wJFlDfVrn+GzguSZHqfJUmPd3HF+kgJvKRJfU/4e2Bk8TKCV1ue0mWyVspaaFx4FBoKeNRPqH1w5gVHS7Hs/soNHt+iUHavZy9Z1h6Pr+fhmuKw7mqb810eyypdV+9VteRQA4DaZisvKDIRoYfidT3DFNm8nb0jyTPh5mlYTXxs2tD1p3dZfIL14Lt+Pnfi9TTPDHYtWKmcFz+/ROv0LKh9NOouWcsfiQeNGDgFImrWufe0GXg7T+BG+k1mG0ZWauPyWHZiOFfpoHth7pJ0hAnYeptD4JS2aynYec9a4Wa+Ek30nlhtMqR8UvkoMBS+QewusrhL8iiU9dX25HzmOko07ZWsfJ8Zem2sPVrKXySTdxKGcC0b1Tz6I4o8WF9PJmcYUBsAaVVJvtFonQZWvnBAIp+kdnAKtEDvqI1DHaqnMJ976NNOtrwm1wah+ES2+qzSFim3oTx+CNVyLGZqHdfuyCA4KngaFnkMW+smStYEFfwdpX4pS13KJ5o5NN5HFyy3eoHUuR/tiqe1v+c65CzorJd4ZP5xXz5jqnzsSAoHuRY0VcJdNnM46T1WCx83imD25YHXkjSUQZ9i2OL8K9EGcErXHGvNSpOH2SDhdkJU097P5VKstdLYMfRWWzxOlKDsMzeCH/gpVRWfkdTVTTbfLcWyVpqQIk96bbmdemre+VwmW5QQ+iksmQdoIlvnx14r2qs3T6Gc+Ateh16aHd0SpDIXPX68oOX1ian5Vrt3BE1cuL2CPl3XG9ukgRSBmmefEU+By2olnaJbWvL0UOPFKQlekZKaa7R7iiIa2D5qyfScLuzYTuWKVOZZB8RL1CZ0Ujl0SWtarfiwgJXTIaNmmeyeIN0iMHsoHsxxPWCXMXqrpbow36UHh4c4rQJoqCFEIwACICiCBoENA5AZgQBgQMoAwIAdMREaYtU/I/UdELENiZD5x48UsgVZVmanYRroEDSwRSfDHtlVWi0sUf9nFDkrmY8xVCyMkWmAJzsoDEdMoAJabUShCF9uiiIjx2ffldhoLdFfpWor2pQ6W/rUiJUkVoAd/dbGZw18BlkB",
        "8-true-false": "KLUv/WAACIUVAJZnmkuQ2hEAguTt1SdzNaZb/iZ/VdDfdxkA/wRUn+nOcFmWbhCCdBiB6kUji0lUgLAHgFaBiQIRyQbmcIKmcBCCiOIGepP2//Q//f+99wGEAIwAiAAzfjcAS89qhI5VJFgdtggmB/80JGpfTM5VWRTX2C4+wXgZIAlanfFxLGuNIL82CKQF3/Tz0Tc4nKsphko+2UIl5ut4rLQs1+M3xUKWuvZyqOCZbIKadwPg6oneZhMTk80jtOJxPSqdetAvyuZ8McbNH8WsvcG39Al0OtqGdVfzmfG9+AZHmvtAiiCfY3VB236GPLc1KDeYu8VS6yE0SNJAYACfsVs7tmylMB7fe+ClacEgz6wTFyq2igrKjzoeaR0cGl9nMowlA8smgCHH85y4dKsD5HlGw0tGkNgmlBEeWcCoc3gzvq5XKKhsowk2vsaAlmZviI7XNt8kYGFbTGrqoYxBGmcX46ua4uRSyh6qCjnO3kKku43M7Qsfa1wSkp9exYqPTWPH8pVfTtqnyOes7UMWmA0FJP2eDEv9cnTk523KWI4tg4aGv6Jw1DxCN87W1ozzBim17XTjftCLg3YiIz9rtihKauwXTAtvpUSgg0Sez2hfTmT7CIPI/7LA9K1o9JOWM75jQ2JsZomuT1Ip6Z0eAT5rVa+3yTwSbaUQ74t6Ny3jqKfobRKb7B4+Ft+lS+oiG/Q2s5iFcbivgDQ/NNNqHS07ejoXXpKtQ3fit2pSeigDeovvid/OrtrlPuhl1bkVO5q13I5sHDOx10qRWph/3t5ZxldM19tTNn/iimqYM8lRfMv33itdhmwbRcIeywMD/YMULKBBOKERfu310JcAOao8ZvNwyqpPIw+wlAEMbCKz+eSHOGxmYKYmDzbLYD8Ph3pzHAAo2ZscA4QC1q1H52yy/cDRMLQ=",
        "8-true-true": "KLUv/WAACL0PAHadakMQkQQKKE6DOASBEAlUBTHUZXB8Nwkdvz6i8SCRIWlBSMZ4nF4MWbz2mfcCoYb2wiK2bCW/2WVk8yW//PS//95773sPVABcAF0AkUmYSH6B1+GeWkMhsK8eFIcVQDPMRoBWn4DrOMfMWsLPl+Kz7uWQjnohiC71rMpxL9KWDDfG4Z14qkVwKD16mXJ2OdahgvyI7JwDZ0dmDu/C3eUNczSgOVPB8noJrJOLOjY9J8plxnctDS5BqmaqyUwweRNVyUOeJppSYDy3anHZCWmeJhj0Oyh9OGiz9ZSkByxeE2DF48apWdYYkda7QiL/bFrLyB9r5rXPgkfO1BygZc8QbMMN18IFh1dxYXlp1elsOxAD/scDAVazZgWs5VNUCjgJ5TXVRmb4OyzrVEXSvGm+xIWn8BLgoxKnaZUrmX0PJYRPEJHmusFeKvyrQco/j64pZRVM7DcgfPAbe3nblzTpm9xYRfEb5Imn4NeV6clWnzSja5CGjPkMsMRRHOq6JZP+F6FrzA15ZTDMY2CXnxbU2U52QfkiZq+8DXfzosbLr4houcmApzNuKtj4ASmgMSzBMYKDjMDctRjAl1AAHNcJHMUIpTfaPKDWbPh5o2d1VAC8j543esSmideRzAFstOeomYA3B5pMJ2aORN4cHQHJhjbyDiQI",
        "16-false-false": "KLUv/WAACH0rAPpWABRBQOZRADGeUmEU/R1s//v3ZoHrEYrDpZJ8XyEY6tSwZW4oyWdW7Moe0wN7q0l4y4aVEqNTlFCKBnwJSSlpp2Tv9FMtATMBKAE/h+E2JYf2V4oq2kg24mEDVq66cYZzI8fewbZBmyGAPtI4dJ+Pkd2EXeXFU79JGPBUSdjhV03VegjaW292uqjA7d8CTs8+WE3bqJixcVzAoMugz4ciAnBfu+ZERBxsKSWaGkTY8JtH1183Z7Q5PxtLAxNN7Gp7t9j03K5pe7FrjFHQEaicfwTQ5C1bqIaC/WTtgPYQbfopp9ZfX2phxJ5dFeGIDmC19u1wyjMLnzFDsWV4QdAPklNfYGnJ2zUHkvPaTMygdIcspV8SWX/ZXIZmZzcT1GmhVNqzTUtP1ywGjMSeowrTY07KNwaVvOX17v50wNpIwpw0BybwpYQ9f9dUzfnuwVicLXUFRC89nf3qSk97r6qmOee7LlUfdosjmG4gNPBOr3ur8tScpjkN+kV89VorAP9lGitxm6mwbur8S1Ev5/kgQly2kyxzmg0F2U9pHf0FCmMYW23NNAue87Nyk//SlU4R0y7zsurlCrpP4uJyXhDQnipbiRMWWk2E2EtdFfD351OzmvQoxUZDBoJW8YL5WF5MHgdb+PltMimpVsK5eM/act4P2OfNk22kLk6nsTF4pdPobhwLKrHLXBHTcnHKv4IqeQzsoajDbrEjZXTyg4oPVkGdF6tqTveMSbLrdJDQaGcJ/sCSgLtw2+oBscMwUaBPhEj+8+ke/1S4NHd7gY8vGpkm90AmlqvwD4+Uuj1kzk1nmBD9qKgB7r5qG7XdZUhUl1g7fhUV0OGYFyILo41ghhb9VAHuY+XT1bdOkR/7hwk2bUGM6w1ACXCfy2ZIYDLsLDe09IgMxncuA9GxT52ePNj6mIhYsEVAUOovK+ELGPp8ZV0KfLaYLiQ6Ltnhn0tMj3uwmvMzzm4PzeR0i8XgowKMHmSPnH1tEAiQmkup9EMm1tc1q2nuJbizvTTrNByBtLcCLj3mNdeU7KYGJfTKBPsvIQEHrm2dWNZmuzJqrafgB/Cer730zilnbzkG0SSEaF/1Kh1W36yUUGQnbb1pFRn9LqUBDuzlIFCqrRYlQGMN4RfGqvd47sjYZl8R8tAhfheeio1yOKfIKJANnGLTutj1XECiA3ksj+SBrYHYpJ9Jvm/yZe+pi4Jp9hT3hnZbzb6pJh1OXSNTx36NaZqOCfpb7tB/6qqqOIRPGwPQtdPXeyZe1Hs5qKZpaijSmG1nZoZum5PwTC+kv0FikcZmmTIEdxcC4dlWVoroYRyH90GXnoFo6MBtGUbGNNkHqX+qUvI2ToppdzBHGZ3PVnzXEupAWJ2QZ85uLhGihW9ozz6Vnv5edcx223Q9FuixDck3Mt1b+ClKumEYYHSMMrnfisLy3/tTVTI2bvZySA/NtIbhV6oDnsZesKxtFzKiOqwC1Dspg96+vGJdo+2D26JhiJl4Lagr/7k57IuaHXUDh07CYPY9qaQ77GZJcrZVpNjSCx4YnwDy56ybA9hAtHtsVXSLH/FQJyv/+WKwJ2Q2lAsaOiih7HlJpPtLhQeFHed2pcEUFL9YAHbWt5Ri0E4tQNEroG+fRXR63H4N6bKNJOh03IDs8/HoQTfbwXiw4dCa+rmGTyy6zrYq0MOfbUasiUbRbPsrAE2PWS0aVnZRjYV+A2CoUTAgAMIvTg+wl0gBQEAcghnBHQjl5Ks/SOIJWNLH5HN9QMiHEcgCTLATDDb5bFjtvOj9RHntkqqBwIUU6HCbQHJlQ0PzA0PkcGzwZbGFNBwtMmy5BKgcKYRvwG5YfXvwmDoVSKkCDZc3",
        "16-false-true": "KLUv/WAACH0nAPpSrBFGkGxNAEBCsA4QrGGSSTKSSSQgAqu1vfYWb/fk/FEWtUZ4C/QISnEChiYz66RyEnDkqmW5WFxus/XK7u79m3ZKKaWUUvr//wEBEgH+AJ8biYu9qb4yoFxD8lbLhKm/yhfAi26yjrXIDGI4VrRP4uB0C0Jh62g3j2G91uKczHxqNMRDnwptXbtcwfHWI0MHfoPux4dmsIaZY5sJsC+SVDqFHdi5F2grIOZR3g4PdyS0PX1yxeMQ3dFfqOF8gMvVeRQzvmkQuD6IgNEj2HDjWjaLuO4AefnTZsPBl1NbEpfr7VETegq5x4PMVrvCMOMyPvR35ER3ILt9K20Ob712ZqvyZezKMdptQ5uYIw3wTybNeeLZKQbztVljcuXjoIHOILXdI9Yc2nprvTYL9mryJGrC7/jrinlyteG91dosGeTPN4Ux3+GyWxbnW+2ttdoaqdcGmX7Zulpn0MR4H06e/IGJXt+MXllE8bXXHn21OXdRcw9VMZfVgJv7NyrV0RY4GjSAlG0LvfWS8ZLisX408AYaeG0T4MqhaecIfRguNlcxo9W+A2Eu01skxn5PkernhxiNhY5yPU/7SkI8jasl7we65tm1ckhiM0HfZUnNS4w4WwARmElUSEr9mo0ubk5Y0ZhHINfSC9bUu+iA5Es/XNduaAZHu2X3WXbIPMQFs4OCcCZNa3tBsn42ooqXTaJvzpfraGIpEfUqnopciUBP02pmBsN6BPdTVrzcgxPZPB3OI8m7gvMwqSc+HlX15enlKpZSpB48iZ/PDfBqLYOVGQQvnRs874Qq9SklsXe2UUe1JuZvxYO9Bm57eF1RV05xB57rC9hI53nhLslbLe3Lb3HdcBGmgw4CceUAq8e5BG5jP81Uprl1cYYe9IlgotfO22Roa2rlqZguvErsBsK2TFpxxFH9nSV5beEagYjaqJf5PhT02Xh7xLZmkU8eSojCN2AEDcDyWFEm9Tc18lraWgk8M/pkkt8bscfAm+WAR37JBeEYLFL/2Foeaxi2ILwtfe7hTiPdMp/2NoXi8/D117Ut2up6Y4O8EUvlUrWofeosi7WC44K3YQDHgWd9ZMl8Krjg/1jr2dYOK1O2NVVTB+uHgJFyKBtCjfvFspiCGP++3p3PsLAuqmM2fxV/rloPWTtlsPyp5IWDIha0Jbrlioo/ovQ+ikbNe1Bou3hgxqUNc9i3HL54/bHopBtRPkeaFihvegrHFpbaBvHkamZhAdl9BBEyB1JgdoobLUiivoVwxbGGSnQBmi+foXmtjRlB8qQKK8dNSV11tVzJkEYL3DtFvXx3RHZrB+cr4qg4bw9A8RoAqtro1csmWL5qCPlxaoNfJaOutlnO4tVUzy9QkLouaGw0FtoEbL76kjiMG1UTaAFlE6chdLzoVMGvb6jrLJZdIXivRdFE+6Ui1HG5sE/XzRe8Qme++hBxFjILLWTuSBRKxodIEdzuel1fr5yCVkewV+KZfquBbZ42X+wz5sHUePiJFKoHjLpc3jFjqEE4IjwgSI7R66AXEQFgBgzB0ISyAfbX2I9xMBmQCeUVlsmefBSI8PLRWUg4iJsuq7Ud3YpbYfwrkhwckuDBAP2neC7zMTjgAKZRB+WNIMMAxh+GGx2KJhTQStFA0NCLhSETG5yRmw6H7HSTPfa0m/g5CggDjWkqIF0lkrAJAg==",
        "16-true-true": "KLUv/WAACJUTALZmiUfw0AgAGtIIjz6cWSzKC9DxJpUZIN+YMtZgJquyMgwK3BQbUHCjADyeqBEEnN2Ig1rSwLlotGzG8izxIlyZ3mTvp/T//973HnIAewB7AG+qhXAwJEFviYR1ikCzlXfgkvmAVKpZDHnKEJOiL8F6/FPJ9I5krFKEC/cMWMQDjKdOgSDPFozoSawdn6buBWEhCNTJ70YQr4WlRs2P5WpvpVrxI5OOS1HXOl+sC0qpu70OI9rHgCwvmaQ+7WSpK1V1Nb1vVSByUue0HLmxiuMLCzSfYZfzAikiDeIa+QNrOzt+xRNycQWn5cvGGpKGeDOfo7s5S83VHysSf5+UujMbHM99wkNbTcsPE1ZwJHVVvPTj3E48F/to1mnE35TJ0HiUCpCDJA16UyWsnyg1CMXA38xojtJa9WoUYQRkBLqOcu3vRcebOtWwwfMjWOx8RsfWMRUVh6YplyWH/JgLddOGD/2xtPCeTFLljCIM70MCxmEg1BomIMXguDkZ+yIl1EsSeHriVlhLpX0UFN7Djov3zKxfJScGRxM3pO/qgeHjAg09aymsJN0in5rnEKHFXXSydsVM/Im2n9qjUY1/M33eEmWLc7U3EvoW4AW/mQcawL52N47eJk5nfZJ5fEGfQk7wB9vStHWxqKDGgOHXpnSV3A5XUzr2502sjfM01yTa4lAVgfyetuu82qC+8CpKqspVvdHD54Fi8FxBD65lOhaHqE+u1On8kS2gMTwkPCPMGZfu4JEAOFolsLMsgACDHof2BOgQKEMaGgqPwATW5XfaTgMwQzc7vHkPF7blm8Q24sAmKBMRgcBBxn6sftOE7CDc",
    ]
    private static let linearStorage: [String:String] = [
        "8-false": "0f3f2864f18345260691af01a3ca57f1c37c0e0744c6f0e8712fd60e6928f05a",
        "8-true": "acd7da5542e75c8fd0f0f018b7307070c1c48d4be3d8d2dfd26f12b17953b374",
        "16-false": "3eb189e59e05ecce59959296039a557047a6e5df25a2af206855110f88e3ad77",
        "16-true": "c108215f7d504eb99413fcb2771b312c493e697ca6ce41d07a03e922ce4ce20e",
    ]

    private static let linearReferences: [String:String] = [
        "8-false-false-false": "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",
        "8-false-false-true": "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",
        "8-false-true-false": "KLUv/WAACOUcAEY/3kSgVB5/JQCGCJABiSyWwEQAYkAPHondKRpSp16Hyg2cwRnEW5qVT41kBxfGjgIVmjWC9+iXUmBfprXi7DgWjpc0nsL0AdAAygDGAEC43lHSukYnHUPu6gM4qsduUHvZiqy1Y2kso91URbeNOYhmCpqto8FYh8/NPbMPq6jR4tMjew4P6iFqR2YpWk5gSOqvUPEtjuDVn97OWe5kT23iDBwLkckYt4NzjhcjlrV42cSKCD1AWqugRfdwozkEG8oD0HgaTCZ8i+d3lo7SVjm3kThDC1PMDnKj883GxDhoYoYhwsI0MgpIlsWYbgLG8xcXyxewQE6iwunuCeDYEkGO1iC9nKn9BIJ2MEb2DmbFO15mvuGi4RYtEAbBohI+nh/kBJunuZ2E1XWXZdYIqpyPURmZm4z6OjUcC8m0ESggG49HDzEWrXPy2WjIsw0hChtV2D9K7i6mthaBrF4hCmuVJ+Zhxqm3ReNVIpGdRXwnm35MDPL4BwwaiYnGQ78Wy/DVGB3BtlHcvoJ4PWYoPYLwahQiVHuBUGuZhk9/TDd9u5E9Hwt5Rfd2N77pdgbKnXgHJzMU5C5jSPabJeobhGDNoMe8hDd1d1ccmxQ8+qP3Eik31NGOgzegd7YZ86ix2EcHzTlEG4ACOXwBJnxkYmChS44x5t0mrOsMX+wJvNP/es7tVn3lIod2Ea/aAj9qeQO3cCdhja5daTwvg21gKdO6Yr/gdp/x0m5ha70AF/SwLau7ssmt2ONPraaVViE7UXX/prZzUqGJoj1JXCvXtCTPst5xsF1/uGKXYM06percO61amxX1NEq8CR2y1BHeRZy4e1c69mH1cxAzRq6KMhE17BlZ3E9It+YArd4AC7rJ0+qvq+TZpnEps2nm0jeUEd1ElLaBJIW2SdX4JyonJA95bPbpdBiXw7IQDoJlKU4ucfNdg43XCmiyL4I6V+bIWA/LoRykrtJQ/IghONBCbyUKuaYSIebVuNxjxsE0EAPWiRl7BMzXLS9cr7hoLdYSvYuluVWC8ueDp5UMhBcT/F4yoHRO5QbcALNSBgrXLhx4VsFkFhO+y0DwekID7AIUTP8eeM5VYDl1APIrFKenToAPSYLsG0P6SKy25ADDuQUNLkIgYBorYqMg0B0mRbsDANZPSqJ/3Twrplwadpz5FR4F9rvpK2ket8c2rxCoEP5/vwHQ1wwQ/v9nBHr/DQFH/+//f////9OPRwHIMg==",
        "8-false-true-true": "KLUv/WAACN0cAEb/3UOgVB6C35JsK66rCuy0aEvpqMCqwKpHClsQmIomknqiqTMAiONoM1FuQkL54HIEnVc88HlDggv9qBc2b+AOzfsWC+Z10ADKAMYAQLjeUdK6RicdQ+7qAziqx25Qe9mKrLVjaSyj3VRFt405iGYKmq2jwViHz809sw+rqNHi0yN7Dg/qIWpHZilaTmBI6q9Q8S2O4NWf3s5Z7mRPbeIMHAuRyRi3g3OOFyOWtXjZxIoIPUBaq6BF93CjOQQbygPQeBpMJnyL53eWjtJWObeROEMLU8wOcqPzzcbEOGhihiHCwjQyCkiWxZhuAsbzFxfLF7BATqLC6e4J4NgSQY7WIL2cqf0EgnYwRvYOZsU7Xma+4aLhFi0QBsGiEj6eH+QEm6e5nYTVdZdl1giqnI9RGZmbjPo6NRwLybQRKCAbj0cPMRatc/LZaMizDSEKG1XYP0ruLqa2FoGsXiEKa5Un5mHGqbdF41UikZ1FfCebfkwM8vgHDBqJicZDvxbL8NUYHcG2Udy+gng9Zig9gvBqFCJUe4FQa5mGT39MN327kT0fC3lF93Y3vul2BsqdeAcnMxTkLmNI9psl6huEYM2gx7yEN3V3VxybFDz6o/cSKTfU0Y6DN6B3thnzqLHYRwfNOUQbgAI5fAEmfGRiYKFLjjHm3Sas6wxf7Am80/96zu1WfeUih3YRr9oCP2p5A7dwJ2GNrl1pPC+DbWAp07piv+B2n/HSbmFrvQAX9LAtq7uyya3Y40+tppVWITtRdf+mtnNSoYmiPUlcK9e0JM+y3nGwXX+4YpdgzTql6tw7rVqbFfU0SrwJHbLUEd5FnLh7Vzr2YfVzEDNGrooyETXsGVncT0i35gCt3gALusnT6q+r5NmmcSmzaebSN5QR3USUtoEkhbZJ1fgnKickD3ls9ul0GJfDshAOgmUpTi5x812DjdcKaLIvgjpX5shYD8uhHKSu0lD8iCE40EJvJQq5phIh5tW43GPGwTQQA9aJGXsEzNctL1yvuGgt1hK9i6W5VYLy54OnlQyEFxP8XjKgdE7lBtwAs1IGCtcuHHhWwWQWE77LQPB6QgPsAhRM/x54zlVgOXUA8isUp6dOgA9JguwbQ/pIrLbkAMO5BQ0uQiBgGitioyDQHSZFuwMA1k9Kon/dPCumXBp2nPkVHgX2u+kraR63xzavEKgQ/n+/AdDXDBD+/2cEev8NAUf/7/9/////049HAcgy",
        "8-true-false-false": "KLUv/WAACC0rAKpSlBNAMN4SAM/FN5nwCE6bH4NjhMvNxutdZHfxMkmjh27O0IoLLrgsQ4QQ1tCjGs1uspse3TmyAnzSMNPL//lNV+FTCikBJwEoAXI621/jPwC/8aEo7vah5TL9SM+hl/diXB441JN0Q6HPOlX+emPg2LeBMeBa69CmaR/CJJId7cXiNxDRxoWo290DrWUlJGORTpgC78OysHi1aWlD5zlN+DpjH/jZvL5cWzWwaWiPLMuDQ9j0sjzFn9Ja4wactJtnrsUYivuNuhNPQsMGXl2gtOcnnDGLDqRF169tbXl2GsSjDOwR2cNMJL73Ko0HSbOb5/kFcLEPrv2DqTJwKhLSnp3O5RsgKLri3YdX82DlWCagTc8A/AbRdHCYx2+rzjgBJeyWnV5WJHZBEnP/5aCKPxEd7bk52SaHXfchx+HRrJ44duln08+lvOR7UaaPIDN8rAQzLsDoupVNWpaX8iSXuB098EP4vbgV+PRA0Z6ZTXmpDHVMWPw7YMGO9oyTQPS7H6jX8EyOxKd2c0vC2dIVxYKvFgfm2W8VuuEr7kBLdz8HxIF7mUq7VjrOwdBNOBp9hjk7fiQltZtuIrH0H0BmfJrbF8d2qZuOzrJMwc5i7+MSL1dnxbtSSbvezkY2vD+j8qvCdLzI+93M6BoyVHoiD78/UxvBr9unTddfycQ+FkL3cXFVvOs9Wjwj7XSJ46dik+NEXG9UGfkYpSMW9r2ZGRe3YqfzVM2OTkQx/HBuVJzLLdp1tOkDzGSPM3R8CmdxXEG2u5l1LS/TXHHSDwX3viwsBLdamzaUJgBJ2B15tH04bQLnaol2XSNqqdPfbIhfwliYI7h2zzxR0g1j6P3YlxaPqjLJd7oIdjHh2b+VPeBbbIJd00xDKQFKIb64ckqdgtii85UQ8SGutpxJGrSfzx7lFTCyF1FLfDgqNc5Fyu6aTrFKt3Dn90QdRvAppqcdnaHUSNH33rReq+rKpUlA++nkKcpD0x3BiB92gMa5RNhdN98KpfQIcn0vZNXFp5amO/p0svddj+zqsyJQ+YKiANvZlJeTcGa6OGvHv23N+PbAddfMNBlPOkd78T8VtrjUkdOOOuflkhLhzoKr6jt8pXwJAb2dTDtekF3IhBzv5kTGtUDWTffQshjekq790vtnoMWlFDDtaBNJGVrPwxDhr6KMuFKQz3b6bDoQwPQgU8JvExLj2jlq07LSy+1Ip2KteLtsFv8KSXfU52lkA7jjcb/P4agAT9o8SmWcyce+OLbxa3VgPDsFtekNgmvckx7gfZM03qTpYkIQ/wuHxoO82M0T/XLGRx9MrHswWxWnbo/KvEx7t3D8zLI5LoWN/qUx08GKh89tM+MEuNcN4BHMYRfUAfdfZ1T8KWu057oJtqLsVhpE3i4sjn+t3h2lYUCO6V6HOj6bRsYHaK17WdNctBT2wMG29xqbwKdXoj3TXE7qdGkM8dd9hfm32t1R2UWXMJ0LB+FHkYnxH2yUlig1OuAf2osAQ+BTqAR7hjKxupw+pNf4dFtv3PvE3TV0BZXH/iHQxlPBwHgdBbU3jQUJYPfbI/uuLgbciTq0n1CfC4uSXYmC8ec8tHFv03bXcwomXDpWn+AzeYH5s1rdGwqtIubrMVSAf0vry5uchPZzbqCjTR/TKb6chjXeXdLu+lmbGGfpVi1mfGKoUTjhVxyid6CZsgBgAAgAaAI7YmOkv4WqwcgMjcZ+Mu0IQVBbj/tuOOi4jw0MMrIbj6SQW0RDjBNwgCEbQYmLvI1WA3udV4ULYAAGwdoD68aEzKKYV7G2kxNNZLhlnhr0IjfrYHDCLHL6bdPSCAC8MaZSh1xqwPn0SAg=",
        "8-true-false-true": "KLUv/WAACP0oACpSqBJLkFRWAAgBMBMJzKiYiRlJAMxAAAm48pxP0byLi2lbKJ5PHQBuXYFp12xFkO6s/mcX8LfZYjXmVphIrWX5pInDAQlm/6TTOa2gtZRSGAEYARIBZx6EVvUKcZnZl/3BAezDok2O5KPTNkFf1una9QkLoz/bKuBSRb9WFlfy+7IqhA9u75xq4QCApPoV3uRVB7MqGwavB2uw5EY7zB7S9LLObTJG9C6kSY8K8rVyqJJfHcukwcjnNJn5zBOqVX7KvLowDyiu30B05AqSNz2M4WW3VfJ14FU8CXCo5jUS6K5qUoW2xykq85jlU7s+ZF7bHEdY72UA6lAigRa+vGQ3l1uTXBl4M6Qaj+q49FGmza+rLmAS8skfMucZm7rlHbOaw/FT9VNlkA8BjR3cubwdiZDzJxIA3QkZ97GXy2+rsirR0I8fwBTzlyFTp7QYs4p7WVZl1/WtBs6E36r58aBegAa+Obs4HKuq6rqqAV0ws50pMTleVfUrZeaR2BVP+tovzZNx2U0JjTdDm3r0CtpI51DXg7medZFcC4fTzZWXYXXaBOaL0lKcgNa0XZ5PJG0xPoWKDP5ENdRHpjC/sdsCBet/TYFndSGb+YTJcM5pGWF5qAvVjdKtzk1nxsVFfKz4MjIsb4oiaONNML8w7Fb1azOE/OrK2MymC1aQ9oXK1pwYldW7ZTNW29ROPAkPUmdi8uniEei6RCb8DbMft6Ii9nKZMxxb0PH2QGJpbtN01TGSmXHwkBdkPzaN8iWjni4WabLuZdkgfBpZu/SpppfKXYbhKRlP3ucLzYdJ0oaNzCAlxF7sQtSThp5NHMqwUWwoPRrYjlctBfvmyJLhFweFgsnzZAUZ/O0ZahUoTDEF9FQKjN6z5LWMz81tu6oqR22v9ixzK2K0ly/IDOdWphWL9yFhuZuDoHlkgjl2TSzxfJSPjT+NLu2DaXObW3M+Qj4tScKlQKde7o7JJxTPSyD1FORP8/SAOW7JhHQ+ygz6jnDXMTmnrm83QB5tKMKreEx98xozjDMWlfgW55SzAbqfLr8c59wQTeU7FWU8x7fSPZjNORyUINvP6IU5FYtSK9tifteXtekJ8SwEou6/Zz9jmRzjwogCvmmG58sWXfPcNefY7GSn42GogLlUClIrWWJ+VTWIBPs3+MCnMDvtfH05Ztu1Q0/4S3F2HF2uYXCrqi55U/sWa18O1VXUSB6b/OaZ39e3MEsebw2SDPnlDBLus3Jqt3nMa5wjiIX3KiNyaJSxhTcuRBzu7zys+bqk1c9jbDQEyCfNxrwnxdTt0qimg8JPQRzwoSZiB5Et2YWFLdRf4brhU6OrdhabOX6hbD3+OAbCYZ6UOkVZzCr81pDx9Fte7UFJNQ007rL7/sievO4CmncNSds5ZOaYDbKx44scwLxFCalzR6KME0uPIcvpQNBgA21YsqvDsSobw4HJ56JnvtVV3QwuM6z7WaH2NVtfvisqahzRJuc3RtjRY0Ux/efn1z/hSm517AuW26sMXLiWjlQ3aW4y7PKMqPFB6dThIGivw2HOOh0LLqK/4CDp/fQ1ze/NrRtLOPJrQmaelYRqZk+Z4Rbe+Tr731NjqAFI4VcowOOQGYEAYGBoAhgI7IIDNOQfG4eIG5yPfmcnMUl6HBfDRQFlermchMeOiI6DRdSokbILj9aYk0XTaEMbcAhzrhvDFxRFIjDYCKCABwM+MZC4RzYY0iDccHgLHiwqQh2IYfRcbfyuDK2AiA==",
        "8-true-true-false": "KLUv/WAACFUVAJQlAAECCAcLECIcLkBKOmOAeFqdwKp62/8CAQICDQgAEDUjE0BuRzaAqWxiwOiTlP8ACAsQJCEvQE5DZIB8Z5/Ar4zdCQIQNicWQG9OOYCseGbA7KGZAQkJCxAlJTBAUEtmgIBzocC0m+AKBBA3KhhAcVU8gK+CacDvrp0KCxAnKTFAU1JngIR+o8C5qeMOCwQQOC0aQHNbP4Cyi23A8rqhCwwQKCwxQFZZaYCIh6XAvbXlAAIODAUQOTAbQHVhQoC0k3DA9sWlAQoMDBAqLzJAWF9qgIuPp8DCwOgCDQYQOjMdQHdmRIC3mnTA+c+pAisxM0BbZGuAj5epwMbL6js1HkB4a0eAuaJ3wPzYrQ0MECw0NEBdaW2Akp+rwMrV7QECDg4HEDs3IEB6b0mAu6l6wP/hsAsuNjRAX25ugJamrcDO3u8ADzw6IUB7dEuAvq99wCrqtA4NEC85NUBicm+AmayvwNLn8Q8HED08IkB9eE6AALWAwEDytwICCw8NEDA7NkBkdnGAnLOxwNbv9AgQPj4kQH98UIAju4LAT/q7DDE9N0BmenKAn7mywNr39hAIED9AJUAHgFKAMhGFwFwmvhANEDI/N0BofnOAor60wN7/+AAABBAmQBkkVIA9OojAZlPBAAINEDMLOEBqG3WApS62wOFF+wEBAhAGCRAGGCdAIzNVgEZPi8BwbcQABQ0QNBU4QGwtdoCnSLjA5WP9BwkQDR4oQCo9V4BOX43AeIHHBw4QNRw5QG45d4CqWbnA6Xn/AQIICRASIilAMEZZgFVsj8CAksr/ADGgIVjhVxzB2QHQlZAAOa5HhsZmkmSMLuZjC8hCAgIChmxSFhja/F2YyboZuJcFrEaxNz2BFRq8Z9CrwU2ONitj+sDlcPQHkNRqSKPrWAE=",
        "8-true-true-true": "KLUv/WAACNUQAGbdc0rgsDoA6MB0dBgHvHCTVgMzblOQj0c9iEFsEUOJ9szXRs5Z0G5h8Qp/lKbKHeppKBLXHLQIppsaqeu6r/E9T4KcZTBT/vyUlJTpB14AYwBiACeLne8foBDwVCjU2HSREHxVCs9V0UiLZl7RoPc5WM1RIKDGZdmSe/GomYznz6vFUsUB3uNSJn7q+PRJ3jYBi86bWDtHWVeLJMreNgUt5l1EZn5KP/ocSTYMQ/HeG967n3+8aE3mtIVR4uYj4Fa8pQLQKDpzAsfLXnzOrmY9ojshPvxuwc1XJ1JjvBtR42MMbNwDJUt1NHB4mJvNV6VR49PUeej5F0vPO0yxHnFOTYbXGVBx1Sgkh4HnWzYaX0mwHgMwlFTnFViSvkCIPVQLu1zXnhkonsaHcxIaqrP6swH6lB/pIBMBMoImnkIFBz5Scmo0xTY869dqrn9mJ02qMVqQeJ5Mi79ITI3m3o75Jzygg8RSNYgj4mcgKHCXq3RO+PZpAbe9Wan9jSXyEYvbJMXbBnDxvlGMy7Kr84iCGDB7BKWPh6hml2OY45TzF1gYLzlZnUW0Q+v1NhDrIkx2Kd4bHv8WTp3HxlXn8G4IoV4lVV1Eil2Gl0aL8z3giwcooDEoIzzjhKq81aBJQQA58lUAH6qjRswZNQ9ws8CyR8w9wrdRzy56QOYAgBI90lGPHgk4b8QeOnkuatYI6K2xZVByaIMsZoQ=",
        "16-false-false-false": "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",
        "16-false-false-true": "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",
        "16-false-true-false": "KLUv/WAACDUdAEa/4EBg3B5rogBGPRpZxiRVJlUWx1KxNrQqmQtvqdaiKICSwNryDvDIBCWkVoAvv2jLk0eHgbKxvj6LCYAGD+/gHXYv0QDNAMwAWXpfOd7NxJidpqp6iOLaE5/3RYl9B5X8+nR8rYl42RLTX0pbNh5Z2akIZ6GhIOdomTGSwrvKkG4jwuszukzfwAQ9kAvZe0jKtUZbW7dQHRUS3gxC2usHy0WfKS/xIBlIR8c3UloIJdkt5Si7DVH1FkPSI2R5/gfEvHsF+ZyVq6k7UqdNWZoZZegtHJ6JTZyMlMTmHiM0ViJkBICx/NCN0wM3jyptm6CS9oCc5t8nyrlOtMYuKd525OknkaOVNkAffeQMpePIRDlq1plZMZEYGQJTVwJzsf79U927CXV7zVTumDbrAdbY9kbR3qqNHZf2NdtZ1mVmU4OVdfmKrOinsSsPMaFEsQl+JPXOo9YdCVT7DFrcHZ5uC5apved0XtcM2yrWdfSL1c3lcCSY0lTJLDN56RzUtURo5vcWp95TmncLGZP7BfNtCmFrAyrPzvsSew6ZvNqFddqWl5lZTXMdifZi7Dmp6sk+RSFNy76DwPB+ktTuw+u6DNd0BFrQv1jOuVfLs1ZcT6mqPpuCeklMGmsY9FBI5SKnJO8w8VAKS14SYlxkAPPSgQQDDfiNIN87ArmXAKR7gB/c3m/bW2/aWL7mbXtgm+VprewWP3KfFm6PtABllvqrMNJ38B7v9yR9ed/Yq9uDHnbBLnU+vOh2W7Ph7r4srfOaTGs8ORd1lRyXm7BCR70PQ+UVmKgLuA6XbyLb7TDs5rZQZx2Qju28ObTpss2rcWBDr1mLWafmenN6imq0ktuPVd2Eu2gFzzLnPYpc9x/YulPExb0AjrrfW3S8atlybmG7Tbs+YzMeJh2eFVU6CqplI7SdAG4C3Yz0sZmKp8ZMOjFjkeJgHCiB87jp+wQTvBEg0f4tcp0bZDr2B/TpDudPmuVLG1xjyahi4hx5q0nNRCUrTjKiYZ8hvwSI3zl66A1Tc/cgjux8NKrbwZB+bfF8TYa5kwTyJMxxqw7E5Q8gY+2Y8ZBGxEUzC96REXgRF33LUMEdgwm6A0XAredhujYD9DcKZKs1UD5mYOuuqS4OCr9Y0GxEkWKnmAsLgRg8h8N3IBbyZgHB7gcKsv8JqN4dlC4naDY1kDnaH/IvfldreaWW6gsQqBD+f78B0NcMEP7/ZwR6/w0BR//v/3/////Tj0cByDI=",
        "16-false-true-true": "KLUv/WAACJ0dAEb/4ycAoAf8//f/9L+8r0iDiONpO5o1IDH7oZhflR5zRaPhKLUdrweAM1nWANgA3ACSZD77ZnnDI+5PjLMfIfa4j+HqvYSkawncfInf9x97hs/I07vzbsSOJMruk+PaDY5qsDanucLdQQzqfvWn5CY+2AuYaB0P3ulm6j6vMlc57YjFXd0Aj8FWN2ba2olmYeeRYa0mBjVX2NLbHZbD6JxMFSd7g7fXB4io8Ry10cGcaR4lRIqLjBWOw0PeLzq8TdlFduEWh+uypi67ajqrCunnNbTcu8pqrwBCyAs+5BgIzPQ2Xi3uwoHyWy3FhWD5XcOK7k+qtL9SYAdGXR33RGExJwZbQSgKiEqALoFkzmizZ94qwmUKsVFGCkL7j48fr+Fx4y07SmeSo3MgNlSsSuNwz1S+IU3l/is9G270i/BHnule2Uzm+mWsVio7sS7ZwOqQ86ju+Axq6lZkuDgJqeU8RBs3BRVc0/PuRU4R62WKvWap9UdDznCpZfZgqmUMpU92MHrkoVAf0/m0sZhOGOdqci57GXlrJYpJJfeu/MaN4tFsO0avzRKr9EB7Z/Pk3YtzyhYybU+yjD1oUsdvIlHfhQQdt3HFsYqM2zgM3EWh3ZGDbAsCfliuL+sxvai7eZhDEE4UMjoPKGi1PnXm0pPmqDteVkAnd6A4tbNxI2Qua3LcJI3pQcx4TmPM5C3AJJ5i129ALnSUdpIulEN03Zs9l7Fxc5YaMUs4c2UEZG7XE8bIaHh5fKWL6rVaRH+9gvkplcc3cwlnhFLivVu3bxkEB4oBOu4LncW8oNlqS5cfYJEyUZUk19EN8pgorOvixni2CYt12EoOIwnilkf6PjQyN14sWqOVofmm6LlNSpu/noRZ6tbKSkuaHKC2yHBoXeeVnfETIqEPgb38BhDHQ18Hl3TFm7C1bTrWsT+bpnGdaUa1IpnTJsSQXgsTuuvrzhW4el+wgfcgDVN2Y2W7F6rYnUjpGDYK9dUn0EEjrPjLxDjahXXlFtSGWQy2uyrarKrPWlNwnmCBzEZQWeYjAXc1TbNnedBj26XVfSSRnppgc06j740GDEGlLhwZxbTg09FyEQI8xmTnDA7UzKS0e5EC3e8cKbnMAdipFLVOO3T6DqHPS4Eqv3xxxD1/nUtPOyYp3ZeAwG5GfAYr8OYpojEvCcCygCAnywEg+xc+r0PJU2MidkZnnaO5KBzIJ9uc+ERvEKgQ/n+/AdDXDBD+/2cEev8NAUf/7/9/////049HAcgy",
        "16-true-false-false": "KLUv/WAACKUqAOpRaBM7AOASAPxVVfg7vP/h/XshMQyh5odQAPQtCANXKWhwyRFpiSzxBm6k2cpWkgcS44KDCIuw6N492aNq5A4pASYBJAFHRLgE+jpCJbvre+cLsLbaKHbGeQLlFWkAbrazMceqRunpNFoIDOEvMWzbduAIrs1SoOXYSMiUPy8nmGRLQKtzqpVWF01lJ/NNpJNPbOFig8c++NUUlJ5KB1258ZGD31235vWsNYETcZLPh2Mg2V5G5wiosrpIKlsuSj4QvxXbRFiYW6GctDQa6AMfMjBt05ltHVtN0vG0iGloJM+zpXDc3Q9ynhSF1URseED+IR2KXSJDB7diatJSKLT5B9LFP7Io23IhtBw7VUDHUqIdP+r8F6/I3n7BOZLTVQOIppFh5A1N9G0SEzZ4VemBlj4P9VHcf6RPbMeBWfn1SYCOo04cgnJezW1xYyuEncCSlm5CY6ez6Tx0Zm/xC8nwttoWg1dRHWjp0dPZZAZUFWDsPyoQ3i0Apeei6FudfYsE1x0Wy87kXPqpLwGd+Ucmhntu7+vYrnWsa/KVqljsPgRivhV90rOTSTko7FdQPu0OfX/+wOv1k2fMH4Es3HJ3a37lWul4njqdHA5FvoDKFJvPD8y3uJq0rKGSfLoeRaTeX3l+vrTV1c95T5wv71hEx4abS/OrtqrjrssjXynpt/f0vpzbZYqkY30/x8qtoY7PHWy7edRs+cZEHPstPMK1sFV6KmfxMH6TR72tZ5fBudwlLc9PJJYEfm8I5faC0/MG2S19JM/MO2KwPKOhje0GNvOsLCo9jaVNb4Q8JaPdzpO74FutkpblRjOFHg+RybbQlucMtLhNOlmo/GKOwN22JsKxrqSc0jSHzyQxbt+Fu1x7ZRBb6oyEP6tWradTL441HocKtW32getTUQeKvIV63gmd49bLIOdcJqyWUSQJ8xxaEO6mMTX3KSs9S7cgwngbeWa77AvrUk5IOholYlbNsPOUJhp33gQ43yo9+YZ0eQx9g7sBGJpzQVXpOZrlhoqvEQaxySxYPWppgIZCATSpfHN+UgSRjcd98y31quUjO0It3zUnuJMwnDkXE5WeodKmlRV7H4jWYY9xTTkUg1lDjwx937ykl+K+q7q5FilLy0Wx8w2wynu/NbaWUOZepSk9P6fEzT0g2IUNIovJnw5ANdSoScirzSu5CrLrFrB5NsbSsZMJ1pPy1zEZe2vJ3EuV0vNRlBDgf+H1LdZEdScBrqFEmiloVvNJKn9suj+wZ7mudKzR1P4Dh35c4vmwpJHte3GOoIu1rPP4iI5/+1vHwa1bJqicmuxDEFK5B4T7nAvb1bPcAw+dP/HIuLt3b57EvWqieY1l4x8u7u0ScBrcKrukpTKbGOpvfTTZRCf23Ju1ped41gEnzpcoMmRv5dwcSaulAcgxGjOKb4h4t9favLyq5eC5lsXQW3NM7j8Sed694jpvpHHzaYmJ+xpmcwLXLN2Uz3BB/EIec1vtS8GrsBpoaXxUBkXQN9FYsv3O8Lxb3ep5SiPMmjczBLKxwGAPkIWldUxmSuHvEAxvtDQJTmW1QEenHpRcvgEXkbtvzM63prRalsbAgubJBg93de3rsfXKGYZy8HMAgveIMi6nqqLqqNTIa7HP/9/j5gujcy5UVstRmcWXebHAHgFkqEFA4RegsRuQSQEFYAAKABAE1sSRguhp5AxL2o4Yk3KqBNEr8bFu7fBXOg05HzPYbavXq0JXHWhYe/LDHIEbx2wSCZELZDCh60oryNG5U9kLvQUY9aNx/O3TLCv44HVI0Y64Kl72PkOAXrSxTx2++gHn42cW",
        "16-true-false-true": "KLUv/WAACF0rALpW/BNCUOhNAKvona/3DkB0W0Dw/RcuYQllBTSoXTA4iYIj4QMi4ICPWKB1UmN02SwLnMAJiZBhILVH7PpNO6WUUqbInX4KLAExASgB/r5vSwptA3RXdNQZiYepmJ62cH5jA8fe0aZBUzjgfCrjkrPsIikTNhYXTQ0XwemXVq+/LuqhB6AdJiKKfhoL8a7U0jP7pigbOhn7hoULWsJX849NRWfXXz4kxMGuIrelQZAtvfLY+tumOa/Z8dnONSa66fnhWyel51WNm4t9Z4amIWwtf6oIwFmV0J2CHYUNqd2e+FpQrLssaiEOz+6CcEQvdXl4dknLs/rmUZjbMQqcaQdWWS81HPr6y4DmDOwmaQI0mxPps5hUd9eMtjZnbyEQoolIDa8CSDr6y2QSxO26JZkug8J6YxDJ157vkZ82505CZtQclMFHFn3u/tA050dnZm92coAPnTSF4X9CLEd9bpqiOedHX5hum8URgWZApHoo131Ne2lG0YwGqpID8x3rtCv0YL2V0x9+Afd5MNCgL9sJlzrdNnf2WWBHd+OloN3+tWmahY/rnZnoQPSXZhQGIuJGC7NqrRV2jxQW5r3gnzxY9pInK3SHEWWfbEq5C2TTnCY5UrFTMxC0ChfK93omOTDook9wP6CSNVKuxQu9wLwXx3vcQNlHhpzQG9oUPHJp9BYOBpLbZ7SY6TkUyB/wheRw7KOLw24zJGa01RvdB5lO7wHTPGWSbCI54nQGDAj+KuvJ23d174TYZJqMaRNwVt/VFDoMTE2gSfcCPDGaagOKj5Venr7ANKN1qgzZQOpCaDU0A2911eSt+2vjYYMJ8lqO7fjMZdBhuDeCi6KNYAYXPZUm90CspqdunCJ4G68Em65QFvZVRyZvWzVnMhg2lxsENAm1qOdKAgNmn41SHmTZJ3EMdlyEpP6u4jMtsa6qcJqeXaYAEn3Ciu2bQy2Hf2+aszPFlN2UlkK3Tgb/TFEeXJWsHdgiElTpZ3L4AQCo/vutY3S2mCURXQJqw3cFkw77mB+YbCUyOa0qE7yBIpTH6mqkAdh285LSYFP+SsKf/3xorwvO9iLgh44rZniuF+lv6mYtNCM76QmnfVUH/jl08tiXgRBgbg9YTdrJBH8R7vmv10iKzdaixEOPiC38Ur3yN6NXYj+2b7np9On5YTGTx70eWMitwamom0jtE9nsvtQTCdFsK+8NHUKl8Ftplb8oelzu2PAUB21HBHsCbgCPUzVNcywdt5ojaWb7ewC+d19G0UK5zJaSN0O/1UV4ZQEB7gbbDGW82y0Rg34BHPBgAY8yCLKzvbYY0UwoOnz7leU5RiPnxKaBpIF+ACL5U8yhr0CkGXcj6cjTaQYV/8z68vitcCfOZjoJopVGrP3aRHoGnkkDt2HgLdANNlx9lFLoK0xVpbdjuzEaRZt7AldeHruphDZutlJID01kU3t1ieUo7I7p0rZfzBDTZRUEvBEZ9NWNKsJouya86LqyEg92bDqwBaYOyKzZSBw59FAt7X9JK0dfL0zW9gq6ML3gTOqhqGJf215uumFoqx+w6BZicf9l7HIgu2BK3q56caeFEtDeZ0Xl7rZZ8NL2HJyXHht7+icp2FWWqELQ7lmYold8iXhnE5cDV1hsiJh9lNM6Jnvw6fHowTZTsXuwS2jg0mJPpm96cl1dU1T45mfnmTnRKZZvP0Bpy2H1WUPLNrK10PCBZKhROACEf/J50JWQAFBgmAEhwA4kDOYiCrSI37hw0vBpJZR0jI223PAsfZKMFDWeJakATZTqy0/l+IgiNwSJLoQxE66wQzWADdrR4kUoIbP1fF6uc1kiCN/ANUC9Qj96rgr4VIEvDDY=",
        "16-true-true-false": "KLUv/WAACCUVAFQlAAECCAcLECIcLkBLOmOAeFqdwKp72/8CAQICDQkBEDUjFEBuRzeAqm1jwOmUlv8ACAsQJCEvQE5EZYB9aJ/Ar43eCgMQNicWQHBPOoCteGfA7KKaAQkJCxAmJTBAUUxmgIF0ocC0nOEEEDcqGEByVj2AsIJrwPCvnwoLECcpMUBTU2iAhH6kwLmq4w4LBRA4LRpAdFxAgLKLbsDzu6MLDBApLDJAVllpgIiHpsC+tuYAAg4MBRA5MBxAdWFDgLWUcsD2xqcBCgwMECovM0BZX2uAjJCowMLB6AINBhA6Mx5Ad2dFgLebdcD50KsCKzIzQFtkbICPmKrAx8zrATs1H0B5bEiAuqN4wP3argsNDBAtNDRAXmltgJOfrMDL1u4ADw4HEDw4IEB6cEqAvKl7wBTjsg4MEC43NUBgbm+AlqauwM/f8D06IkB8dU2Av7B+wDHrtg0QLzk2QGJzcICZrbDA0+jyDwgQPTwjQH55T4AQtoHARfO5AgIMDw0QMDs2QGR3coCdtLHA1/D1Pj4kQH99UYAovITAU/u8MT03QGd7c4CfurPA2/j3EAgQP0AlQA4NU4A2G4fAXzDAEA0QMj84QGl/dICiv7XA3w/6ABAECRBAEidAHCZVgEA+icBpWMMAAg0QMw04QGsedYClMrfA4kr8AQYJEAkZKEAlNFeASVKMwHNxxgAFDhA0FjlAbS93gKhKucDmZ/4HCRAPHylALD9ZgFFhj8B7hMkHDhA2HDpAbzt4gKtbu8DqfBwBAwkJEBMjKkAxSFqAV26RwIOVzP8AL6BBTOEfRDrHsEdBAjmyMhiazEjJGFw+gbYWOAl1AwCDZlqOUZ6hWcoiav4GYXaNxYwDIYM32fRovJmjb7478EmTeezDimw1oKKLFQE=",
        "16-true-true-true": "KLUv/WAACIUVAGbnmUuQFhYACEw3gRGYL+HdkHENbFwVxuO3jDeetRN64aWGNnOy+/WMtJmkWG2pennP2qh+xTKMKzLNjJwTR4CDNckeompy///v/f29/wGEAIgAiADaZ+DCtzE8jmlEnqx2lpBTDxWND+S5ODszejLZPUNgutfT9Gxvx/HsFUJEtUP8NPWDG53/tbQ4bcVOJSW7yEyhd8Sln7nkeLriHwieO2psoINmhk+D0zlNlaVjTaEjO2fACQ0AiPRrbuipzM05xRiP8Tg+bQ9BpmawE/6M607LasZpitM+tJCpw994fDy/tozTJTa+tlc0Sh85gf4Gx+etKyWGZTOxxDRwwtTbhkjPbpIVXbtLgwVdFLR8myCMt+0MQ4VV2UBQHDpAM8PXhEfPbQ0fGUFil3Ba0kQHki+k6TnLNnFJ2UsMM7RMgqh3f0bH7JvTIlARW8uIgpZAAPlBH89Z2oqVrp7spNKLWWzMLlJruojzt/yPyxw3hQqPDUMsqp2omq+jDLp7A2Flt509aHqn6up1y6WruChNcuywGFW6glTQ5yB/7trYjLMVFNyGUANr4tSHz/koXb3dnBiRscG+OGgmJwVPNNJ4W4MmYbdQiyD6Bgr6uGPSVVtuAsTFVrH11ElIzMfRkfH2pW0YkveCrukYCwfK/eTz00qg/0tu9VWWqj1I9o4aFPrJS3oBL9Hf7GKvAsfdNPTpJEzteTXVVzXLr8jW8WJCS92M3jjD8RenXEPiXorhaaSu/R2LXZb9Sm7IvvFq6agZ0Rezjb9putUL7iPX6WO7vovsXYbTtAoGsmkIwdJQ0QjP81PjLq7FAS+gIUwBEf7RpQPgkQA5Wn3IeJK7fhwABAkADpdKB5sm2ZBHm4G3mjwoY1MJ9udgaG6OAYCS3+wgICTQbM3YOdhvKmA0CCI=",
    ]

}


extension GraphicsContextBitmapPreparationTests {
    @MainActor
    func testNilBitmapBufferPublishesParentlessOriginalStorage() async throws {
        try await withGraphicsTestDeviceContext { backend in
            let controlQueue = try XCTUnwrap(backend.renderQueue())
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            let queue = masked.wrapping(controlQueue)
            masked.recordsUploadStorage = true
            defer { masked.clearCapturedUpload() }
            let controlLibrary = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: controlQueue))
            let maskedLibrary = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            var cases = 0
            for monochrome in [false,true] {
                for bits in [8,16] {
                    for alpha in [false,true] {
                        for sourceLinear in [false,true] {
                            try withBundle(bits: bits, alpha: alpha, sourceLinear: sourceLinear,
                                           independent16Bits: true, monochrome: monochrome) { bundle in
                                let image = VUI.Image("source.png", bundle: bundle)
                                for custom in [false,true] {
                                    for linear in [false,true] {
                                        let label = "gray=\(monochrome) bits=\(bits) alpha=\(alpha) sourceLinear=\(sourceLinear) custom=\(custom) linear=\(linear)"
                                        let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                        let controlCommands = try XCTUnwrap(controlQueue.makeCommandBuffer())
                                        let control = try XCTUnwrap(GraphicsContext(
                                            sceneResources: SceneResources(), environment: .init(),
                                            viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                                            contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24),
                                            commandBuffer: controlCommands))
                                        let expected = try prepare(image, custom: custom, context: control, space: space).0
                                        let parent = try XCTUnwrap(expected.resource.parent as? RBBuffer)
                                        let buffer = try XCTUnwrap(parent.buffer as? TextureBuffer)
                                        let packedRow = 128 * expected.resource.texture.pixelFormat.bytesPerPixel
                                        let original = UnsafeRawBufferPointer(start: parent.contents, count: parent.length)
                                        var expectedBytes = Data()
                                        for y in 0..<128 {
                                            expectedBytes.append(contentsOf: original[(y * buffer.bytesPerRow)..<(y * buffer.bytesPerRow + packedRow)])
                                        }
                                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                                        let context = try XCTUnwrap(GraphicsContext(
                                            sceneResources: SceneResources(), environment: .init(),
                                            viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                                            contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24),
                                            commandBuffer: commands))
                                        let rejected = masked.rejectedBuffers
                                        masked.armed = true
                                        let frame = context.drawingBackend.renderFrame
                                        // Preparation and Frame publication are one Device-queue interval.
                                        let result = Result {
                                            try frame.device.withQueueContext {
                                                let value = try prepare(image, custom: custom, context: context, space: space)
                                                _ = frame.textureID(value.0.resource)
                                                return value
                                            }
                                        }
                                        XCTAssertEqual(masked.rejectedBuffers, rejected + 1, label)
                                        let (prepared, header) = try result.get()
                                        let resource = prepared.resource
                                        XCTAssertNil(resource.parent, label)
                                        XCTAssertFalse(resource.isView, label)
                                        XCTAssertEqual(resource.usage, 0, label)
                                        XCTAssertEqual(resource.swizzle, expected.resource.swizzle, label)
                                        XCTAssertEqual(resource.colorSpace, expected.resource.colorSpace, label)
                                        XCTAssertEqual(resource.texture.pixelFormat, expected.resource.texture.pixelFormat, label)
                                        let repeated = try prepare(image, custom: custom, context: context, space: space).0
                                        XCTAssertTrue(resource === repeated.resource, label)
                                        XCTAssertEqual(masked.rejectedBuffers, rejected + 1, label)
                                        let staging = try XCTUnwrap(masked.uploadStaging)
                                        let staged = UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: staging.length)
                                        let stagedRow = (packedRow + 255) / 256 * 256
                                        for y in 0..<128 {
                                            XCTAssertTrue(staged[(y * stagedRow + packedRow)..<((y + 1) * stagedRow)].allSatisfy { $0 == 0 }, label)
                                        }
                                        let row = (packedRow + 255) / 256 * 256
                                        let readback = try XCTUnwrap(masked.makeBuffer(length: row * 128,
                                            storageMode: .shared, cpuCacheMode: .defaultCache))
                                        try XCTUnwrap(readback.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: readback.length)
                                        readback.flush()
                                        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                                        copy.copy(from: try XCTUnwrap(masked.uploadBase),
                                            sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                                            to: readback,
                                            destinationOffset: .init(offset: 0, imageWidth: row / resource.texture.pixelFormat.bytesPerPixel, imageHeight: 128),
                                            size: .init(width: 128, height: 128, depth: 1))
                                        copy.endEncoding()
                                        context.finish()
                                        let done = expectation(description: label)
                                        commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                                        XCTAssertNoThrow(try commands.commit(), label)
                                        wait(for: [done], timeout: 15)
                                        let raw = UnsafeRawBufferPointer(start: try XCTUnwrap(readback.contents()), count: readback.length)
                                        var actual = Data()
                                        for y in 0..<128 {
                                            actual.append(contentsOf: raw[(y * row)..<(y * row + packedRow)])
                                            XCTAssertTrue(raw[(y * row + packedRow)..<((y + 1) * row)].allSatisfy { $0 == 0 }, label)
                                        }
                                        XCTAssertEqual(actual, expectedBytes, label)
                                        XCTAssertFalse(frame.hasInvalidResults, label)
                                        cases += 1
                                        masked.clearCapturedUpload()
                                        withExtendedLifetime((prepared, repeated, expected, header)) {}
                                    }
                                }
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(cases, 64)
            print("BITMAP_ALLOCATION_STORAGE \(cases)")
            withExtendedLifetime((controlLibrary, maskedLibrary)) {}
        }
    }
}

extension GraphicsContextBitmapPreparationTests {
    @MainActor
    func testNilBitmapBufferPreservesPublicDrawingAndRecordedFrames() async throws {
        try await checkBitmapBufferFallbackDrawing(monochrome: false)
    }

    @MainActor
    func testNilGrayscaleBitmapBufferPreservesPublicDrawingAndRecordedFrames() async throws {
        try await checkBitmapBufferFallbackDrawing(monochrome: true)
    }

    @MainActor
    private func checkBitmapBufferFallbackDrawing(monochrome: Bool) async throws {
        try await withGraphicsTestDeviceContext { backend in
            let baseQueue = try XCTUnwrap(backend.renderQueue())
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            let queue = masked.wrapping(baseQueue)
            let libraryOwner = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let library = ShaderLibrary(url: shaderURL)
            var images = 0
            for bits in [8,16] {
                for alpha in [false,true] {
                    for sourceLinear in [false,true] {
                        try withBundle(bits: bits, alpha: alpha, sourceLinear: sourceLinear,
                                       independent16Bits: true, monochrome: monochrome) { bundle in
                            for custom in [false,true] {
                                for linear in [false,true] {
                                    for interpolation in [VUI.Image.Interpolation.low] {
                                        var direct: [Bool: [[UInt8]]] = [:]
                                        for recorded in [false,true] {
                                            let key = "gray-\(monochrome)-\(bits)-\(alpha)-\(sourceLinear)-\(custom)-\(linear)-\(interpolation)-\(recorded)"
                                            var healthy: [[UInt8]] = []
                                            let referenceKey = "\(bits)-\(alpha)-\(sourceLinear)-\(custom)-\(linear)"
                                            let encoded = monochrome ? Self.grayscaleReferences[referenceKey] : Self.rgbNamedReferences[referenceKey]
                                            let stream = OutputStream.toMemory()
                                            guard case .success = decompress(input: InputStream(data: Data(base64Encoded: try XCTUnwrap(encoded))!),
                                                output: stream, algorithm: .zstd) else { return XCTFail("Invalid original bitmap reference") }
                                            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                                            for rejectsBuffer in [false,true] {
                                                let resources = SceneResources()
                                                let image = VUI.Image("source.png", bundle: bundle)
                                                let rejected = masked.rejectedBuffers
                                                var sourceID: UInt64?
                                                var outputs: [[UInt8]] = []
                                                for phase in 0..<4 {
                                                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                                                    let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                                    let targets = try XCTUnwrap(RenderTargetSet(device: masked,
                                                        resolution: CGSize(width: 24, height: 24),
                                                        colorFormat: .rgba8Unorm, colorSpace: space))
                                                    var context = try XCTUnwrap(GraphicsContext(sceneResources: resources, environment: .init(),
                                                        viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                                                        contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                                                    RBDrawingStateSetDefaultColorSpace(context.storage.state, space)
                                                    context.clear(with: .clear)
                                                    let resolved = context.resolve(image).resolved
                                                    guard case let .texture(header) = resolved.contents else {
                                                        return XCTFail("Missing original bitmap source: \(key)")
                                                    }
                                                    XCTAssertNotNil(header.bitmapSource, key)
                                                    if let sourceID { XCTAssertEqual(header.bitmapIdentifier, sourceID, key) }
                                                    else { sourceID = header.bitmapIdentifier }
                                                    if phase == 0 { masked.armed = rejectsBuffer }
                                                    func draw(_ drawing: inout GraphicsContext) {
                                                        if custom {
                                                            let shader = Shader(function: ShaderFunction(library: library, name: "bitmap_source"),
                                                                                arguments: [.image(image)])
                                                            drawing.fill(Path(CGRect(x: 0, y: 0, width: 16, height: 16)), with: .shader(shader),
                                                                         style: .init(antialiased: false))
                                                        } else {
                                                            drawing.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
                                                        }
                                                    }
                                                    if recorded {
                                                        var recording = context.recordingContext(size: CGSize(width: 24, height: 24))
                                                        draw(&recording)
                                                        recording.recording!.moveContents().draw(in: context)
                                                    } else { draw(&context) }
                                                    context.finish()
                                                    let done = expectation(description: key)
                                                    commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                                                    XCTAssertNoThrow(try commands.commit(), key)
                                                    wait(for: [done], timeout: 15)
                                                    XCTAssertEqual(masked.rejectedBuffers, rejected + (rejectsBuffer ? 1 : 0), key)
                                                    let frame = context.drawingBackend.renderFrame
                                                    let roots: [RBTexture] = frame.device.withQueueContext {
                                                        let snapshot = frame.textureSnapshot
                                                        let state = RBRenderQueue.EncoderState(device: frame.device, textures: snapshot)
                                                        var seen = Set<ObjectIdentifier>()
                                                        return (1..<snapshot.count).compactMap { index in
                                                            guard var texture = state.texture(at: UInt32(index)), texture.usage == 0,
                                                                  texture.texture.width == 128, texture.texture.height == 128 else { return nil }
                                                            while let parent = texture.parent as? RBTexture { texture = parent }
                                                            return seen.insert(ObjectIdentifier(texture)).inserted ? texture : nil
                                                        }
                                                    }
                                                    let root = try XCTUnwrap(roots.first, key+" fault=\(rejectsBuffer) phase=\(phase)")
                                                    if phase == 0 {
                                                        if rejectsBuffer { XCTAssertNil(root.parent, key) }
                                                        else { XCTAssertNotNil(root.parent as? RBBuffer, key) }
                                                    }
                                                    XCTAssertFalse(frame.hasInvalidResults, key)
                                                    let pixels = try readGraphicsRGBA8(
                                                        GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop), device: backend)
                                                    XCTAssertEqual(pixels.count, 24 * 24 * 4, key)
                                                    let nativeMaximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!
                                                    XCTAssertLessThanOrEqual(nativeMaximum, 2, key)
                                                    if custom {
                                                        for y in 0..<24 {
                                                            for x in 0..<24 where x >= 16 || y >= 16 {
                                                                XCTAssertTrue(pixels[(y * 24 + x) * 4..<(y * 24 + x + 1) * 4].allSatisfy { $0 == 0 }, key)
                                                            }
                                                        }
                                                    }
                                                    if rejectsBuffer {
                                                        let maximum = zip(pixels, healthy[phase]).map { abs(Int($0) - Int($1)) }.max()!
                                                        XCTAssertLessThanOrEqual(maximum, 2, key)
                                                    }
                                                    if let first = outputs.first { XCTAssertEqual(pixels, first, key) }
                                                    outputs.append(pixels)
                                                    images += 1
                                                    if let directory = ProcessInfo.processInfo.environment["VUI_BITMAP_ALLOCATION_CAPTURE_DIRECTORY"] {
                                                        let url = URL(fileURLWithPath: directory)
                                                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                                                        try Data(pixels).write(to: url.appendingPathComponent("\(key)-fault-\(rejectsBuffer)-phase-\(phase).rgba"))
                                                    }
                                                }
                                                if !rejectsBuffer { healthy = outputs }
                                                if recorded { XCTAssertEqual(outputs, direct[rejectsBuffer], key) }
                                                else { direct[rejectsBuffer] = outputs }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(images, 512)
            XCTAssertEqual(masked.rejectedBuffers, 64)
            print("BITMAP_ALLOCATION_PUBLIC gray=\(monochrome) images=\(images)")
            withExtendedLifetime(libraryOwner) {}
        }
    }
}

extension GraphicsContextBitmapPreparationTests {
    @MainActor
    func testBitmapViewAndUploadFailureUseDeviceDefaultThenRecover() async throws {
        try await checkBitmapConsumerDefaults(monochrome: false)
    }

    @MainActor
    func testGrayscaleViewAndUploadFailureUseDeviceDefaultThenRecover() async throws {
        try await checkBitmapConsumerDefaults(monochrome: true)
    }

    @MainActor
    private func checkBitmapConsumerDefaults(monochrome: Bool) async throws {
        try await withGraphicsTestDeviceContext { backend in
            let baseQueue = try XCTUnwrap(backend.renderQueue())
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            let queue = masked.wrapping(baseQueue)
            let libraryOwner = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let library = ShaderLibrary(url: shaderURL)
            var defaultIdentity: ObjectIdentifier?
            var defaultGPUIdentity: ObjectIdentifier?
            var images = 0
            for bits in [8,16] {
                for alpha in [false,true] {
                    for sourceLinear in [false,true] {
                        try withBundle(bits: bits, alpha: alpha, sourceLinear: sourceLinear,
                                       independent16Bits: true, monochrome: monochrome) { bundle in
                            for custom in [false,true] {
                                for linear in [false,true] {
                                    for mode in [BitmapBufferFaultDevice.FailureMode.view, .bufferAndTexture] {
                                        var direct: [[UInt8]] = []
                                        for recorded in [false,true] {
                                            let key = "gray-\(monochrome)-\(bits)-\(alpha)-\(sourceLinear)-\(custom)-\(linear)-\(mode)-\(recorded)"
                                            let referenceKey = "\(bits)-\(alpha)-\(sourceLinear)-\(custom)-\(linear)"
                                            let encoded = monochrome ? Self.grayscaleReferences[referenceKey] : Self.rgbNamedReferences[referenceKey]
                                            let stream = OutputStream.toMemory()
                                            guard case .success = decompress(input: InputStream(data: Data(base64Encoded: try XCTUnwrap(encoded))!),
                                                output: stream, algorithm: .zstd) else { return XCTFail("Invalid original bitmap reference") }
                                            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                                            let resources = SceneResources()
                                            let image = VUI.Image("source.png", bundle: bundle)
                                            let before = (masked.rejectedBuffers, masked.rejectedViews, masked.rejectedTextures)
                                            masked.failureMode = mode
                                            var outputs: [[UInt8]] = []
                                            var sourceID: UInt64?
                                            for phase in 0..<4 {
                                                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                                                let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                                let targets = try XCTUnwrap(RenderTargetSet(device: masked,
                                                    resolution: CGSize(width: 24, height: 24),
                                                    colorFormat: .rgba8Unorm, colorSpace: space))
                                                var context = try XCTUnwrap(GraphicsContext(sceneResources: resources, environment: .init(),
                                                    viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                                                    contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                                                RBDrawingStateSetDefaultColorSpace(context.storage.state, space)
                                                context.clear(with: .clear)
                                                let resolved = context.resolve(image).resolved
                                                guard case let .texture(header) = resolved.contents else {
                                                    return XCTFail("Missing original bitmap source: \(key)")
                                                }
                                                XCTAssertNotNil(header.bitmapSource, key)
                                                if let sourceID { XCTAssertEqual(header.bitmapIdentifier, sourceID, key) }
                                                else { sourceID = header.bitmapIdentifier }
                                                if phase == 0 { masked.armed = true }
                                                func draw(_ drawing: inout GraphicsContext) {
                                                    if custom {
                                                        let shader = Shader(function: ShaderFunction(library: library, name: "bitmap_source"),
                                                                            arguments: [.image(image)])
                                                        drawing.fill(Path(CGRect(x: 0, y: 0, width: 16, height: 16)), with: .shader(shader),
                                                                     style: .init(antialiased: false))
                                                    } else {
                                                        drawing.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
                                                    }
                                                }
                                                if recorded {
                                                    var recording = context.recordingContext(size: CGSize(width: 24, height: 24))
                                                    draw(&recording)
                                                    recording.recording!.moveContents().draw(in: context)
                                                } else { draw(&context) }
                                                context.finish()
                                                let done = expectation(description: key)
                                                commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                                                XCTAssertNoThrow(try commands.commit(), key)
                                                wait(for: [done], timeout: 15)
                                                XCTAssertEqual(masked.rejectedBuffers, before.0 + (mode == .bufferAndTexture ? 1 : 0), key)
                                                XCTAssertEqual(masked.rejectedViews, before.1 + (mode == .view ? 1 : 0), key)
                                                XCTAssertEqual(masked.rejectedTextures, before.2 + (mode == .bufferAndTexture ? 1 : 0), key)
                                                let frame = context.drawingBackend.renderFrame
                                                XCTAssertFalse(frame.hasInvalidResults, key)
                                                let pixels = try readGraphicsRGBA8(
                                                    GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop), device: backend)
                                                XCTAssertEqual(pixels.count, 24 * 24 * 4, key)
                                                if phase == 0 {
                                                    var yellow = [UInt8](repeating: 0, count: 24 * 24 * 4)
                                                    for y in 0..<24 {
                                                        for x in 0..<24 where !custom || x < 16 && y < 16 {
                                                            yellow.replaceSubrange((y * 24 + x) * 4..<(y * 24 + x + 1) * 4,
                                                                                   with: [255,255,0,255])
                                                        }
                                                    }
                                                    XCTAssertEqual(pixels, yellow, key)
                                                    let defaults: [RBTexture] = frame.device.withQueueContext {
                                                        if let cache = frame.device.textureCache(header, create: false) {
                                                            XCTAssertNil(cache.findEntry(.init(color: space, flags: custom ? 24 : 0)), key)
                                                        }
                                                        let snapshot = frame.textureSnapshot
                                                        let state = RBRenderQueue.EncoderState(device: frame.device, textures: snapshot)
                                                        var seen = Set<ObjectIdentifier>()
                                                        return (1..<snapshot.count).compactMap { index in
                                                            guard let texture = state.texture(at: UInt32(index)), texture.usage == 0,
                                                                  texture.texture.pixelFormat == .bgra8Unorm,
                                                                  texture.texture.width == 1, texture.texture.height == 1 else { return nil }
                                                            return seen.insert(ObjectIdentifier(texture)).inserted ? texture : nil
                                                        }
                                                    }
                                                    XCTAssertEqual(defaults.count, 1, key)
                                                    let fallback = try XCTUnwrap(defaults.first, key)
                                                    XCTAssertNil(fallback.parent, key)
                                                    XCTAssertEqual(fallback.colorSpace, .sRGB, key)
                                                    XCTAssertEqual(fallback.swizzle, 0, key)
                                                    XCTAssertFalse(fallback.isView, key)
                                                    XCTAssertTrue(fallback.ownerContext === frame.device, key)
                                                    if let defaultIdentity { XCTAssertEqual(ObjectIdentifier(fallback), defaultIdentity, key) }
                                                    else { defaultIdentity = ObjectIdentifier(fallback) }
                                                    if let defaultGPUIdentity { XCTAssertEqual(ObjectIdentifier(fallback.texture), defaultGPUIdentity, key) }
                                                    else { defaultGPUIdentity = ObjectIdentifier(fallback.texture) }
                                                } else {
                                                    let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!
                                                    XCTAssertLessThanOrEqual(maximum, 2, key)
                                                    if phase > 1 { XCTAssertEqual(pixels, outputs[1], key) }
                                                }
                                                if custom {
                                                    for y in 0..<24 {
                                                        for x in 0..<24 where x >= 16 || y >= 16 {
                                                            XCTAssertTrue(pixels[(y * 24 + x) * 4..<(y * 24 + x + 1) * 4].allSatisfy { $0 == 0 }, key)
                                                        }
                                                    }
                                                }
                                                outputs.append(pixels)
                                                images += 1
                                                if let directory = ProcessInfo.processInfo.environment["VUI_BITMAP_DEFAULT_CAPTURE_DIRECTORY"] {
                                                    let url = URL(fileURLWithPath: directory)
                                                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                                                    try Data(pixels).write(to: url.appendingPathComponent("\(key)-phase-\(phase).rgba"))
                                                }
                                            }
                                            if recorded { XCTAssertEqual(outputs, direct, key) }
                                            else { direct = outputs }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(images, 512)
            print("BITMAP_CONSUMER_DEFAULT_PUBLIC gray=\(monochrome) images=\(images)")
            XCTAssertEqual(masked.defaultTextureAllocations, 1)
            withExtendedLifetime(libraryOwner) {}
        }
    }

    @MainActor
    func testMissingDefaultGPUKeepsOneLogicalDeviceOwner() async throws {
        try await withGraphicsTestDeviceContext { backend in
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            masked.rejectsDefaultTexture = true
            let queue = masked.wrapping(try XCTUnwrap(backend.renderQueue()))
            let owner = RBDevice(device: masked)
            let device = owner.rbDevice
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            try device.withQueueContext {
                let first = try XCTUnwrap(device.invalidTexture(on: commands))
                masked.rejectsDefaultTexture = false
                let second = try XCTUnwrap(device.invalidTexture(on: commands))
                XCTAssertTrue(first === second)
                XCTAssertEqual(masked.defaultTextureAllocations, 1, "The logical default is cached")
                XCTAssertNil(first.gpuTexture)
                XCTAssertEqual(first.allocatedSize, 0)
                XCTAssertEqual(first.colorSpace, .sRGB)
                XCTAssertEqual(first.usage, 0)
                XCTAssertEqual(first.swizzle, 0)
                XCTAssertNil(first.parent)
                XCTAssertFalse(first.isView)
                XCTAssertTrue(first.ownerContext === device)
                XCTAssertEqual(first.ownerCount, 1)
                XCTAssertTrue(first.prepareForSampling(on: commands))
                for _ in 0..<2 {
                    var frame: RBRenderFrame? = RBRenderFrame(device: device)
                    let id = frame!.textureID(first)
                    XCTAssertNotEqual(id, 0)
                    XCTAssertEqual(frame!.textureID(first), id)
                    XCTAssertEqual(first.ownerCount, 2)
                    let state = RBRenderQueue.EncoderState(device: device, textures: frame!.textureSnapshot)
                    XCTAssertTrue(state.texture(at: id) === first)
                    XCTAssertFalse(frame!.hasInvalidResults)
                    frame = nil
                    XCTAssertEqual(first.ownerCount, 1)
                }
            }
            let independent = RBDevice(device: masked)
            let healthy = try XCTUnwrap(independent.rbDevice.withQueueContext {
                independent.rbDevice.invalidTexture(on: commands)
            })
            XCTAssertNotNil(healthy.gpuTexture)
            XCTAssertEqual(masked.defaultTextureAllocations, 2)
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.endEncoding()
            let done = expectation(description: "Independent default upload")
            commands.addCompletedHandler { @Sendable _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 15)
            withExtendedLifetime((owner, independent)) {}
        }
    }

    @MainActor
    func testMissingDefaultGPUReachesOrdinaryAndCustomConsumersThenRecovers() async throws {
        try await withGraphicsTestDeviceContext { backend in
            XCTAssertTrue(backend.device.features.contains(.nullResourceBindings))
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            masked.failureMode = .view
            masked.rejectsDefaultTexture = true
            let queue = masked.wrapping(try XCTUnwrap(backend.renderQueue()))
            let libraryOwner = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            let url = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let library = ShaderLibrary(url: url)
            var defaultIdentity: ObjectIdentifier?
            var sourceIDs = Set<UInt64>()
            var metadata: [[String: Any]] = []
            for custom in [false,true] {
                for linear in [false,true] {
                    let referenceKey = "8-false-false-\(custom)-\(linear)"
                    let stream = OutputStream.toMemory()
                    guard case .success = decompress(input: InputStream(data: Data(base64Encoded:
                        try XCTUnwrap(Self.rgbNamedReferences[referenceKey]))!), output: stream, algorithm: .zstd)
                    else { return XCTFail("Invalid original bitmap reference") }
                    let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                    var recoveredDirect: [[UInt8]] = []
                    for recorded in [false,true] {
                        var recovered: [[UInt8]] = []
                        for phase in 0..<4 {
                            try withBundle(bits: 8, alpha: false) { bundle in
                                let key = "custom-\(custom)-linear-\(linear)-recorded-\(recorded)-phase-\(phase)"
                                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                                commands.captureVertices = true
                                let space: RBColorSpace = linear ? .linearSRGB : .sRGB
                                let targets = try XCTUnwrap(RenderTargetSet(device: masked,
                                    resolution: CGSize(width: 24, height: 24), colorFormat: .rgba8Unorm, colorSpace: space))
                                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                                    viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                                    contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                                RBDrawingStateSetDefaultColorSpace(context.storage.state, space)
                                context.clear(with: .clear)
                                let image = VUI.Image("source.png", bundle: bundle)
                                guard case let .texture(header) = context.resolve(image).resolved.contents else {
                                    return XCTFail("Missing original bitmap source")
                                }
                                XCTAssertTrue(sourceIDs.insert(try XCTUnwrap(header.bitmapIdentifier)).inserted, key)
                                let rejectedBefore = masked.rejectedViews
                                let nilBefore = masked.nilTextureBindings
                                masked.armed = phase < 2
                                func draw(_ drawing: inout GraphicsContext) {
                                    if custom {
                                        let shader = Shader(function: ShaderFunction(library: library, name: "bitmap_source"),
                                                            arguments: [.image(image)])
                                        drawing.fill(Path(CGRect(x: 0, y: 0, width: 16, height: 16)), with: .shader(shader),
                                                     style: .init(antialiased: false))
                                    } else {
                                        drawing.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
                                    }
                                }
                                if recorded {
                                    var recording = context.recordingContext(size: CGSize(width: 24, height: 24))
                                    draw(&recording)
                                    recording.recording!.moveContents().draw(in: context)
                                } else { draw(&context) }
                                context.finish()
                                let done = expectation(description: key)
                                commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                                XCTAssertNoThrow(try commands.commit(), key)
                                wait(for: [done], timeout: 15)
                                let frame = context.drawingBackend.renderFrame
                                XCTAssertFalse(frame.hasInvalidResults, key)
                                let draws = commands.encoders.reduce(0) { $0 + $1.drawBindings.count }
                                XCTAssertGreaterThan(draws, 0, key)
                                let pixels = try readGraphicsRGBA8(
                                    GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop), device: backend)
                                XCTAssertEqual(pixels.count, 24 * 24 * 4, key)
                                if phase < 2 {
                                    XCTAssertEqual(masked.rejectedViews, rejectedBefore + 1, key)
                                    XCTAssertGreaterThan(masked.nilTextureBindings, nilBefore, key)
                                    try frame.device.withQueueContext {
                                        if let cache = frame.device.textureCache(header, create: false) {
                                            XCTAssertNil(cache.findEntry(.init(color: space, flags: custom ? 24 : 0)), key)
                                        }
                                        let state = RBRenderQueue.EncoderState(device: frame.device, textures: frame.textureSnapshot)
                                        let defaults = (1..<frame.textureSnapshot.count).compactMap { state.texture(at: UInt32($0)) }
                                            .filter { $0.gpuTexture == nil }
                                        let fallback = try XCTUnwrap(defaults.first, key)
                                        XCTAssertEqual(defaults.count, 1, key)
                                        XCTAssertEqual(fallback.ownerCount, 2, key)
                                        XCTAssertTrue(fallback.ownerContext === frame.device, key)
                                        if let defaultIdentity { XCTAssertEqual(ObjectIdentifier(fallback), defaultIdentity, key) }
                                        else { defaultIdentity = ObjectIdentifier(fallback) }
                                    }
                                } else {
                                    XCTAssertEqual(masked.rejectedViews, rejectedBefore, key)
                                    XCTAssertEqual(masked.nilTextureBindings, nilBefore, key)
                                    XCTAssertLessThanOrEqual(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!, 2, key)
                                    recovered.append(pixels)
                                }
                                // Sampling an absent Metal texture has no portable color contract.
                                // Pixels outside Custom coverage never access that texture.
                                if custom {
                                    for y in 0..<24 {
                                        for x in 0..<24 where x >= 16 || y >= 16 {
                                            XCTAssertTrue(pixels[(y * 24 + x) * 4..<(y * 24 + x + 1) * 4].allSatisfy { $0 == 0 }, key)
                                        }
                                    }
                                }
                                metadata.append(["key": key, "nilBindings": masked.nilTextureBindings - nilBefore,
                                                 "draws": draws, "validFrame": !frame.hasInvalidResults])
                                if let directory = ProcessInfo.processInfo.environment["VUI_BITMAP_GPULESS_DEFAULT_CAPTURE_DIRECTORY"] {
                                    let root = URL(fileURLWithPath: directory)
                                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                                    try Data(pixels).write(to: root.appendingPathComponent(key + ".rgba"))
                                }
                            }
                        }
                        XCTAssertEqual(recovered[0], recovered[1])
                        if recorded { XCTAssertEqual(recovered, recoveredDirect) }
                        else { recoveredDirect = recovered }
                    }
                }
            }
            XCTAssertEqual(sourceIDs.count, 32)
            XCTAssertEqual(masked.rejectedViews, 16)
            XCTAssertEqual(masked.defaultTextureAllocations, 1)
            XCTAssertEqual(metadata.count, 32)
            if let directory = ProcessInfo.processInfo.environment["VUI_BITMAP_GPULESS_DEFAULT_CAPTURE_DIRECTORY"] {
                let data = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys, .prettyPrinted])
                try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("metadata.json"))
            }
            print("BITMAP_GPULESS_DEFAULT_PUBLIC sources=32 rejected=16 defaultAllocations=1")
            withExtendedLifetime(libraryOwner) {}
        }
    }

    @MainActor
    func testMissingDefaultGPUReachesPathAndCoverageConsumers() async throws {
        try await withGraphicsTestDeviceContext { backend in
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            masked.failureMode = .view
            masked.rejectsDefaultTexture = true
            let queue = masked.wrapping(try XCTUnwrap(backend.renderQueue()))
            let libraryOwner = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            for clipping in [false,true] {
                var direct: [UInt8] = []
                for recorded in [false,true] {
                    var recovered: [UInt8] = []
                    for phase in 0..<3 {
                        try withBundle(bits: 8, alpha: false) { bundle in
                            let key = "clip-\(clipping)-recorded-\(recorded)-phase-\(phase)"
                            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                            commands.captureVertices = true
                            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                                viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                                contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: commands))
                            context.clear(with: .clear)
                            let image = VUI.Image("source.png", bundle: bundle)
                            let nilBefore = masked.nilTextureBindings
                            masked.armed = phase == 0
                            func draw(_ drawing: inout GraphicsContext) {
                                if clipping {
                                    drawing.clipToLayer { layer in
                                        layer.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
                                    }
                                    drawing.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)), with: .color(.red))
                                } else {
                                    var path = Path()
                                    path.move(to: CGPoint(x: 2, y: 2))
                                    path.addLine(to: CGPoint(x: 20, y: 4))
                                    path.addLine(to: CGPoint(x: 8, y: 20))
                                    path.closeSubpath()
                                    drawing.fill(path, with: .tiledImage(image), style: .init(antialiased: false))
                                }
                            }
                            if recorded {
                                var recording = context.recordingContext(size: CGSize(width: 24, height: 24))
                                draw(&recording)
                                recording.recording!.moveContents().draw(in: context)
                            } else { draw(&context) }
                            context.finish()
                            let done = expectation(description: key)
                            commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                            XCTAssertNoThrow(try commands.commit(), key)
                            wait(for: [done], timeout: 15)
                            XCTAssertFalse(context.drawingBackend.renderFrame.hasInvalidResults, key)
                            XCTAssertGreaterThan(commands.encoders.reduce(0) { $0 + $1.drawBindings.count }, 0, key)
                            let pixels = try readGraphicsRGBA8(
                                GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop), device: backend)
                            if phase == 0 {
                                XCTAssertGreaterThan(masked.nilTextureBindings, nilBefore, key)
                            } else {
                                XCTAssertEqual(masked.nilTextureBindings, nilBefore, key)
                                if phase == 1 { recovered = pixels }
                                else { XCTAssertEqual(pixels, recovered, key) }
                            }
                            if let directory = ProcessInfo.processInfo.environment["VUI_BITMAP_GPULESS_DEFAULT_CAPTURE_DIRECTORY"] {
                                let root = URL(fileURLWithPath: directory)
                                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                                try Data(pixels).write(to: root.appendingPathComponent(key + ".rgba"))
                            }
                        }
                    }
                    if recorded {
                        XCTAssertEqual(recovered.count, direct.count)
                        XCTAssertLessThanOrEqual(zip(recovered, direct).map { abs(Int($0) - Int($1)) }.max()!, 2)
                    } else { direct = recovered }
                }
            }
            XCTAssertEqual(masked.rejectedViews, 4)
            XCTAssertEqual(masked.defaultTextureAllocations, 1)
            print("BITMAP_GPULESS_DEFAULT_PATH sources=12 rejected=4 defaultAllocations=1")
            withExtendedLifetime(libraryOwner) {}
        }
    }

    @MainActor
    func testMissingDefaultGPUDoesNotBindWithoutNullResourceCapability() async throws {
        try await withGraphicsTestDeviceContext { backend in
            let masked = BitmapBufferFaultDevice(backend.device,
                features: backend.device.features.subtracting(.nullResourceBindings))
            let queue = masked.wrapping(try XCTUnwrap(backend.renderQueue()))
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            for interpolation in [VUI.Image.Interpolation.none, .low, .medium, .high] {
                XCTAssertNil(resources.makeImageBindingSet(nil, interpolation: interpolation))
            }
            XCTAssertEqual(masked.nilTextureBindings, 0)
        }
    }

    @MainActor
    func testBitmapDefaultIsOwnedByEachLogicalDeviceAndKeepsOriginalBytes() async throws {
        try await withGraphicsTestDeviceContext { backend in
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            let queue = masked.wrapping(try XCTUnwrap(backend.renderQueue()))
            let first = RBDevice(device: masked)
            let second = RBDevice(device: masked)
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let a = try XCTUnwrap(first.rbDevice.withQueueContext { first.rbDevice.invalidTexture(on: commands) })
            let b = try XCTUnwrap(second.rbDevice.withQueueContext { second.rbDevice.invalidTexture(on: commands) })
            XCTAssertFalse(a === b)
            XCTAssertFalse(a.texture === b.texture)
            XCTAssertTrue(first.rbDevice.withQueueContext { first.rbDevice.invalidTexture(on: commands) } === a)
            XCTAssertTrue(second.rbDevice.withQueueContext { second.rbDevice.invalidTexture(on: commands) } === b)
            XCTAssertEqual(masked.defaultTextureAllocations, 2)
            for (resource, owner) in [(a,first.rbDevice),(b,second.rbDevice)] {
                XCTAssertEqual(resource.texture.width, 1)
                XCTAssertEqual(resource.texture.height, 1)
                XCTAssertEqual(resource.texture.pixelFormat, .bgra8Unorm)
                XCTAssertEqual(resource.colorSpace, .sRGB)
                XCTAssertEqual(resource.usage, 0)
                XCTAssertEqual(resource.swizzle, 0)
                XCTAssertNil(resource.parent)
                XCTAssertTrue(resource.ownerContext === owner)
                XCTAssertEqual(resource.ownerCount, 1)
            }
            let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
            encoder.endEncoding()
            let done = expectation(description: "Default initialization")
            commands.addCompletedHandler { @Sendable _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 15)
            for resource in [a,b] {
                let readback = try XCTUnwrap(backend.makeCPUAccessible(
                    texture: GraphicsDeviceFeatureMask.unwrappedTexture(resource.texture)))
                let contents = try XCTUnwrap(readback.contents())
                XCTAssertEqual(Array(UnsafeRawBufferPointer(start: contents, count: 4)), [0,255,255,255])
            }
            withExtendedLifetime((first,second,a,b)) {}
        }
    }

    @MainActor
    func testCustomStrokeCollectionObservesPreparedBitmapOwnersAndCompleteOutputs() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "primitive_stroke_bitmap", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid primitive stroke bitmap reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 12*2304)
        try await withGraphicsTestDeviceContext { real in
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let library = ShaderLibrary(url: shaderURL)
            for scene in 0..<12 {
                var control: [UInt8]?
                for recorded in [false, true] {
                    for collects in [false, true] {
                        let label = "\(scene)-\(recorded)-\(collects)"
                        let fault = StrokeBitmapCollectionDevice(real.device, features: real.device.features)
                        fault.collects = collects
                        let queue = fault.wrapping(try XCTUnwrap(real.renderQueue()))
                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                            viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                            contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: commands))
                        fault.frame = context.drawingBackend.renderFrame
                        defer { fault.frame = nil }
                        context.clear(with: .clear)
                        try withBundle(bits: 8, alpha: false) { bundle in
                            let image = VUI.Image("source.png", bundle: bundle)
                            let shader = Shader(function: ShaderFunction(library: library, name: "bitmap_source"),
                                                arguments: [.image(image)])
                            func draw(_ context: inout GraphicsContext) {
                                context.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                                             style: .init(antialiased: false))
                                let rect = CGRect(x: 4, y: 5, width: 16, height: 14)
                                var path = Path()
                                let kind = scene%6
                                switch kind {
                                case 0: path = Path(rect)
                                case 1: path = Path(ellipseIn: rect)
                                case 2: path = Path(roundedRect: rect, cornerRadius: 3)
                                case 3:
                                    path.move(to: CGPoint(x: 4, y: 12))
                                    path.addLine(to: CGPoint(x: 20, y: 12))
                                default:
                                    path.move(to: CGPoint(x: 3, y: 4))
                                    path.addCurve(to: CGPoint(x: 21, y: 20),
                                        control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                                }
                                let style = StrokeStyle(lineWidth: 3, dash: kind == 5 ? [2,3] : [],
                                                        dashPhase: kind == 5 ? 1 : 0)
                                if scene < 6 { context.stroke(path, with: .shader(shader), style: style) }
                                else { context.fill(path.strokedPath(style), with: .shader(shader),
                                                    style: .init(antialiased: true)) }
                            }
                            if recorded {
                                var recording = context.recordingContext(size: CGSize(width: 24, height: 24))
                                draw(&recording)
                                recording.recording!.moveContents().draw(in: context)
                            } else { draw(&context) }
                            context.finish()
                            fault.frame!.device.queue.sync {}
                            XCTAssertTrue(fault.observedBinding, label)
                            if collects {
                                XCTAssertTrue(fault.observedFrameOwner, "Collection sees registered source: \(label)")
                                if scene < 3 { XCTAssertNotNil(fault.observedPassOwner, label) }
                                if let owned = fault.observedPassOwner {
                                    XCTAssertTrue(owned, "Collection before consuming pass sees registered source: \(label)")
                                }
                            }
                            let done = expectation(description: "Custom stroke bitmap \(label)")
                            commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                            XCTAssertNoThrow(try commands.commit())
                            wait(for: [done], timeout: 15)
                            XCTAssertFalse(fault.frame!.hasInvalidResults, label)
                            let pixels = try readGraphicsRGBA8(
                                GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop), device: real,
                                clampsRGBToAlpha: false)
                            XCTAssertTrue(pixels.contains { $0 != 0 }, label)
                            let original = reference[scene*2304..<(scene+1)*2304]
                            let maximum = zip(pixels, original).map { abs(Int($0)-Int($1)) }.max() ?? 0
                            XCTAssertLessThanOrEqual(maximum, 2, "Original stroke bitmap: \(label)")
                            if let control { XCTAssertEqual(pixels, control, label) }
                            else { control = pixels }
                            if let root = ProcessInfo.processInfo.environment["VUI_STROKE_BITMAP_EXPORT"] {
                                let folder = URL(fileURLWithPath: root)
                                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                                try Data(pixels).write(to: folder.appendingPathComponent("\(label).rgba"))
                            }
                            withExtendedLifetime((shader, image, context, queue)) {}
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testRejectedCustomArgumentsDoNotRequestBitmapDefault() async throws {
        try await withGraphicsTestDeviceContext { backend in
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            let queue = masked.wrapping(try XCTUnwrap(backend.renderQueue()))
            let libraryOwner = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "bitmap_source.frag", withExtension: "spv"))
            let library = ShaderLibrary(url: shaderURL)
            try withBundle(bits: 8) { bundle in
                let image = VUI.Image("source.png", bundle: bundle)
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: commands))
                context.clear(with: .clear)
                let function = ShaderFunction(library: library, name: "bitmap_source")
                let valid = Shader(function: function, arguments: [.image(image)])
                    .makeRBShader(in: context.environment, context: context)
                let frame = context.drawingBackend.renderFrame
                let admitted = try frame.device.withQueueContext {
                    try valid.closure.function.function(in: frame, closure: valid.closure, usage: .shapeStyle)
                }
                XCTAssertEqual(admitted.info.params.count, 1)
                let invalid = Shader(function: function, arguments: [.image(image),.float(1)])
                let plan = invalid.makeRBShader(in: context.environment, context: context)
                XCTAssertThrowsError(try admitted.info.prepareArguments(plan.closure.arguments))
                masked.failureMode = .view
                masked.armed = true
                context.fill(Path(CGRect(x: 0, y: 0, width: 16, height: 16)), with: .shader(invalid),
                             style: .init(antialiased: false))
                context.finish()
                let done = expectation(description: "Rejected image argument")
                commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 15)
                XCTAssertEqual(masked.rejectedViews, 1)
                XCTAssertEqual(masked.defaultTextureAllocations, 0)
                XCTAssertFalse(frame.hasInvalidResults)
                let pixels = try readGraphicsRGBA8(
                    GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop), device: backend)
                XCTAssertTrue(pixels.allSatisfy { $0 == 0 })
            }
            withExtendedLifetime(libraryOwner) {}
        }
    }
}

// This queue only injects dependency submission failure. It does not represent
// another physical GPU queue; the independent-queue guard below uses real ones.
private final class BitmapDependencyQueue: CommandQueue, @unchecked Sendable {
    let base: CommandQueue
    var device: GraphicsDevice { base.device }
    var flags: CommandQueueFlags { base.flags }
    var rejectsDependencies = true
    private(set) var requested = 0
    init(_ base: CommandQueue) { self.base = base }
    func makeCommandBuffer() -> CommandBuffer? {
        requested += 1
        guard !rejectsDependencies, let commands = base.makeCommandBuffer() else { return nil }
        return BitmapDependencyCommands(base: commands, queue: self)
    }
    @MainActor
    func makeSwapChain(target: any VVD.Window) -> SwapChain? { base.makeSwapChain(target: target) }
}

private struct BitmapDependencyCommands: CommandBuffer {
    let base: CommandBuffer
    let queue: CommandQueue
    var commandQueue: CommandQueue { queue }
    var device: GraphicsDevice { base.device }
    var status: CommandBufferStatus { base.status }
    func makeRenderCommandEncoder(descriptor: RenderPassDescriptor) -> RenderCommandEncoder? {
        base.makeRenderCommandEncoder(descriptor: descriptor)
    }
    func makeComputeCommandEncoder() -> ComputeCommandEncoder? { base.makeComputeCommandEncoder() }
    func makeCopyCommandEncoder() -> CopyCommandEncoder? { base.makeCopyCommandEncoder() }
    func encodeWaitEvent(_ event: GPUEvent) { base.encodeWaitEvent(event) }
    func encodeSignalEvent(_ event: GPUEvent) { base.encodeSignalEvent(event) }
    func encodeWaitSemaphore(_ semaphore: GPUSemaphore, value: UInt64) {
        base.encodeWaitSemaphore(semaphore, value: value)
    }
    func encodeSignalSemaphore(_ semaphore: GPUSemaphore, value: UInt64) {
        base.encodeSignalSemaphore(semaphore, value: value)
    }
    func addCompletedHandler(_ handler: @escaping @Sendable (CommandBuffer) -> Void) { base.addCompletedHandler(handler) }
    func addCompletedHandler(_ handler: @escaping @Sendable (CommandBuffer, CommandBufferError?) -> Void) {
        base.addCompletedHandler(handler)
    }
    func commit() throws(CommandBufferError) { try base.commit() }
}

extension GraphicsContextBitmapPreparationTests {
    @MainActor
    func testBitmapDependencyFailureKeepsCachedOwnerWithoutReallocation() async throws {
        try await withGraphicsTestDeviceContext { backend in
            let baseQueue = try XCTUnwrap(backend.renderQueue())
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            let queue = masked.wrapping(baseQueue)
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: commands))
            try withBundle(bits: 8, alpha: true, sourceLinear: false) { bundle in
                let prepared = try prepare(VUI.Image("source.png", bundle: bundle), custom: false,
                                           context: context, space: .sRGB)
                let owner = prepared.0
                let frame = context.drawingBackend.renderFrame
                let cache = try frame.device.withQueueContext {
                    try XCTUnwrap(frame.device.textureCache(prepared.1, create: false))
                }
                let failedQueue = BitmapDependencyQueue(queue)
                let failedCommands = BitmapDependencyCommands(base: commands, queue: failedQueue)
                let params = RBRenderParams(frame: frame, commandBuffer: failedCommands,
                    deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                    format: .rgba8Unorm, size: SIMD2(24,24))
                let ready = try XCTUnwrap(masked.makeSemaphore())
                let upload = owner.resource.setUpload(ready: ready, producer: queue)
                let allocations = masked.textureBufferRequests
                try frame.device.withQueueContext {
                    let requests = [RBTextureCache.Params(color: .sRGB),
                                    RBTextureCache.Params(color: .linearSRGB, flags: 8),
                                    RBTextureCache.Params(color: .sRGB, level: 1)]
                    for request in requests {
                        let before = failedQueue.requested
                        XCTAssertNil(cache.prepare(request, params: params))
                        XCTAssertEqual(failedQueue.requested, before + 1)
                        XCTAssertEqual(masked.textureBufferRequests, allocations)
                        XCTAssertNotNil(cache.findEntry(.init(color: .sRGB)))
                    }
                    let before = failedQueue.requested
                    XCTAssertNil(cache.prepareBitmap(in: frame, commands: failedCommands))
                    XCTAssertEqual(failedQueue.requested, before + 1)
                    XCTAssertEqual(masked.textureBufferRequests, allocations)
                    upload.complete(error: nil)
                    let restored = try XCTUnwrap(cache.prepare(.init(color: .sRGB), params: params))
                    XCTAssertTrue(restored === owner.resource)
                    XCTAssertEqual(failedQueue.requested, before + 1)
                    XCTAssertEqual(masked.textureBufferRequests, allocations)
                }
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
            }
        }
    }

    @MainActor
    func testPendingBitmapUploadAndCachedViewWaitForRealProducerQueue() async throws {
        try await withGraphicsTestDeviceContext { backend in
            let producerBase = try XCTUnwrap(backend.renderQueue())
            guard let consumerBase = backend.device.makeCommandQueue(flags: .render),
                  let release = backend.device.makeCommandQueue(flags: .render) else {
                throw XCTSkip("The device needs three independent queues for the blocked bitmap producer control")
            }
            let masked = BitmapBufferFaultDevice(backend.device, features: backend.device.features)
            let producer = masked.wrapping(producerBase)
            let consumer = masked.wrapping(consumerBase)
            for usesCachedView in [false,true] {
                try withBundle(bits: 8, alpha: true, sourceLinear: false) { bundle in
                    let image = VUI.Image("source.png", bundle: bundle)
                    let sourceCommands = try XCTUnwrap(producer.makeCommandBuffer())
                    let source = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: sourceCommands))
                    let commands = try XCTUnwrap(consumer.makeCommandBuffer())
                    let destination = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(x: 0, y: 0, width: 128, height: 128), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: CGSize(width: 128, height: 128), commandBuffer: commands))
                    // Pipeline setup may submit GPU work. Finish it before blocking.
                    _ = source.deviceResources
                    _ = destination.deviceResources
                    let gate = try XCTUnwrap(backend.device.makeSemaphore())
                    let blocked = try XCTUnwrap(producerBase.makeCommandBuffer())
                    let unblock = try XCTUnwrap(release.makeCommandBuffer())
                    unblock.encodeSignalSemaphore(gate, value: 1)
                    var released = false
                    defer { if !released { XCTAssertNoThrow(try unblock.commit()) } }
                    blocked.encodeWaitSemaphore(gate, value: 1)
                    XCTAssertNoThrow(try blocked.commit())
                    let rejected = masked.rejectedBuffers
                    masked.armed = true
                    let prepared = try prepare(image, custom: false, context: source, space: .sRGB)
                    XCTAssertEqual(masked.rejectedBuffers, rejected + 1)
                    XCTAssertNil(prepared.0.resource.parent)
                    let sourceFrame = source.drawingBackend.renderFrame
                    let cache = try sourceFrame.device.withQueueContext {
                        try XCTUnwrap(sourceFrame.device.textureCache(prepared.1, create: false))
                    }
                    let request = RBTextureCache.Params(color: usesCachedView ? .linearSRGB : .sRGB,
                                                        flags: usesCachedView ? 8 : 0)
                    let sourceParams = RBRenderParams(frame: sourceFrame, commandBuffer: sourceCommands,
                        deviceResources: source.deviceResources, uploadBufferArena: source.uploadBufferArena,
                        format: .rgba8Unorm, size: SIMD2(128,128))
                    let cached = try sourceFrame.device.withQueueContext {
                        try XCTUnwrap(cache.prepare(request, params: sourceParams))
                    }
                    if usesCachedView { XCTAssertTrue(cached.parent === prepared.0.resource) }
                    else { XCTAssertTrue(cached === prepared.0.resource) }
                    let frame = destination.drawingBackend.renderFrame
                    let params = RBRenderParams(frame: frame, commandBuffer: commands,
                        deviceResources: destination.deviceResources, uploadBufferArena: destination.uploadBufferArena,
                        format: .rgba8Unorm, size: SIMD2(128,128))
                    let sampled = try sourceFrame.device.withQueueContext {
                        try XCTUnwrap(cache.prepare(request, params: params))
                    }
                    XCTAssertTrue(sampled === cached)
                    let output = try frame.device.withQueueContext {
                        try XCTUnwrap(frame.copyTexture(sampled,
                            bounds: .init(origin: .zero, size: SIMD2(128,128)), colorSpace: .sRGB,
                            flags: 2, reusable: nil, params: params))
                    }
                    destination.finish()
                    let completed = DispatchSemaphore(value: 0)
                    commands.addCompletedHandler { @Sendable _ in completed.signal() }
                    XCTAssertNoThrow(try commands.commit())
                    XCTAssertEqual(completed.wait(timeout: .now() + 0.05), .timedOut)
                    XCTAssertNoThrow(try unblock.commit())
                    released = true
                    XCTAssertEqual(completed.wait(timeout: .now() + 15), .success)
                    XCTAssertFalse(frame.hasInvalidResults)
                    func readStorage(_ texture: Texture) throws -> [UInt8] {
                        let staging = try XCTUnwrap(backend.makeCPUAccessible(
                            texture: GraphicsDeviceFeatureMask.unwrappedTexture(texture)))
                        let bytes = try XCTUnwrap(staging.contents())
                        return Array(UnsafeRawBufferPointer(start: bytes, count: 128 * 128 * 4))
                    }
                    let actual = try readStorage(output.resource.texture)
                    let controlCommands = try XCTUnwrap(producer.makeCommandBuffer())
                    let control = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: controlCommands))
                    let healthy = try prepare(image, custom: false, context: control, space: .sRGB)
                    XCTAssertNotNil(healthy.0.resource.parent as? RBBuffer)
                    let controlFrame = control.drawingBackend.renderFrame
                    let controlParams = RBRenderParams(frame: controlFrame, commandBuffer: controlCommands,
                        deviceResources: control.deviceResources, uploadBufferArena: control.uploadBufferArena,
                        format: .rgba8Unorm, size: SIMD2(128,128))
                    let controlOutput = try controlFrame.device.withQueueContext {
                        let controlCache = try XCTUnwrap(controlFrame.device.textureCache(healthy.1, create: false))
                        let controlSource = try XCTUnwrap(controlCache.prepare(request, params: controlParams))
                        return try XCTUnwrap(controlFrame.copyTexture(controlSource,
                            bounds: .init(origin: .zero, size: SIMD2(128,128)), colorSpace: .sRGB,
                            flags: 2, reusable: nil, params: controlParams))
                    }
                    control.finish()
                    let controlDone = DispatchSemaphore(value: 0)
                    controlCommands.addCompletedHandler { @Sendable _ in controlDone.signal() }
                    XCTAssertNoThrow(try controlCommands.commit())
                    XCTAssertEqual(controlDone.wait(timeout: .now() + 15), .success)
                    XCTAssertEqual(output.resource.texture.pixelFormat, controlOutput.resource.texture.pixelFormat)
                    let expected = try readStorage(controlOutput.resource.texture)
                    XCTAssertEqual(actual.count, expected.count)
                    XCTAssertLessThanOrEqual(zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!, 2)
                    withExtendedLifetime((prepared, cached, sampled, output, healthy, controlOutput)) {}
                }
            }
        }
    }
}
