//
//  File: RenderBackend+Surface.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RenderBackend {
    // A surface owns its recording destination across the frontend callback
    // and execution. Recording does not borrow the receiver's GPU resources.
    final class Surface {
        let displayList: RBDisplayList

        init(inputs: GraphicsContext.DrawingInputs,
             environment: EnvironmentValues,
             draw: (GraphicsContext) -> Void) {
            displayList = RBDisplayList(viewport: inputs.viewport)
            displayList.builder.setProfile(.init(rawValue: 2))
            var context = GraphicsContext(recording: displayList, environment: environment, inputs: inputs)
            context.contentOffset = .zero
            draw(context)
        }

        func draw(in receiver: GraphicsContext) {
            precondition(receiver.recording == nil)
            guard let contents = displayList.builder.contents else { return }
            // Prepared task admission consumes this surface's actual root.
            // Remaining command families use the existing execution adapter.
            if !receiver.drawPreparedRoot(contents.rootLayer) {
                receiver.storage.destinationList.builder.draw(contents, in: receiver)
            }
        }
    }
}
