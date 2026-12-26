import Foundation

protocol LivePointer: AnyObject {
    var connected: Bool { get }
    func begin(_ point: [UInt8]) -> Bool
    func move(_ point: [UInt8])
    func finish()
    func cancelMouse()
}
extension HIDPeripheral: LivePointer {}

/// One outstanding report. Coalesce only unsent moves, never contact edges.
struct WiredReports {
    private(set) var pending: [String] = []
    mutating func append(_ record: String) {
        if record.first == "M", pending.last?.first == "M" { pending.removeLast() }
        pending.append(record)
    }
    mutating func take() -> String? { pending.isEmpty ? nil : pending.removeFirst() }

    static func position(_ bytes: [UInt8], quarter: Int) -> String? {
        guard bytes.count == 5 else { return nil }
        let x = Int(bytes[1]) + 256 * Int(bytes[2])
        let y = Int(bytes[3]) + 256 * Int(bytes[4])
        guard x <= 32767, y <= 32767 else { return nil }
        switch quarter {
        case 0: return "\(x) \(y)"
        case 1: return "\(y) \(32767-x)"
        case 2: return "\(32767-x) \(32767-y)"
        case 3: return "\(32767-y) \(x)"
        default: return nil
        }
    }
}

/// State and input live on main. Blocking pipe IO lives on a dedicated serial queue.
final class WiredPointer: LivePointer {
    private let io = DispatchQueue(label: "imirror.usb.reports", qos: .userInteractive)
    private var channel: Channel?
    private var reports = WiredReports()
    private var busy = false
    private var last: String?
    private(set) var connected = false
    var onInput: (() -> Void)?
    var ready: (() -> Void)?
    var failed: (() -> Void)?

    func configure(path: String, id: String, service: String, quarter: Int) {
        if let channel, channel.id == id, channel.service == service, channel.quarter == quarter {
            if connected && !busy && last == nil { send("P") }
            return
        }
        stop()
        channel = Channel(path: path, id: id, service: service, quarter: quarter)
        send("P")
    }

    func stop() {
        if let old = channel { io.async { old.close() } }
        channel = nil
        connected = false
        reports = WiredReports()
        busy = false
        last = nil
    }

    private func send(_ record: String) {
        guard channel != nil else { return }
        guard reports.pending.count < 64 else { stop(); failed?(); return }
        if record != "P" { onInput?() }
        reports.append(record)
        pump()
    }

    private func pump() {
        guard !busy, let current = channel, let record = reports.take() else { return }
        busy = true
        io.async { [weak self] in
            let ok = current.exchange(record)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.channel === current else { return }
                guard ok else { self.stop(); self.failed?(); return }
                let opened = !self.connected
                self.connected = true
                if opened { self.ready?() }
                self.busy = false
                self.pump()
            }
        }
    }

    func begin(_ point: [UInt8]) -> Bool {
        guard connected, let channel, let p = WiredReports.position(point, quarter: channel.quarter) else { return false }
        finish()
        last = p
        send("D" + p)
        return true
    }
    func move(_ point: [UInt8]) {
        guard let channel, last != nil, let p = WiredReports.position(point, quarter: channel.quarter), last != p else { return }
        last = p
        send("M" + p)
    }
    func finish() {
        if let p = last { last = nil; send("U" + p) }
    }
    func cancelMouse() { finish() }
    func home() { finish(); send("H") }
    func appSwitcher() { finish(); send("S") }
    func key(_ stroke: BluetoothKeys.Stroke) {
        send("K\(stroke.code) \(stroke.modifiers == 2 ? 225 : 0)")
    }

    private final class Channel {
        let id: String, service: String, quarter: Int
        let process = Process(), input = Pipe(), output = Pipe()
        init(path: String, id: String, service: String, quarter: Int) {
            self.id = id
            self.service = service
            self.quarter = quarter
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["-s", id, "imirror-stream", service]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
        }
        var started = false
        func exchange(_ record: String) -> Bool {
            // Keep both presses together on the IO queue. The bridge holds Home for 40 ms.
            if record == "S" {
                guard exchange("H") else { return false }
                usleep(70000)
                return exchange("H")
            }
            let first = !started
            do {
                if first {
                    try process.run()
                    started = true
                    guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { return false }
                }
                guard process.isRunning else { return false }
                try input.fileHandleForWriting.write(contentsOf: Data((record + "\n").utf8))
                var item = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&item, 1, first ? 5000 : 1500) > 0 else { return false }
                return try output.fileHandleForReading.read(upToCount: 1)?.first == 43
            } catch { return false }
        }
        func close() {
            try? input.fileHandleForWriting.close() // EOF releases a held contact
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
    }
}
