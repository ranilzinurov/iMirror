import XCTest
import Metal
import CoreVideo
@testable import iMirror

final class MetalPreviewTests: XCTestCase {
    func testCoreImageTextureCoordinatesAndSRGBLevels() throws {
        guard let renderer = MetalPreview(size: CGSize(width: 32, height: 32)) else { throw XCTSkip("No Metal device") }
        var result: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(nil, 32, 32, kCVPixelFormatType_32BGRA, options, &result), 0)
        let pixel = try XCTUnwrap(result)
        CVPixelBufferLockBaseAddress(pixel, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixel))
        for y in 0..<32 {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(pixel)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<32 { row[x] = y < 16 ? 0xfffab952 : 0xffececec }
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 32, height: 32, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderWrite, .shaderRead, .renderTarget]
        let texture = try XCTUnwrap(renderer.queue.device.makeTexture(descriptor: desc))
        let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        renderer.encode(pixel, into: texture, command: command)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        var bytes = [UInt8](repeating: 0, count: 4096)
        texture.getBytes(&bytes, bytesPerRow: 128, from: MTLRegionMake2D(0, 0, 32, 32), mipmapLevel: 0)
        for (row, expected) in [(24,[82,185,250]), (4,[236,236,236])] {
            for channel in 0..<3 {
                XCTAssertEqual(Int(bytes[row*128+channel]), expected[channel], accuracy: 2)
            }
        }
    }
}

extension MetalPreviewTests {
    func testFeedRejectsChangedSizeAndRetiredRenderer() throws {
        guard let renderer = MetalPreview(size: CGSize(width: 32, height: 32)) else { throw XCTSkip("No Metal device") }
        let feed = MetalFeed()
        func pixel(_ width: Int) throws -> CVPixelBuffer {
            var buffer: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil, width, 32, kCVPixelFormatType_32BGRA, nil, &buffer), 0)
            return try XCTUnwrap(buffer)
        }
        let frame = try pixel(32)
        XCTAssertFalse(feed.submit(frame))
        feed.attach(renderer)
        XCTAssertFalse(feed.submit(try pixel(64)))
        renderer.stop()
        XCTAssertFalse(feed.submit(frame))
    }
}

extension MetalPreviewTests {
    func testCoreDevicePaddingIsRemovedBeforeRotation() throws {
        let panel = CGSize(width: 828, height: 1792)
        let raw = CGSize(width: 832, height: 1808)
        XCTAssertEqual(MetalPreview.visibleSize(raw, nativeSize: panel), panel)
        XCTAssertEqual(MetalPreview.visibleSize(raw, nativeSize: nil), raw)
        XCTAssertEqual(MetalPreview.visibleSize(raw, nativeSize: CGSize(width: 414, height: 896)), raw)
        let frames = USBVideoFrames()
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 832, 1808, kCVPixelFormatType_32BGRA, nil, &buffer), 0)
        let pixel = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixel, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixel))
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        memset(base, 0, stride * 1808)
        for y in 0..<1792 { memset(base.advanced(by: stride * y), 255, 828 * 4) }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        frames.receive(pixel, at: 1)
        frames.nativeSize = panel
        for quarter in 0..<4 {
            frames.turn = quarter
            let image = try XCTUnwrap(frames.screenshot())
            XCTAssertEqual(CGSize(width: image.width, height: image.height),
                           MetalPreview.displaySize(panel, quarter: quarter))
            let data = try XCTUnwrap(image.dataProvider?.data)
            let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
            for y in [0, image.height - 1] {
                for x in [0, image.width - 1] {
                    let offset = y * image.bytesPerRow + x * 4
                    for c in 0..<4 { XCTAssertEqual(bytes[offset + c], 255) }
                }
            }
        }
        frames.reset()
        XCTAssertNil(frames.nativeSize)
    }
}
