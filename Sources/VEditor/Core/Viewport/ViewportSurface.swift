//
//  File: ViewportSurface.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Observation
import Synchronization
import VVD

/// A viewport has a single producer. Mouse moves and resizes replace the
/// pending request while its previous frame is still on the GPU.
final class ViewportSurface: Sendable {
    enum Output: Sendable {
        case loading
        case image(Texture, home: ViewportCamera)
        case failed(String)
    }

    private struct Request: Equatable, Sendable {
        let content: ViewportGroup
        let camera: ViewportCamera?
        let size: ViewportSize
        let shading: ViewportShading
    }

    private let display = Display()
    private let requests: AsyncStream<Request>.Continuation
    private let worker: Task<Void, Never>

    init(context: GraphicsDeviceContext) {
        let (stream, requests) = AsyncStream.makeStream(of: Request.self,
                                                        bufferingPolicy: .bufferingNewest(1))
        self.requests = requests
        worker = Task.detached(priority: .userInitiated) { [weak display] in
            var renderer: ViewportCompositor?
            var previous: Request?
            for await request in stream {
                guard !Task.isCancelled else { break }
                guard request != previous else { continue }
                do {
                    let active = try renderer ?? ViewportCompositor(context: context)
                    let texture = try await active.render(request.content,
                                                         camera: request.camera,
                                                         size: request.size,
                                                         shading: request.shading)
                    renderer = active
                    guard !Task.isCancelled else { break }
                    previous = request
                    display?.publish(.image(texture, home: active.home))
                } catch {
                    guard !Task.isCancelled else { break }
                    previous = nil
                    display?.publish(.failed(String(describing: error)))
                }
            }
        }
    }

    deinit {
        worker.cancel()
        requests.finish()
    }

    var output: Output { display.output }

    func request(_ content: ViewportGroup, camera: ViewportCamera?, size: ViewportSize,
                 shading: ViewportShading = .lit) {
        requests.yield(Request(content: content, camera: camera, size: size,
                               shading: content.supportsShading ? shading : .lit))
    }

    /// Replacing the texture, home camera or error state changes the view.
    /// The renderer publishes new pixels in the same texture by revision.
    private final class Display: Observable, Sendable {
        private let observation = ObservationRegistrar()
        private let storage = Mutex<Output>(.loading)

        var output: Output {
            observation.access(self, keyPath: \.output)
            return storage.withLock { $0 }
        }

        func publish(_ output: Output) {
            // Publish before notifying. A consumer on another thread can
            // drain its observation inbox as soon as the first callback runs.
            let changed = storage.withLock { current in
                if case let .image(old, oldHome) = current,
                   case let .image(new, newHome) = output,
                   old === new, oldHome == newHome {
                    return false
                }
                current = output
                return true
            }
            if changed {
                observation.withMutation(of: self, keyPath: \.output) {}
            }
        }
    }
}
