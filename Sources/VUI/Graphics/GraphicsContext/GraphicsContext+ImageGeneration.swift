//
//  File: GraphicsContext+ImageGeneration.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func rasterizeImage(size: CGSize, imageScale: CGFloat, prefersMask: Bool,
                        renderer: (inout GraphicsContext) -> Void) -> ImageTexture? {
        let pixels = CGSize(width: ceil(size.width * imageScale), height: ceil(size.height * imageScale))
        guard size.width > 0, size.height > 0,
              pixels.width.isFinite, pixels.height.isFinite,
              pixels.width >= 1, pixels.height >= 1,
              pixels.width < CGFloat(Int.max), pixels.height < CGFloat(Int.max) else { return nil }
        guard let queue = storage.inputs.resourceCommandQueue else { return nil }
        let viewport = CGRect(origin: .zero, size: pixels)
        let environment = EnvironmentValues()
        let inputs = DrawingInputs(sceneResources: sceneResources,
                                   viewport: viewport,
                                   contentScaleFactor: 1,
                                   resourceCommandQueue: queue,
                                   renderDevice: storage.inputs.renderDevice)
        let displayList = RBDisplayList(viewport: viewport)
        var drawing = GraphicsContext(recording: displayList,
                                      environment: environment,
                                      inputs: inputs)
        drawing.scaleBy(x: pixels.width / size.width, y: pixels.height / size.height)
        renderer(&drawing)
        return RenderBackend.rasterizeImage(displayList.moveContents(),
                                            inputs: inputs,
                                            environment: environment,
                                            commandQueue: queue,
                                            prefersMask: prefersMask)
    }

    func renderImage(size: CGSize, environment: EnvironmentValues? = nil,
                     options: RasterizationOptions? = nil,
                     renderer: (inout GraphicsContext) -> Void) -> ImageTexture? {
        let environment = environment ?? self.environment
        let scale = environment.displayScale
        let pixelSize = CGSize(width: ceil(size.width * scale), height: ceil(size.height * scale))
        guard scale.isFinite, scale > 0, pixelSize.width > 0, pixelSize.height > 0,
              Int32(exactly: pixelSize.width) != nil, Int32(exactly: pixelSize.height) != nil
        else { return nil }
        guard let queue = storage.inputs.resourceCommandQueue else { return nil }
        let viewport = CGRect(origin: .zero, size: pixelSize)
        let inputs = DrawingInputs(sceneResources: sceneResources,
                                   viewport: viewport,
                                   contentScaleFactor: scale,
                                   resourceCommandQueue: queue,
                                   renderDevice: storage.inputs.renderDevice)
        // Resolve solid colors in the callback's working space before
        // reducing them to the precision of a recorded paint.
        let mode = options?.colorMode ?? .nonLinear
        let displayList = RBDisplayList(viewport: viewport,
                                        colorSpace: mode == .nonLinear ? .sRGB : .linearSRGB)
        displayList.builder.setProfile(.init(rawValue: 1))
        var recording = GraphicsContext(recording: displayList,
                                        environment: environment,
                                        inputs: inputs)
        recording.scaleBy(x: scale, y: scale)
        recording.clipBoundingRect = CGRect(origin: .zero, size: pixelSize / scale)
        renderer(&recording)
        let renderingInputs = DrawingInputs(sceneResources: sceneResources,
                                            viewport: viewport,
                                            contentScaleFactor: 1,
                                            resourceCommandQueue: queue,
                                            renderDevice: storage.inputs.renderDevice)
        return RenderBackend.rasterizeImage(displayList.moveContents(),
                                            inputs: renderingInputs,
                                            environment: environment,
                                            commandQueue: queue,
                                            prefersMask: false, options: options)
    }
}
