import Foundation
import SurfaceBridge

/// A new receive right per stream. Only the launched helper may supply frames.
final class CoreDeviceVideo {
    let name = "com.local.imirror.frames." + UUID().uuidString
    private let port: mach_port_t

    init?() {
        port = IMOpenSurfaceChannel(name)
        guard port != MACH_PORT_NULL else { return nil }
    }

    deinit { IMCloseSurfaceChannel(port) }

    func next(from pid: pid_t, timeout: UInt32 = 500) -> CVPixelBuffer? {
        IMReceivePixel(port, pid, timeout)
    }
}
