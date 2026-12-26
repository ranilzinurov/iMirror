import XCTest
import CoreGraphics
@testable import iMirror

final class PhotoMatchTests: XCTestCase {
    func testNeighbouringCellsDisambiguateOnlyWithTwoAnchors() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 192, height: 320, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in [0,64,128] {
            ctx.setFillColor(red: x == 0 ? 1 : 0, green: x == 64 ? 1 : 0, blue: x == 128 ? 1 : 0, alpha: 1)
            ctx.fill(CGRect(x: x, y: 128, width: 64, height: 64))
        }
        let frame = try XCTUnwrap(ctx.makeImage())
        let row = try [0,64,128].map { x in
            try XCTUnwrap(frame.cropping(to: CGRect(x: x, y: 128, width: 64, height: 64)))
        }
        let middle = CGPoint(x: 0.5, y: 0.5)
        XCTAssertEqual(PhotoMatch.identify(frame: frame, point: middle, images: row + [row[1]]), 1)
        XCTAssertNil(PhotoMatch.identify(frame: frame, point: middle, images: row + row))
    }

    func testRecognizesScrolledCentreTileAndRejectsDuplicates() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 192, height: 384, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 64, y: 234, width: 32, height: 64))
        let frame = try XCTUnwrap(ctx.makeImage())
        let tile = try XCTUnwrap(frame.cropping(to: CGRect(x: 64, y: 86, width: 64, height: 64)))
        let point = CGPoint(x: 0.5, y: 0.3)
        XCTAssertEqual(PhotoMatch.identify(frame: frame, point: point, images: [tile]), 0)
        XCTAssertNil(PhotoMatch.identify(frame: frame, point: point, images: [tile,tile]))
        // The time label in Photos obscures the lower-right corner of a movie.
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 96, y: 234, width: 32, height: 12))
        let movieGrid = try XCTUnwrap(ctx.makeImage())
        let other = try XCTUnwrap(frame.cropping(to: CGRect(x: 0, y: 0, width: 64, height: 64)))
        let samples = Array(repeating: PhotoMatch.Sample(other), count: 100) + [PhotoMatch.Sample(tile, video: true)]
        XCTAssertEqual(PhotoMatch.identify(frame: movieGrid, point: point, samples: samples), 100)
        XCTAssertNil(PhotoMatch.identify(frame: frame, point: .zero, images: [tile]))
        XCTAssertNil(PhotoMatch.identify(frame: frame, point: CGPoint(x:0.8,y:0.3), images: [tile]))
    }
}

extension PhotoMatchTests {
    func testQuickScrollAndLift() {
        XCTAssertEqual(PhonePhotos.motion(right: false, dx: 1, dy: -9, elapsed: 0.05), .scroll)
        XCTAssertEqual(PhonePhotos.motion(right: false, dx: 1, dy: -9, elapsed: 0.16), .export)
        XCTAssertEqual(PhonePhotos.motion(right: false, dx: 9, dy: 2, elapsed: 0.05), .export)
        XCTAssertEqual(PhonePhotos.motion(right: false, dx: 0, dy: 1, elapsed: 0), .wait)
    }

    func testRightDragHasNoDelayOrScrollDirection() {
        for (x,y) in [(0.0,1.0), (0,-10), (1,0), (-1,1)] {
            XCTAssertEqual(PhonePhotos.motion(right: true, dx: x, dy: y, elapsed: 0), .export)
        }
        XCTAssertEqual(PhonePhotos.motion(right: true, dx: 0, dy: 0, elapsed: 1), .wait)
        XCTAssertEqual(PhonePhotos.motion(right: true, dx: 0, dy: 1, elapsed: 1), .export)
    }

    func testGridHandlesMissingDCIMEntryAndSimilarScreenshots() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 192, height: 390, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 192, height: 390))
        for row in 0..<6 {
            for col in 0..<3 {
                let color: [CGFloat] = row != 3 ? [0.2,0.2,0.2] : col == 0 ? [1,0,0] : col == 1 ? [0,1,0] : [0,0,1]
                ctx.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
                ctx.fill(CGRect(x: col*64, y: row*65+1, width: 64, height: 64))
            }
        }
        let frame = try XCTUnwrap(ctx.makeImage())
        let row = try [0,64,128].map { x in
            try XCTUnwrap(frame.cropping(to: CGRect(x:x,y:130,width:64,height:64)))
        }
        let samples = [row[0], row[1], row[1], row[2]] + Array(repeating: row[1], count: 10)
        // Two indistinguishable candidates flanked by the same anchors must be rejected.
        XCTAssertNil(PhotoMatch.identify(frame: frame, point: CGPoint(x:0.5,y:0.41), images:samples))
        let hidden = try XCTUnwrap(frame.cropping(to: CGRect(x:32,y:130,width:64,height:64)))
        let withGap = [row[0], row[1], hidden, row[2]] + Array(repeating: row[1], count: 10)
        let grid = try XCTUnwrap(PhotoMatch.Grid(frame))
        let files = grid.bindings(samples: withGap.map { PhotoMatch.Sample($0) })
        XCTAssertTrue(grid.sameContent(as: try XCTUnwrap(PhotoMatch.Grid(frame))))
        XCTAssertNil(grid.key(at: CGPoint(x: 1.0 / 3, y: 0.41)))
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 64, y: 196, width: 64, height: 64))
        let changed = try XCTUnwrap(PhotoMatch.Grid(try XCTUnwrap(ctx.makeImage())))
        XCTAssertFalse(grid.sameContent(as: changed))
        for y in [143, 161, 180] {
            let key = try XCTUnwrap(grid.key(at: CGPoint(x: 0.5, y: Double(y)/390)))
            XCTAssertEqual(files[key], 1)
            XCTAssertEqual(PhotoMatch.identify(frame: frame, point: CGPoint(x:0.5,y:Double(y)/390), images:withGap), 1)
        }
    }
}

extension PhotoMatchTests {
    func testTwoGridCellsCannotExportSameFile() {
        XCTAssertEqual(PhotoMatch.Grid.uniqueBindings([10: 1, 11: 1, 12: 2]), [12: 2])
    }
}

extension PhotoMatchTests {
    func testRepeatedScreenshotsBetweenKnownNeighbours() {
        let files = PhotoMatch.Grid.bridge(first: 2088, last: 2092, count: 3) { _, _ in true }
        XCTAssertEqual(files, [0: 2089, 1: 2090, 2: 2091])
    }

    func testHiddenFileDoesNotResolveIndistinguishableNeighbours() {
        let files = PhotoMatch.Grid.bridge(first: 10, last: 15, count: 3) { position, index in
            position == 2 ? index == 14 : index < 14
        }
        XCTAssertEqual(files, [2: 14])
        XCTAssertTrue(PhotoMatch.Grid.bridge(first: 10, last: 15, count: 3) { _, _ in true }.isEmpty)
    }

    func testRejectUnverifiedOrReversedSequence() {
        XCTAssertTrue(PhotoMatch.Grid.bridge(first: 10, last: 14, count: 3) { i, _ in i != 1 }.isEmpty)
        XCTAssertTrue(PhotoMatch.Grid.bridge(first: 14, last: 10, count: 3) { _, _ in true }.isEmpty)
    }
}

extension PhotoMatchTests {
    func testRememberScreenNeighboursAcrossRowsAndReverseScroll() {
        var memory = PhotoMatch.Neighbours()
        let first: [Int?] = [10, 12, 15, 16, 20, 21]
        XCTAssertEqual(memory.resolve(first) { _, _ in false }, first)
        let down = memory.resolve([nil, nil, 21, 22, 30, 31]) { _, _ in true }
        XCTAssertEqual(down, [16, 20, 21, 22, 30, 31])
        let up = memory.resolve([10, nil, nil, nil, nil, nil]) { _, _ in true }
        XCTAssertEqual(up, first)
        let repeated = memory.resolve([16, nil, nil, nil, nil, nil]) { _, _ in true }
        XCTAssertEqual(repeated, [16, 20, 21, 22, 30, 31])
    }

    func testStopAtMismatchAndDiscardReorderedHistory() {
        var memory = PhotoMatch.Neighbours()
        _ = memory.resolve([10, 11, 12, 13]) { _, _ in true }
        XCTAssertEqual(memory.resolve([10, nil, nil, nil]) { _, file in file != 12 }, [10, 11, nil, nil])
        XCTAssertEqual(memory.resolve([nil, nil, nil]) { _, _ in true }, [nil, nil, nil])
        XCTAssertEqual(memory.resolve([10, nil, 13, 11]) { _, _ in true }, [10, nil, 13, 11])
        XCTAssertEqual(memory.resolve([10, nil]) { _, _ in true }, [10, nil])
    }
}

extension PhotoMatchTests {
    func testRestoreNeighboursAcrossRestartAndReindex() throws {
        var memory = PhotoMatch.Neighbours()
        _ = memory.resolve([0, 1, 3]) { _, _ in true }
        let links = memory.links(keys: ["a", "b", "hidden", "c"])
        let data = try PropertyListEncoder().encode(links)
        let decoded = try PropertyListDecoder().decode([PhotoMatch.Neighbours.Link].self, from: data)
        var restored = PhotoMatch.Neighbours(links: decoded, keys: ["new","a","b","hidden","c"])
        XCTAssertEqual(restored.resolve([nil, nil, 4]) { _, _ in true }, [1, 2, 4])
        var inserted = PhotoMatch.Neighbours(links: decoded, keys: ["a","new","b","hidden","c"])
        XCTAssertEqual(inserted.resolve([0, nil]) { _, _ in true }, [0, nil])
        var edited = PhotoMatch.Neighbours(links: decoded, keys: ["a","changed","hidden","c"])
        XCTAssertEqual(edited.resolve([nil, 3]) { _, _ in true }, [nil, 3])
    }

    func testInvalidCachedSampleRejected() {
        XCTAssertNil(PhotoMatch.Sample(cached: Data([0]), video: false))
        XCTAssertTrue(PhotoMatch.Sample(cached: Data(repeating: 1, count: 768), video: true)?.video == true)
    }
}
