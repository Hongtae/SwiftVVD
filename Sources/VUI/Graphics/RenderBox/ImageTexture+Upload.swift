//
//  File: ImageTexture+Upload.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

extension ImageTexture {
    convenience init?(uploading bitmap: VVD.Image, on queue: CommandQueue) {
        guard let ready = queue.device.makeSemaphore(),
              let completion = queue.makeCommandBuffer(),
              let texture = bitmap.makeTexture(commandQueue: queue) else { return nil }
        // The upload is already submitted on this queue. Publish its completion
        // with the resource so another queue cannot sample unfinished pixels.
        completion.encodeSignalSemaphore(ready, value: 1)
        self.init(texture, sourceKind: .bitmap, ready: ready, producer: queue)
        completion.addCompletedHandler { [weak self] _ in self?.completeProduction() }
        do {
            try completion.commit()
        } catch {
            Log.error("Command submission failed: \(error)")
            return nil
        }
    }
}
