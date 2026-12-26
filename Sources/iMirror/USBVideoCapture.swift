import AVFoundation
import CoreImage
import CoreMediaIO
import Foundation
import iMirrorCore

enum USBVideoUpdate: Equatable {
    case frame(CGSize, device: String = "")
    case unavailable(String)
    case paused(String)
}

/// The phone’s USB video stream. Preview and PNG export use the same sRGB conversion.
final class USBVideoCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    var onFrame: ((CGSize, String) -> Void)?
    var onPause: ((String) -> Void)?
    var onUnavailable: ((String) -> Void)?
    /// Every delivered frame, on the capture queue. Consumers must only retain it.
    var onPixelBuffer: ((CVPixelBuffer) -> Void)?

    private let queue = DispatchQueue(label: "imirror.usb.capture", qos: .userInitiated)
    private let frames = USBVideoFrames()
    private var output: AVCaptureVideoDataOutput?
    private var input: AVCaptureDeviceInput?
    private var discovery: AVCaptureDevice.DiscoverySession?
    private var timer: Timer?
    private var requested = false // main thread
    private var running = false // capture queue
    private var startedAt: TimeInterval = 0
    private var announcedUnavailable: USBVideoUpdate?
    private var notifiedSize: CGSize?
    private var lastNotification: TimeInterval = 0
    private var lastStats: TimeInterval = 0
    private var lastReceived: TimeInterval = 0
    private var largestGap: TimeInterval = 0
    private var statsFrames = 0
    private var captureStartedAt: TimeInterval = 0

    // Accessed on the capture queue only. Retain the colour-managed CPU
    // preview as an escape hatch for unsupported devices and GPU failures.
    private(set) var needsCGPreview = UserDefaults.standard.bool(forKey: "imirror.disableMetal")
    func useCGPreview() {
        queue.async { [weak self] in self?.needsCGPreview = true }
    }

    private var wdaFallback: Bool

    let feed = MetalFeed()
    let coreVideo: Bool
    private var stream: Process?
    private var streamID: String?
    private var inputAwaitingFrame: TimeInterval?
    // A static screen can be quiet for a full minute between clock updates.
    private static let idleLimit: TimeInterval = 90

    func expectFrameAfterInput() {
        guard coreVideo else { return }
        queue.async { [self] in
            guard lastReceived > 0, inputAwaitingFrame == nil else { return }
            inputAwaitingFrame = ProcessInfo.processInfo.systemUptime
        }
    }

    init(wdaFallback: Bool = true, coreVideo: Bool = false) {
        self.coreVideo = coreVideo
        self.wdaFallback = wdaFallback
        super.init()
    }

    func setWDAFallback(_ enabled: Bool) {
        queue.async { [self] in wdaFallback = enabled }
    }

    var hasFrame: Bool { frames.hasFrame }
    var currentPixel: CVPixelBuffer? { frames.current }
    var nativeSize: CGSize? {
        get { frames.nativeSize }
        set { frames.nativeSize = newValue }
    }
    var quarter: Int {
        get { frames.turn }
        set { frames.turn = newValue }
    }
    func screenshot() -> CGImage? { frames.screenshot() }

    func start() {
        guard !requested else { return }
        requested = true
        if coreVideo { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            beginDiscovery()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self, self.requested else { return }
                    if allowed { self.beginDiscovery() }
                    else { self.onUnavailable?("Camera permission is needed for USB video.") }
                }
            }
        default:
            onUnavailable?("Enable Camera for iMirror in System Settings to use USB video.")
        }
    }

    private func beginDiscovery() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        let code = CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address,
                                            0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)
        guard code == 0 else { onUnavailable?("USB screen discovery failed (\(code))."); return }
        // CMIO publishes the device asynchronously through the main run loop.
        discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed,
                                                      position: .unspecified)
        startedAt = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.scan() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        scan()
    }

    private func scan() {
        guard requested else { return }
        let devices = discovery?.devices ?? []
        queue.async { [weak self] in
            guard let self else { return }
            guard devices.count <= 1 else {
                self.notifyUnavailable(self.wdaFallback ? "Multiple iPhones connected. Using WDA video to match the control target." : "Disconnect other iPhones to use USB video.")
                if self.input != nil { self.detach() }
                return
            }
            if let input = self.input {
                if !devices.contains(where: { $0.uniqueID == input.device.uniqueID }) {
                    self.notifyUnavailable(self.wdaFallback ? "USB video disconnected. Using WDA video while reconnecting." : "USB video disconnected. Reconnect and unlock the iPhone.")
                    self.detach()
                } else if self.frames.age > 6 || (!self.frames.hasFrame &&
                             ProcessInfo.processInfo.systemUptime - self.captureStartedAt > 8) {
                    // Keep the WDA fallback usable instead of repeatedly cycling
                    // USB (which re-enumerates the device and disrupts control).
                    self.notifyUnavailable(self.wdaFallback ? "USB video paused. Using WDA video while waiting." : "USB video paused. Unlock the iPhone to resume.", paused: true)
                }
                return
            }
            guard let device = devices.first else {
                if ProcessInfo.processInfo.systemUptime - self.startedAt > 8 {
                    self.notifyUnavailable(self.wdaFallback ? "USB video unavailable. Using WDA video." : "USB video unavailable. Connect and unlock the iPhone, then tap Trust.")
                }
                return
            }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                // Decline separate audio streams before the session connects its ports.
                // iOS still owns playback routing. Never disable a combined muxed port.
                for port in input.ports where port.mediaType == .audio {
                    port.isEnabled = false
                }
                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                                         kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                output.setSampleBufferDelegate(self, queue: self.queue)
                self.session.beginConfiguration()
                self.session.sessionPreset = .high
                guard self.session.canAddInput(input), self.session.canAddOutput(output) else {
                    self.session.commitConfiguration()
                    self.notifyUnavailable(self.wdaFallback ? "Cannot open USB video. Using WDA video." : "Cannot open USB video. Reconnect and unlock the iPhone.")
                    return
                }
                self.session.addInput(input)
                self.session.addOutput(output)
                self.session.commitConfiguration()
                self.input = input
                self.output = output
                self.notifiedSize = nil
                self.frames.reset()
                self.running = true
                self.captureStartedAt = ProcessInfo.processInfo.systemUptime
                self.announcedUnavailable = nil
                self.session.startRunning()
                let ports = input.ports.map { "\($0.mediaType.rawValue)=\($0.isEnabled)" }
                NSLog("iMirror: USB video capture started; ports %@", ports.joined(separator: ", "))
            } catch {
                self.notifyUnavailable("USB video failed: \(error.localizedDescription)")
            }
        }
    }

    private func notifyUnavailable(_ reason: String, paused: Bool = false) {
        let update: USBVideoUpdate = paused ? .paused(reason) : .unavailable(reason)
        guard announcedUnavailable != update else { return }
        announcedUnavailable = update
        frames.clearImage()
        // Both callbacks originate on this queue and share one UI delivery slot.
        // A main-queue trampoline here could reorder a later resumed frame.
        (paused ? onPause : onUnavailable)?(reason)
    }

    private func detach() {
        running = false
        session.stopRunning()
        session.beginConfiguration()
        if let input { session.removeInput(input) }
        if let output { output.setSampleBufferDelegate(nil, queue: nil); session.removeOutput(output) }
        session.commitConfiguration()
        input = nil
        output = nil
        frames.reset()
    }

    // The wired probe owns device selection and keeps the USB tunnel alive.
    func selectStream(_ id: String?) {
        guard coreVideo, requested else { return }
        queue.async { [self] in
            guard id != streamID else { return }
            closeStream()
            guard let id else {
                notifyUnavailable("Ожидание iPhone по USB")
                return
            }
            startStream(id)
        }
    }

    var makeStream: (String, String) -> Process? = { id, port in
        guard let path = CoreDeviceControl.executable else { return nil }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = ["-s", id, "stream", "--imirror-port", port, "--seconds", "86400"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        return task
    }
    var readFrame: (CoreDeviceVideo, pid_t) -> CVPixelBuffer? = { $0.next(from: $1) }
    var panelSize: CGSize? { frames.panelSize }

    // Capture queue only. Each attempt owns a separate port and process.
    private func startStream(_ id: String) {
        guard let channel = CoreDeviceVideo(), let task = makeStream(id, channel.name) else {
            notifyUnavailable("Не удалось открыть канал видеокадров")
            return
        }
        do { try task.run() } catch {
            notifyUnavailable("Не удалось запустить CoreDevice Video")
            return
        }
        stream = task
        streamID = id
        let started = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global(qos: .userInteractive).async { [self] in
            while task.isRunning {
                let active = autoreleasepool { () -> Bool in
                    let pixel = readFrame(channel, task.processIdentifier)
                    return queue.sync {
                        guard stream === task else { return false }
                        if let pixel {
                            receive(pixel, identity: id)
                            return true
                        }
                        // A live helper can keep returning receive timeouts during a call.
                        let now = ProcessInfo.processInfo.systemUptime
                        let expired: Bool
                        if lastReceived == 0 {
                            expired = now - started >= CaptureLiveness.recoveryGrace
                        } else if let inputAwaitingFrame {
                            expired = now - inputAwaitingFrame >= CaptureLiveness.stallThreshold
                        } else {
                            expired = now - lastReceived >= Self.idleLimit
                        }
                        guard expired else { return true }
                        mirrorLog.notice("CoreDevice: no frames, restarting video")
                        closeStream(retrying: true)
                        notifyUnavailable("Жду новые кадры с iPhone…", paused: true)
                        startStream(id)
                        return false
                    }
                }
                if !active { return }
            }
            queue.async { [self] in
                guard stream === task else { return }
                closeStream()
                notifyUnavailable("CoreDevice Video прерван. Повторяю подключение. Для возврата отключи его в настройках.")
            }
        }
    }

    private func closeStream(retrying: Bool = false) {
        if let stream, stream.isRunning { stream.terminate() }
        stream = nil
        streamID = nil
        lastStats = 0
        inputAwaitingFrame = nil
        lastReceived = 0
        notifiedSize = nil
        if !retrying { frames.reset() }
    }

    func stop() {
        requested = false
        timer?.invalidate()
        timer = nil
        discovery = nil
        queue.async { [self] in if coreVideo { closeStream() } else { detach() } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard running, let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        receive(image, identity: input?.device.uniqueID ?? "")
    }

    private func receive(_ image: CVPixelBuffer, identity: String) {
        let now = ProcessInfo.processInfo.systemUptime
        frames.receive(image, at: now)
        onPixelBuffer?(image)
        let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        if size != notifiedSize || now - lastNotification >= 0.1 || announcedUnavailable != nil {
            notifiedSize = size
            lastNotification = now
            announcedUnavailable = nil
            onFrame?(size, identity)
        }
        if lastReceived > 0 { largestGap = max(largestGap, now - lastReceived) }
        inputAwaitingFrame = nil
        lastReceived = now
        statsFrames += 1
        if now - lastStats >= 5 {
            if lastStats > 0 {
                let fps = Double(statsFrames) / (now - lastStats)
                let gap = Int(largestGap * 1000)
                mirrorLog.notice("USB received: \(fps, privacy: .public) fps, longest gap \(gap, privacy: .public) ms")
            }
            lastStats = now
            statsFrames = 0
            largestGap = 0
        }
    }
}

/// One retained frame, shared between capture and screenshot queues.
final class USBVideoFrames {
    private let lock = NSLock()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var image: CVPixelBuffer?
    private var native: CGSize?
    var nativeSize: CGSize? {
        get { lock.withLock { native } }
        set { lock.withLock { native = newValue } }
    }
    private var rotation = 0
    private var size: CGSize?
    var panelSize: CGSize? { lock.withLock { size } }
    var current: CVPixelBuffer? { lock.withLock { image } }
    var turn: Int {
        get { lock.withLock { rotation } }
        set { lock.withLock { rotation = newValue } }
    }
    private var firstAt: TimeInterval?
    private var lastAt: TimeInterval?
    private var count = 0

    var hasFrame: Bool { lock.lock(); defer { lock.unlock() }; return image != nil }
    var age: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return lastAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
    }
    var statistics: String {
        lock.lock(); defer { lock.unlock() }
        let duration = (lastAt ?? 0) - (firstAt ?? 0)
        let fps = duration > 0 ? Double(max(0, count - 1)) / duration : 0
        return String(format: "%.1f FPS (%d frames)", fps, count)
    }
    func receive(_ image: CVPixelBuffer, at now: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        self.image = image
        size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        if firstAt == nil { firstAt = now }
        lastAt = now
        count += 1
    }
    func clearImage() { lock.lock(); image = nil; lock.unlock() }
    func reset() {
        lock.lock(); defer { lock.unlock() }
        image = nil; size = nil; native = nil; firstAt = nil; lastAt = nil; count = 0
    }
    func screenshot() -> CGImage? {
        lock.lock(); let buffer = image; lock.unlock()
        guard let buffer else { return nil }
        let ci = MetalPreview.oriented(buffer, quarter: turn, nativeSize: nativeSize)
        return context.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
}
