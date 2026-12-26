import AppKit
import ImageIO
import Vision

final class PhonePhotos: NSObject, NSDraggingSource {
    struct Photo {
        let url: URL
        let sample: PhotoMatch.Sample
        let device: String
        let key: String
        var local: URL {
            url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".originals")
                .appendingPathComponent(url.deletingLastPathComponent().lastPathComponent)
                .appendingPathComponent(url.lastPathComponent)
        }

        static func thumbnail(_ url: URL, size: Int) -> CGImage? {
            let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts)
        }
    }
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("iMirror-" + UUID().uuidString)
    private static let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.local.imirror/PhotoIndex-v1", isDirectory: true)
    private static let writes = DispatchQueue(label: "iMirror.photoCache", qos: .utility)
    private var cacheEnabled = true
    var canClearCache: Bool { process == nil }

    func clearCache() {
        guard canClearCache else { return }
        Self.writes.sync {}
        do {
            if FileManager.default.fileExists(atPath: Self.cache.path) {
                try FileManager.default.removeItem(at: Self.cache)
            }
            cacheEnabled = false
            neighbours = .init()
            revision += 1
            prepared = nil
            status?("Кэш удалён · Сохранение возобновится при следующей загрузке медиатеки")
        } catch { status?("Не удалось очистить кэш медиатеки") }
    }

    private static func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(type, from: data)
    }

    private static func save<T: Encodable>(_ value: T, at url: URL) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(value).write(to: url, options: .atomic)
    }

    private func persist(_ memory: PhotoMatch.Neighbours) {
        guard cacheEnabled, let device = photos.first?.device else { return }
        let target = Self.cache.appendingPathComponent(device).appendingPathComponent("links.plist")
        Self.writes.async { [photos] in
            Self.save(memory.links(keys: photos.map(\.key)), at: target)
        }
    }

    private var process: Process?
    private var photos = [Photo]() {
        didSet {
            revision += 1
            prepared = nil
            samples = photos.map(\.sample)
            prepareVisibleCells()
        }
    }
    private var samples = [PhotoMatch.Sample]()
    private var revision = 0
    private var preparing = false
    private var nextGrid = 0.0
    private var gridScheduled = false
    private var latest: CVPixelBuffer?
    private var frameNumber = 0
    private var preparedFrame = -1
    private var lastFrameAt = 0.0

    func clearFrame() {
        cancelHold()
        latest = nil
        prepared = nil
        revision += 1
        generation += 1
        galleryUntil = 0
        nextScan = 0
    }
    private let context = CIContext(options: [.cacheIntermediates: false])
    private struct VisibleCells {
        let grid: PhotoMatch.Grid
        let files: [Int: Int]
        let previews: [Int: CGImage]
    }
    private var neighbours = PhotoMatch.Neighbours()
    private var prepared: VisibleCells?
    private var heldPreview: CGImage?
    private var lift: CALayer?

    private static func grid(_ pixel: CVPixelBuffer, context: CIContext) -> PhotoMatch.Grid? {
        let ci = CIImage(cvPixelBuffer: pixel)
        guard let image = context.createCGImage(ci, from: ci.extent, format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        return PhotoMatch.Grid(image)
    }

    // Coalesce bursts, but always inspect the final frame even if USB goes
    // quiet before the next scan. A running job schedules its own follow-up.
    private func scheduleGrid() {
        guard inGallery, !preparing, !gridScheduled, !photos.isEmpty,
              preparedFrame != frameNumber || prepared == nil else { return }
        let delay = nextGrid - now
        if delay <= 0 { prepareVisibleCells(); return }
        gridScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.gridScheduled = false
            self.scheduleGrid()
        }
    }

    // One bounded background job. Video callbacks never wait for file matching.
    private func prepareVisibleCells() {
        guard inGallery, !preparing, !photos.isEmpty, let latest else { return }
        preparing = true
        nextGrid = now + 0.12
        let version = revision
        let number = frameNumber
        DispatchQueue.global(qos: .userInitiated).async { [weak self, context, samples, photos, prepared, neighbours] in
            var memory = neighbours
            let cells: VisibleCells? = autoreleasepool {
                guard var grid = Self.grid(latest, context: context) else { return nil }
                if let prepared, grid.sameContent(as: prepared.grid) { return prepared }
                let fresh = grid.align(samples: samples, memory: memory)
                let files = grid.restore(fresh, samples: samples, memory: &memory)
                var previews = [Int: CGImage]()
                for index in Set(files.values) {
                    previews[index] = prepared?.previews[index] ?? Photo.thumbnail(photos[index].url, size: 320)
                }
                return VisibleCells(grid: grid, files: files, previews: previews)
            }
            DispatchQueue.main.async { [memory] in
                guard let self else { return }
                self.preparing = false
                defer {
                    if number != self.frameNumber || version != self.revision { self.scheduleGrid() }
                }
                guard version == self.revision, self.inGallery else { return }
                if self.neighbours != memory { self.persist(memory) }
                self.neighbours = memory
                self.prepared = cells
                self.preparedFrame = number
            }
        }
    }
    private var volume: MediaVolume?
    private var transfers = [URL: MediaPromise]()
    private var nextScan = 0.0
    private var galleryUntil = 0.0
    private var generation = 0
    private var scanning = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var inGallery: Bool { latest != nil && lastFrameAt < galleryUntil }

    func observe(_ frame: CVPixelBuffer) {
        lastFrameAt = now
        frameNumber += 1
        latest = frame
        scheduleGrid()
        guard now > nextScan, !scanning, view?.window?.occlusionState.contains(.visible) == true, CVPixelBufferGetHeight(frame) > CVPixelBufferGetWidth(frame) else { return }
        nextScan = now + 1.3
        scanning = true
        let epoch = generation
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US", "ru-RU"]
            request.regionOfInterest = CGRect(x: 0, y: 0.86, width: 1, height: 0.14)
            try? VNImageRequestHandler(cvPixelBuffer: frame).perform([request])
            let words = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string.lowercased() }
            let gallery = words.contains { $0.contains("library") || $0.contains("медиатек") }
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                guard epoch == self.generation else { return }
                if gallery {
                    self.galleryUntil = self.now + 3
                    self.scheduleGrid()
                }
                if gallery, self.process == nil, self.photos.isEmpty, Date().timeIntervalSince(self.loaded) > 30 { self.load() }
            }
        }
    }
    private var event: NSEvent?
    private var drag: NSEvent?
    private var selected: Photo?
    weak var view: NSView?
    var status: ((String) -> Void)?

    private var loaded = Date.distantPast
    private var draggingURL = false
    private var dragProvider: DragFileURL?

    func disconnect() {
        loaded = .distantPast
        volume?.stop()
        volume = nil
        clearFrame()
        neighbours = .init()
        photos = []
        for transfer in transfers.values { transfer.cancel() }
        transfers.removeAll()
        event = nil
        drag = nil
        selected = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
    }

    func stop() {
        disconnect()
        Self.writes.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    var matchFailure: String {
        if photos.isEmpty { return process == nil ? "Обнови медиатеку · ⇧⌘P" : "Читаю миниатюры…" }
        return "Нет однозначного совпадения · Покажи больше соседних снимков"
    }

    func begin(_ down: NSEvent, imageRect: CGRect, point: CGPoint) -> Bool {
        cancelHold()
        guard (0.11...0.91).contains(point.y), !photos.isEmpty, let latest,
              var grid = (preparedFrame == frameNumber ? prepared?.grid : nil) ?? Self.grid(latest, context: context) else { return false }
        let matched: Int?
        if let prepared, preparedFrame == frameNumber || grid.sameContent(as: prepared.grid),
           let key = prepared.grid.key(at: point) {
            grid = prepared.grid
            matched = prepared.files[key]
        } else if down.type == .rightMouseDown, grid.phase != nil {
            // The pointer can beat the background pass after a scroll.
            // Check one layout only on the input path.
            var memory = neighbours
            let files = grid.restore(grid.bindings(samples: samples), samples: samples, memory: &memory)
            matched = grid.key(at: point).flatMap { files[$0] }
        } else {
            matched = grid.identify(point, samples: samples)
        }
        guard let index = matched,
              let preview = prepared?.previews[index] ?? Photo.thumbnail(photos[index].url, size: 320)
        else { return false }
        event = down
        selected = photos[index]
        heldPreview = preview
        if let tile = grid.rect(at: point) {
            let scale = imageRect.width / 192
            let rect = CGRect(x: imageRect.minX + tile.minX * scale, y: imageRect.maxY - tile.maxY * scale,
                              width: tile.width * scale, height: tile.height * scale)
            let showPreview = { [weak self] in
                guard let self, self.event === down, let layer = self.view?.layer else { return }
                if !self.holdingRight, let selected = self.selected { self.volume?.prepare(selected) }
                let card = CALayer()
                card.frame = rect
                card.contents = preview
                card.contentsGravity = .resizeAspectFill
                card.cornerRadius = 9
                card.masksToBounds = true
                layer.addSublayer(card)
                self.lift = card
                if !reduceMotion {
                    card.transform = CATransform3DMakeScale(1.06, 1.06, 1)
                    let animation = CABasicAnimation(keyPath: "transform.scale")
                    animation.fromValue = 1
                    animation.toValue = 1.06
                    animation.duration = 0.12
                    card.add(animation, forKey: "lift")
                }
            }
            if holdingRight {
                showPreview()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: showPreview)
            }
        }
        return true
    }

    func cancelHold() {
        lift?.removeFromSuperlayer()
        lift = nil
        heldPreview = nil
        event = nil
        selected = nil
        drag = nil
    }

    var holding: Bool { event != nil }

    var holdingRight: Bool { event?.type == .rightMouseDown }

    enum Motion { case wait, scroll, export }

    static func motion(right: Bool, dx: CGFloat, dy: CGFloat, elapsed: Double) -> Motion {
        if right { return dx != 0 || dy != 0 ? .export : .wait }
        guard hypot(dx, dy) > 6 else { return .wait }
        return abs(dy) > 2 * abs(dx) && elapsed < 0.15 ? .scroll : .export
    }

    func moved(_ e: NSEvent) -> Bool {
        guard let down = event else { return false }
        let dx = e.locationInWindow.x - down.locationInWindow.x
        let dy = e.locationInWindow.y - down.locationInWindow.y
        switch Self.motion(right: holdingRight, dx: dx, dy: dy, elapsed: e.timestamp - down.timestamp) {
        case .wait: return true
        case .scroll:
            cancelHold()
            return false
        case .export:
            drag = e
            startDrag()
        }
        return true
    }

    func released() -> Bool {
        guard event != nil else { return false }
        cancelHold()
        return true
    }

    private func startDrag() {
        guard let drag, let selected, let view, let preview = heldPreview else { cancelHold(); return }
        cancelHold()
        let point = view.convert(drag.locationInWindow, from: nil)
        let writer: NSPasteboardWriting
        if let url = volume?.share(selected, status: { [weak self] text in self?.status?(text) }) {
            dragProvider = url
            writer = url.item()
            draggingURL = true
        } else {
            let local = selected.local
            if transfers[local]?.retry == true { transfers[local] = nil }
            let job = transfers[local] ?? MediaPromise(local: local, device: selected.device) { [weak self] message in
                self?.status?(message)
            }
            transfers[local] = job
            writer = job.writer()
            draggingURL = writer is NSURL
        }
        let item = NSDraggingItem(pasteboardWriter: writer)
        let image = NSImage(cgImage: preview, size: .zero)
        let scale = 110 / max(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        item.setDraggingFrame(CGRect(x: point.x-size.width/2, y: point.y-size.height/2,
                                     width: size.width, height: size.height), contents: image)
        status?("Перетащи " + selected.url.lastPathComponent + " в нужное место")
        view.beginDraggingSession(with: [item], event: drag, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        dragProvider = nil
        if draggingURL && !operation.isEmpty { status?("Файл принят") }
        if operation.isEmpty { status?(draggingURL ? "Перенос отменён" : "Повтори после загрузки оригинала") }
    }

    func refresh() {
        guard process == nil else { return }
        status?("Обновляю медиатеку…")
        load()
    }

    private func load() {
        loaded = Date()
        let dest = root.appendingPathComponent(UUID().uuidString)
        do {
            let task = try MediaTransfer.helper([dest.path, "index", Self.cache.path])
            process = task
            status?("Сверяю медиатеку iPhone…")
            task.terminationHandler = { [weak self] task in
                let fm = FileManager.default
                let device = (try? String(contentsOf: dest.appendingPathComponent(".device"), encoding: .utf8)) ?? ""
                func entries(_ at: URL) -> [URL] {
                    (try? fm.contentsOfDirectory(at: at, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                }
                let directory = Self.cache.appendingPathComponent(device)
                let keyData = try? Data(contentsOf: dest.appendingPathComponent(".keys"))
                let keys = keyData.flatMap { try? JSONDecoder().decode([String:String].self, from: $0) } ?? [:]
                let samplesURL = directory.appendingPathComponent("samples.plist")
                let previous = Self.read([String:Data].self, at: samplesURL) ?? [:]
                var current = [String:Data]()
                let photos = entries(dest).flatMap(entries).sorted { $0.path < $1.path }.compactMap { url -> Photo? in
                    autoreleasepool {
                        let video = ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased())
                        let key = keys[url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent] ?? ""
                        let sample: PhotoMatch.Sample
                        if let data = previous[key], let cached = PhotoMatch.Sample(cached: data, video: video) {
                            sample = cached
                        } else {
                            guard let image = Photo.thumbnail(url, size: 192) else { return nil }
                            sample = .init(image, video: video)
                        }
                        if !key.isEmpty { current[key] = Data(sample.rgb) }
                        return Photo(url: url, sample: sample, device: device, key: key)
                    }
                }
                let linksURL = directory.appendingPathComponent("links.plist")
                let memory = Self.writes.sync {
                    let links = Self.read([PhotoMatch.Neighbours.Link].self, at: linksURL) ?? []
                    return PhotoMatch.Neighbours(links: links, keys: photos.map(\.key))
                }
                if !device.isEmpty && (task.terminationStatus == 0 || task.terminationStatus == 3) {
                    Self.writes.sync {
                        if previous != current { Self.save(current, at: samplesURL) }
                        Self.save(memory.links(keys: photos.map(\.key)), at: linksURL)
                    }
                }
                DispatchQueue.main.async {
                    guard let self, self.process === task else { return }
                    self.process = nil
                    guard task.terminationStatus == 0, !photos.isEmpty, !device.isEmpty else {
                        if task.terminationStatus == 3 || (!device.isEmpty && self.photos.first?.device != device) {
                            self.photos = []
                            self.neighbours = .init()
                        }
                        self.fail(task.terminationStatus == 3 ? "Нет доступных миниатюр" : "Подключи один разблокированный iPhone по USB")
                        return
                    }
                    self.loaded = Date()
                    if self.volume?.ready == true, self.photos.first?.device == device {
                        self.cacheEnabled = true
                        self.neighbours = memory
                        self.photos = photos
                        self.status?("Медиатека готова · \(photos.count) фото и видео")
                        return
                    }
                    self.volume?.stop()
                    let volume = MediaVolume(device: device)
                    self.volume = volume
                    volume.start { [weak self, weak volume] ready in
                        guard let self, let volume, self.volume === volume else { return }
                        self.cacheEnabled = true
                        self.neighbours = memory
                        self.photos = photos
                        self.status?(ready ? "Медиатека готова · \(photos.count) фото и видео" : "Резервный перенос · Дождись загрузки файла")
                    }
                }
            }
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try TransferSession.mark(root)
            try task.run()
        } catch { fail("Для доступа к фото нужен iMount в ~/.local/share/uv/tools") }
    }

    private func fail(_ text: String) {
        process = nil
        cancelHold()
        status?(text)
    }
}
