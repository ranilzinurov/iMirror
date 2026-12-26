import AppKit
import XCTest
@testable import iMirror

final class MediaVolumeTests: XCTestCase {
    func testCacheOnlyExportsCompleteFilesAndPreservesOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original")
        let partial = original.appendingPathExtension("part")
        try Data([42]).write(to: partial)
        XCTAssertNil(MediaVolume.localCopy(of: original, name: "test.png"))
        try FileManager.default.moveItem(at: partial, to: original)
        guard let copy = MediaVolume.localCopy(of: original, name: "test.png") else {
            throw XCTSkip("Volume does not support clones")
        }
        XCTAssertEqual(copy.lastPathComponent, "test.png")
        XCTAssertEqual(try Data(contentsOf: copy), Data([42]))
        try Data([9]).write(to: copy)
        XCTAssertEqual(try Data(contentsOf: original), Data([42]))
    }
}

extension MediaVolumeTests {
    func testURLIsChosenAtReadTime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original")
        let mounted = root.appendingPathComponent("Media/clip 1.mov")
        let provider = DragFileURL(cache: original, mounted: mounted)
        let pending = provider.item()
        let completed = provider.item()
        try Data([1]).write(to: original.appendingPathExtension("part"))
        XCTAssertEqual(pending.string(forType: .fileURL), mounted.absoluteString)
        try Data([1, 2]).write(to: original)
        let value = try XCTUnwrap(completed.string(forType: .fileURL))
        let url = try XCTUnwrap(URL(string: value))
        if url == mounted && MediaVolume.localCopy(of: original, name: "check") == nil {
            throw XCTSkip("No APFS clone support")
        }
        XCTAssertNotEqual(url, mounted)
        XCTAssertEqual(url.lastPathComponent, mounted.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: url), Data([1, 2]))
    }
}

extension MediaVolumeTests {
    func testSweepOnlyRemovesAbandonedMarkedTransfers() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        func folder(_ prefix: String = "iMirror-") throws -> URL {
            let url = root.appendingPathComponent(prefix + UUID().uuidString)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let active = try folder()
        try TransferSession.mark(active)
        let abandoned = try folder("iMirror-volume-")
        let unmarked = try folder()
        let unrelated = try folder("iMirror-process-")
        let busy = try folder("iMirror-volume-")
        for url in [abandoned, busy, unrelated] {
            try "2147483647".write(to: url.appendingPathComponent(".imirror-owner"), atomically: true, encoding: .utf8)
        }
        try fm.createDirectory(at: busy.appendingPathComponent("Media/keep"), withIntermediateDirectories: true)
        try fm.createDirectory(at: abandoned.appendingPathComponent("Media"), withIntermediateDirectories: true)
        try Data([42]).write(to: abandoned.appendingPathComponent("partial.part"))
        TransferSession.sweep(in: root)
        XCTAssertFalse(fm.fileExists(atPath: abandoned.path))
        for url in [active, busy, unmarked, unrelated] { XCTAssertTrue(fm.fileExists(atPath: url.path)) }
    }
}
