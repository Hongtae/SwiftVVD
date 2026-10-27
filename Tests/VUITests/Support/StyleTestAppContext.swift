import Foundation
import VVD
@testable import VUI

final class StyleTestAppContext: AppContext {
    let graphicsDeviceContext: GraphicsDeviceContext?
    init(graphicsDeviceContext: GraphicsDeviceContext? = nil) { self.graphicsDeviceContext = graphicsDeviceContext }
    let audioDeviceContext: AudioDeviceContext? = nil
    var appWindowsController: AppWindowsController? { nil }
    func resourceData(forURL url: URL) -> (any DataProtocol)? { nil }
    func setResource(data: (any DataProtocol)?, forURL url: URL) {}
}
