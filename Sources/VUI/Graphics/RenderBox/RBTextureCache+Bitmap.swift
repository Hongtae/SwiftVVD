//
//  File: RBTextureCache+Bitmap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBTextureCache {
    func makeBitmapTexture(_ source: VVD.Image, request: Params,
                           frame: RBRenderFrame, commands: CommandBuffer) -> RBTexture.Owner? {
        if request.level > 0 && min(source.width, source.height) >> (request.level - 1) < 17 { return nil }
        if source.colorInformation?.model == .monochrome {
            return makeGrayscaleBitmapTexture(source, request: request, frame: frame, commands: commands)
        }
        let eight = source.pixelFormat == .rgb8 || source.pixelFormat == .rgba8
        let alpha = source.colorInformation?.alpha == .straight
        let channels = alpha ? 4 : 3
        let encodedOrdinary = eight && request.flags & 8 == 0 && alpha
        let color: RBColorSpace = encodedOrdinary ? .sRGB : request.color
        let format: PixelFormat = eight
            ? (color == .linearSRGB ? .bgra8Unorm_srgb : .bgra8Unorm)
            : .rgba16Float
        return makeBitmapStorage(format: format, color: color, swizzle: 0,
            width: source.width >> request.level, height: source.height >> request.level,
            frame: frame, commands: commands) { contents, bytesPerRow in
            let gamma: Float = 2.4
            let decodeScale = Float(1.0 / Double(1.055))
            let decodeOffset = Float(0.055 / Double(1.055))
            let decodeSlope = Float(1.0 / Double(12.92))
            let decodeCutoff = Float(0.04045)
            let encodeScale = pow(decodeScale, -gamma)
            let encodeOffset = -decodeOffset / decodeScale
            let encodeGamma: Float = 1 / gamma
            let encodeSlope: Float = 1 / decodeSlope
            let encodeCutoff = decodeCutoff * decodeSlope
            var encodedBytes: [UInt8] = []
            if eight && sourceColorSpace == .linearSRGB && request.level > 0 {
                // Reduced bitmap conversion quantizes the linear input to Q12
                // before applying the inverse transfer and associating alpha.
                encodedBytes = BitmapComponentTransfer.encodedBytes
            } else if eight && sourceColorSpace == .linearSRGB {
                // Transfer tables quantize through Q12 before byte conversion and
                // alpha association, including when a linear sampled view is used.
                let linearCount = Int((encodeCutoff * 255).rounded(.up))
                encodedBytes = (0..<256).map { index in
                    let value = index < linearCount ? Float(index) * encodeSlope / 255
                        : pow(Float(index) * encodeScale / 255, encodeGamma) + encodeOffset
                    let fixed = Int(Float(0.5).addingProduct(value, 4096))
                    return UInt8((min(max(fixed, 0), 4096) * 255 + 2048) >> 12)
                }
            }
            let componentScale: Float = 1 / 65535
            writeBitmapRows(source, level: request.level, format: format, to: contents,
                            bytesPerRow: bytesPerRow) { bytes, row, y in
                for x in 0..<source.width {
                    let offset = y*source.bytesPerRow + x*channels*(eight ? 1 : 2)
                    let destination = x*(eight ? 4 : 8)
                    if eight {
                        let a = alpha ? Int(bytes[offset+3]) : 255
                        for (target,channel) in [2,1,0].enumerated() {
                            let component = encodedBytes.isEmpty ? bytes[offset+channel]
                                : encodedBytes[Int(bytes[offset+channel])]
                            let value = (Int(component)*a+127)/255
                            row.storeBytes(of: UInt8(value), toByteOffset: destination+target, as: UInt8.self)
                        }
                        row.storeBytes(of: UInt8(a), toByteOffset: destination+3, as: UInt8.self)
                    } else {
                        let a = alpha ? Float(bytes.loadUnaligned(fromByteOffset: offset+6, as: UInt16.self))*componentScale : 1
                        for channel in 0..<4 {
                            var value = channel == 3 ? a
                                : Float(bytes.loadUnaligned(fromByteOffset: offset+channel*2, as: UInt16.self))*componentScale
                            if channel != 3 {
                                // Transfer straight components in Float before
                                // association, then narrow only for final storage.
                                if self.sourceColorSpace != color {
                                    if color == .linearSRGB {
                                        value = value < decodeCutoff ? value*decodeSlope
                                            : pow(value*decodeScale+decodeOffset,gamma)
                                    } else {
                                        value = value < encodeCutoff ? value*encodeSlope
                                            : pow(value*encodeScale,encodeGamma)+encodeOffset
                                    }
                                }
                                value *= a
                            }
                            row.storeBytes(of: Float16(value).bitPattern,
                                toByteOffset: destination+channel*2, as: UInt16.self)
                        }
                    }
                }
            }
        }
    }

    private func makeGrayscaleBitmapTexture(_ source: VVD.Image, request: Params,
                                           frame: RBRenderFrame, commands: CommandBuffer) -> RBTexture.Owner? {
        let eight = source.pixelFormat == .r8 || source.pixelFormat == .rg8
        let alpha = source.colorInformation?.alpha == .straight
        let channels = alpha ? 2 : 1
        let color: RBColorSpace = eight && request.flags & 8 == 0 ? .sRGB : request.color
        let format: PixelFormat
        let swizzle: UInt8
        let texelBytes: Int
        if alpha && !eight {
            format = .rgba16Float
            swizzle = 0
            texelBytes = 8
        } else if alpha && color == .linearSRGB {
            format = .bgra8Unorm_srgb
            swizzle = 0
            texelBytes = 4
        } else if alpha {
            format = .rg8Unorm
            swizzle = 4
            texelBytes = 2
        } else if !eight || color == .linearSRGB {
            format = .r16Unorm
            swizzle = 3
            texelBytes = 2
        } else {
            format = .r8Unorm
            swizzle = 3
            texelBytes = 1
        }
        return makeBitmapStorage(format: format, color: color, swizzle: swizzle,
            width: source.width >> request.level, height: source.height >> request.level,
            frame: frame, commands: commands) { contents, bytesPerRow in
            let encoded = sourceColorSpace == .sRGB
            let componentScale: Float = 1/65535
            writeBitmapRows(source, level: request.level, format: format, to: contents,
                            bytesPerRow: bytesPerRow) { bytes, row, y in
                for x in 0..<source.width {
                    let offset = y*source.bytesPerRow+x*channels*(eight ? 1 : 2)
                    let destination = x*texelBytes
                    if eight {
                        let original = Int(bytes[offset])
                        let a = alpha ? Int(bytes[offset+1]) : 255
                        if alpha {
                            let component: Int
                            if color == .sRGB {
                                component = encoded ? original : Int(BitmapComponentTransfer.encodedBytes[original])
                            } else {
                                component = Int(encoded ? BitmapComponentTransfer.decodedEncodedBytes[original]
                                    : BitmapComponentTransfer.encodedBytes[original])
                            }
                            let gray = UInt8((component*a+127)/255)
                            for channel in 0..<(texelBytes-1) {
                                row.storeBytes(of: gray, toByteOffset: destination+channel, as: UInt8.self)
                            }
                            row.storeBytes(of: UInt8(a), toByteOffset: destination+texelBytes-1, as: UInt8.self)
                        } else if color == .sRGB {
                            let gray = encoded ? UInt8(original) : BitmapComponentTransfer.encodedBytes[original]
                            row.storeBytes(of: gray, toByteOffset: destination, as: UInt8.self)
                        } else {
                            let gray = encoded ? min(max((BitmapComponentTransfer.decodedBytes[original]*65535+2048) >> 12,0),65535)
                                : original*257
                            row.storeBytes(of: UInt16(gray), toByteOffset: destination, as: UInt16.self)
                        }
                    } else {
                        let original = bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                        var gray = Float(original)*componentScale
                        if alpha {
                            let a = Float(bytes.loadUnaligned(fromByteOffset: offset+2, as: UInt16.self))*componentScale
                            if encoded { gray = BitmapComponentTransfer.decode.apply(gray) }
                            if color == .sRGB { gray = BitmapComponentTransfer.encode.apply(gray) }
                            gray *= a
                            for channel in 0..<4 {
                                let value = Float16(channel == 3 ? a : gray).bitPattern
                                row.storeBytes(of: value, toByteOffset: destination+channel*2, as: UInt16.self)
                            }
                        } else if sourceColorSpace == color {
                            row.storeBytes(of: original, toByteOffset: destination, as: UInt16.self)
                        } else {
                            gray = (encoded ? BitmapComponentTransfer.decode : BitmapComponentTransfer.encode).apply(gray)
                            let value = min(max(Int((gray*(1/componentScale)).rounded(.toNearestOrEven)),0),65535)
                            row.storeBytes(of: UInt16(value), toByteOffset: destination, as: UInt16.self)
                        }
                    }
                }
            }
        }
    }

    private func writeBitmapRows(_ source: VVD.Image, level: UInt8, format: PixelFormat,
                                 to contents: UnsafeMutableRawPointer, bytesPerRow: Int,
                                 convert: (UnsafeRawBufferPointer, UnsafeMutableRawPointer, Int) -> Void) {
        source.withUnsafeBytes { bytes in
            if level == 0 {
                for y in 0..<source.height {
                    convert(bytes, contents + y * bytesPerRow, y)
                }
            } else {
                let reduction = BitmapReduction(width: source.width, height: source.height, level: level)
                reduction.write(format: format, to: contents, bytesPerRow: bytesPerRow) { row, y in
                    convert(bytes, row, y)
                }
            }
        }
    }

    // CPU conversion storage and GPU upload retention are independent of the
    // prepared resource's parent. Only a missing Buffer selects owned bytes.
    private func makeBitmapStorage(format: PixelFormat, color: RBColorSpace, swizzle: UInt8,
                                   width: Int, height: Int, frame: RBRenderFrame,
                                   commands: CommandBuffer,
                                   fill: (UnsafeMutableRawPointer, Int) -> Void) -> RBTexture.Owner? {
        if let available = takeAvailable(format: format, size: SIMD2(Int32(width), Int32(height)),
            mipLevels: 1, colorSpace: color, usage: 0, swizzle: swizzle, hasParent: true),
           let parent = available.resource.parent as? RBBuffer,
           let buffer = parent.buffer as? TextureBuffer {
            // Restore succeeded but old contents were lost. Transfer the same
            // owner while repopulating its backing storage from the source.
            parent.contents.initializeMemory(as: UInt8.self, repeating: 0, count: parent.length)
            fill(parent.contents, buffer.bytesPerRow)
            buffer.flush()
            return available
        }
        if let buffer = commands.device.makeTextureBuffer(pixelFormat: format, width: width, height: height) {
            guard let parent = RBBuffer(buffer: buffer) else { return nil }
            parent.contents.initializeMemory(as: UInt8.self, repeating: 0, count: parent.length)
            fill(parent.contents, buffer.bytesPerRow)
            buffer.flush()
            guard let base = buffer.makeTexture(),
                  let texture = RBTexture.sampledBitmapTexture(base, swizzle: swizzle) else { return nil }
            parent.ownerContext = frame.device
            let resource = RBTexture(texture: texture, colorSpace: color, parent: parent,
                                     usage: 0, swizzle: swizzle)
            resource.ownerContext = frame.device
            return RBTexture.Owner(resource)
        }
        let (row, rowOverflow) = width.multipliedReportingOverflow(by: format.bytesPerPixel)
        let (_, sizeOverflow) = row.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, row > 0, !rowOverflow, !sizeOverflow,
              let contents = calloc(height, row) else { return nil }
        defer { free(contents) }
        fill(contents, row)
        return RBTexture.uploading(contents, width: width, height: height, bytesPerRow: row,
            format: format, colorSpace: color, swizzle: swizzle,
            on: commands.commandQueue, owner: frame.device).map(RBTexture.Owner.init)
    }

}
