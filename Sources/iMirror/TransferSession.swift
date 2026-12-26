import Foundation
import Darwin

/// Only reap private staging directories tagged by iMirror. Never descend
/// into a WebDAV mount, and never scan a user's chosen drop destination.
enum TransferSession {
    static func mark(_ directory: URL) throws {
        let marker = directory.appendingPathComponent(".imirror-owner")
        try String(getpid()).write(to: marker, atomically: true, encoding: .utf8)
    }

    static func sweep(in parent: URL = FileManager.default.temporaryDirectory) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
        for dir in children {
            let name = dir.lastPathComponent
            let prefix = name.hasPrefix("iMirror-volume-") ? "iMirror-volume-" : "iMirror-"
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  let attrs = try? fm.attributesOfItem(atPath: dir.path),
                  attrs[.type] as? FileAttributeType == .typeDirectory,
                  (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  let owner = try? String(contentsOf: dir.appendingPathComponent(".imirror-owner"), encoding: .utf8),
                  let pid = pid_t(owner), pid > 1, kill(pid, 0) == -1, errno == ESRCH else { continue }
            // A mounted or non-empty Media directory fails rmdir. Leave it
            // to the helper or a future launch rather than forcibly unmounting.
            let mount = dir.appendingPathComponent("Media")
            guard rmdir(mount.path) == 0 || errno == ENOENT else { continue }
            try? fm.removeItem(at: dir)
        }
    }
}
