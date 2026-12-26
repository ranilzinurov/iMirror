import CoreImage
import Metal
import QuartzCore

/// One native-size surface per orientation. Core Animation scales it to the
/// same aspect-fit rectangle used by pointer mapping.
final class MetalPreview {
    let layer = CAMetalLayer()
    let queue: MTLCommandQueue
    private let context: CIContext
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private let worker = DispatchQueue(label: "imirror.metal", qos: .userInteractive)
    private let lock = NSLock()
    private var busy = false
    private var stopped = false
    let size: CGSize
    let contentSize: CGSize
    let quarter: Int
    private var pending: CVPixelBuffer?
    private var misses = 0
    private var started: CFTimeInterval?
    private var presentedCount = 0
    private var longestGap: CFTimeInterval = 0
    private var lastTime: CFTimeInterval?

    private func presented(at time: CFTimeInterval) {
        guard time > 0 else { return }
        defer { lastTime = time }
        guard let started, let lastTime else { self.started = time; return }
        longestGap = max(longestGap, time - lastTime)
        presentedCount += 1
        if time - started >= 5 {
            let fps = Double(presentedCount) / (time - started)
            let gap = Int(longestGap * 1000)
            mirrorLog.notice("Metal presented: \(fps, privacy: .public) fps, longest gap \(gap, privacy: .public) ms")
            self.started = time
            presentedCount = 0
            longestGap = 0
        }
    }
    var failed: (() -> Void)?

    init?(size: CGSize, quarter: Int = 0, nativeSize: CGSize? = nil) {
        self.quarter = quarter
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.size = size
        contentSize = Self.visibleSize(size, nativeSize: nativeSize)
        self.queue = queue
        context = CIContext(mtlCommandQueue: queue, options: [.cacheIntermediates: false])
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = rgb
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.maximumDrawableCount = 2
        layer.drawableSize = Self.displaySize(contentSize, quarter: quarter)
    }

    static func displaySize(_ size: CGSize, quarter: Int) -> CGSize {
        quarter.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width)
    }

    // Only trim small encoder padding on a native-resolution stream.
    // A scaled stream cannot be cropped using physical panel coordinates.
    static func visibleSize(_ raw: CGSize, nativeSize: CGSize?) -> CGSize {
        guard let panel = nativeSize, panel.width > 0, panel.height > 0,
              (0...16).contains(raw.width - panel.width),
              (0...16).contains(raw.height - panel.height) else { return raw }
        return panel
    }

    static func oriented(_ pixel: CVPixelBuffer, quarter: Int, nativeSize: CGSize? = nil) -> CIImage {
        var image = CIImage(cvPixelBuffer: pixel)
        let size = visibleSize(image.extent.size, nativeSize: nativeSize)
        if size != image.extent.size {
            // Core Image starts at bottom left. Keep the top-left panel before rotation.
            let bottom = image.extent.height - size.height
            image = image.cropped(to: CGRect(x: 0, y: bottom, width: size.width, height: size.height))
                .transformed(by: CGAffineTransform(translationX: 0, y: -bottom))
        }
        switch quarter {
        case 1: return image.oriented(.right)
        case 2: return image.oriented(.down)
        case 3: return image.oriented(.left)
        default: return image
        }
    }

    func encode(_ pixel: CVPixelBuffer, into texture: MTLTexture, command: MTLCommandBuffer) {
        // Core Image handles the drawable orientation for CAMetalLayer on macOS.
        let image = Self.oriented(pixel, quarter: quarter, nativeSize: contentSize)
        context.render(image, to: texture, commandBuffer: command, bounds: image.extent, colorSpace: rgb)
    }

    // Capture can submit directly. Take the newest frame only after the
    // compositor frees a drawable. No main-thread or GPU completion round trip.
    @discardableResult func submit(_ pixel: CVPixelBuffer) -> Bool {
        lock.lock()
        guard !stopped else { lock.unlock(); return false }
        pending = pixel
        let schedule = !busy
        busy = true
        lock.unlock()
        if schedule { worker.async { [self] in drain() } }
        return true
    }

    func stop() {
        lock.withLock {
            stopped = true
            pending = nil
        }
    }

    private func drain() {
        while lock.withLock({
            if pending == nil { busy = false; return false }
            return true
        }) {
            autoreleasepool {
                let surface = layer.nextDrawable()
                let next = lock.withLock { () -> CVPixelBuffer? in
                    defer { pending = nil }
                    return pending
                }
                guard let pixel = next else { return }
                guard let drawable = surface, let command = queue.makeCommandBuffer() else {
                    DispatchQueue.main.async { self.finished(false) }
                    return
                }
                encode(pixel, into: drawable.texture, command: command)
                drawable.addPresentedHandler { [weak self] surface in
                    let time = surface.presentedTime
                    DispatchQueue.main.async { self?.presented(at: time) }
                }
                command.present(drawable)
                command.addCompletedHandler { [weak self] result in
                    let success = result.status == .completed
                    withExtendedLifetime(pixel) {}
                    DispatchQueue.main.async { self?.finished(success) }
                }
                command.commit()
            }
        }
    }

    private func finished(_ success: Bool) {
        misses = success ? 0 : misses + 1
        if misses == 3 { stop(); failed?() }
    }
}

/// Each capture has its own destination. Only AppKit creates/replaces layers.
final class MetalFeed {
    private let lock = NSLock()
    private weak var renderer: MetalPreview?

    func attach(_ preview: MetalPreview?) {
        lock.withLock { renderer = preview }
    }

    func submit(_ pixel: CVPixelBuffer) -> Bool {
        guard let target = lock.withLock({ renderer }),
              Int(target.size.width) == CVPixelBufferGetWidth(pixel),
              Int(target.size.height) == CVPixelBufferGetHeight(pixel) else { return false }
        return target.submit(pixel)
    }
}
