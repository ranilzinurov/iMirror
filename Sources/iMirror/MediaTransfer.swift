import AppKit
import UniformTypeIdentifiers

enum MediaTransfer {
    static func helper(_ args: [String]) throws -> Process {
        let task = Process()
        task.executableURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/uv/tools/imount/bin/python")
        guard let script = Bundle.main.path(forResource: "PhonePhotos", ofType: "py") else {
            throw CocoaError(.fileNoSuchFile)
        }
        task.arguments = ["-I", script] + args
        task.standardError = FileHandle.nullDevice
        return task
    }
}

// Start fetching only the dragged original. Finder asks for the promised file
// on drop. A repeat drag can use a local URL even in URL-only applications.
final class MediaPromise: NSObject, NSFilePromiseProviderDelegate {
    private let local: URL
    private let queue = OperationQueue()
    private var failure: Error?
    private(set) var retry = false
    private var expiry: DispatchWorkItem?

    // Serialize expiry behind any pending download and file promise copy.
    private func scheduleExpiry() {
        expiry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = true
            self.queue.addOperation { [local = self.local] in
                try? FileManager.default.removeItem(at: local)
            }
        }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1800, execute: work)
    }
    private var process: Process?
    private let status: (String) -> Void

    init(local: URL, device: String, status: @escaping (String) -> Void) {
        self.local = local
        self.status = status
        super.init()
        queue.maxConcurrentOperationCount = 1
        let temp = local.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
            let task = try MediaTransfer.helper([temp.path, "get", local.deletingLastPathComponent().lastPathComponent,
                                                 local.lastPathComponent, device])
            try task.run()
            process = task
            queue.addOperation { [self] in
                defer { try? FileManager.default.removeItem(at: temp) }
                task.waitUntilExit()
                do {
                    guard task.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
                    try FileManager.default.moveItem(at: temp, to: local)
                    DispatchQueue.main.async { status("Оригинал готов · " + local.lastPathComponent) }
                } catch {
                    failure = error
                    DispatchQueue.main.async { [self] in self.retry = true; status("Не удалось получить оригинал с iPhone") }
                }
            }
        } catch { failure = error; retry = true }
    }

    func cancel() {
        expiry?.cancel()
        if process?.isRunning == true { process?.terminate() }
        queue.addOperation { [local] in try? FileManager.default.removeItem(at: local) }
    }

    func writer() -> NSPasteboardWriting {
        scheduleExpiry()
        if FileManager.default.fileExists(atPath: local.path) { return local as NSURL }
        let type = UTType(filenameExtension: local.pathExtension) ?? .data
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
        provider.userInfo = self
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        local.lastPathComponent
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { queue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        do {
            if let failure { throw failure }
            try FileManager.default.copyItem(at: local, to: url)
            DispatchQueue.main.async { [self] in status("Скопировано · " + url.lastPathComponent) }
            completionHandler(nil)
        } catch {
            DispatchQueue.main.async { [self] in status("Не удалось сохранить файл") }
            completionHandler(error)
        }
    }
}
