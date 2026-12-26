import AppKit

// Resolve once, when the receiving application actually asks for the URL.
// Never offer a partial file or a thumbnail as the original.
final class DragFileURL: NSObject, NSPasteboardItemDataProvider {
    let cache: URL
    let mounted: URL
    init(cache: URL, mounted: URL) {
        self.cache = cache
        self.mounted = mounted
    }

    func item() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: [.fileURL])
        return item
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        let url = MediaVolume.localCopy(of: cache, name: mounted.lastPathComponent) ?? mounted
        item.setString(url.absoluteString, forType: type)
    }
}


/// A local, read-only mount. The root has no listing. Only an explicit drag
/// grants access to a file, under a fresh random directory on this volume.
final class MediaVolume {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("iMirror-volume-" + UUID().uuidString, isDirectory: true)
    private let device: String
    private var process: Process?
    private var grants: [URL: String] = [:]
    private var lastProgress: Timer?

    init(device: String) { self.device = device }

    var ready: Bool {
        process?.isRunning == true && FileManager.default.fileExists(atPath: root.appendingPathComponent("ready").path)
    }

    func start(completion: @escaping (Bool) -> Void) {
        do {
            let task = try MediaTransfer.helper([root.path, "bridge", device])
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try TransferSession.mark(root)
            try task.run()
            process = task
            let deadline = Date().addingTimeInterval(12)
            Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] timer in
                guard let self, self.process === task else { timer.invalidate(); return }
                if self.ready || !task.isRunning || Date() > deadline {
                    timer.invalidate()
                    completion(self.ready)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: root)
            completion(false)
        }
    }

    // Do not recursively remove a mounted directory. The helper owns unmount
    // and cleanup, including when the app exits unexpectedly.
    func stop() {
        lastProgress?.invalidate()
        process = nil
        _ = FileManager.default.createFile(atPath: root.appendingPathComponent("stop").path, contents: nil)
    }

    // APFS clones are independent, so an editor cannot modify the shared cache.
    static func localCopy(of original: URL, name: String) -> URL? {
        guard FileManager.default.fileExists(atPath: original.path) else { return nil }
        let folder = original.deletingLastPathComponent().appendingPathComponent("copies").appendingPathComponent(UUID().uuidString)
        let copy = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard clonefile(original.path, copy.path, 0) == 0 else {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
            return copy
        } catch { return nil }
    }

    @discardableResult
    func prepare(_ photo: PhonePhotos.Photo) -> String? {
        guard photo.device == device, ready else { return nil }
        // An idle download may have been evicted while its mounted path
        // remains readable. Issue a fresh grant to restart prefetch.
        if let old = grants[photo.url] {
            let base = root.appendingPathComponent(old).path
            let fm = FileManager.default
            if fm.fileExists(atPath: base + ".expired") {
                grants[photo.url] = nil
            }
        }
        let key = grants[photo.url] ?? UUID().uuidString
        let name = photo.url.lastPathComponent
        if grants[photo.url] == nil {
            do {
                let data = try JSONEncoder().encode([photo.url.deletingLastPathComponent().lastPathComponent, name])
                try data.write(to: root.appendingPathComponent("grants/" + key), options: .atomic)
                grants[photo.url] = key
            } catch { return nil }
        }
        return key
    }

    func share(_ photo: PhonePhotos.Photo, status: @escaping (String) -> Void) -> DragFileURL? {
        guard let key = prepare(photo) else { return nil }
        let name = photo.url.lastPathComponent
        lastProgress?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self, self.ready else { timer.invalidate(); return }
            let base = self.root.appendingPathComponent(key)
            let fm = FileManager.default
            if fm.fileExists(atPath: base.path) {
                timer.invalidate()
                status("Оригинал загружен · " + name)
            } else if fm.fileExists(atPath: base.path + ".error") {
                timer.invalidate()
                self.grants.removeValue(forKey: photo.url)
                status("Ошибка чтения · Проверь подключение iPhone")
            } else if let raw = try? String(contentsOf: base.appendingPathExtension("size"), encoding: .utf8),
                      let total = Int64(raw), total > 0 {
                let attrs = try? fm.attributesOfItem(atPath: base.path + ".part")
                let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                status("С iPhone · " + String(min(99, bytes * 100 / total)) + "% · " + name)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        lastProgress = timer
        let mounted = root.appendingPathComponent("Media", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true).appendingPathComponent(name, isDirectory: false)
        return DragFileURL(cache: root.appendingPathComponent(key), mounted: mounted)
    }
}
