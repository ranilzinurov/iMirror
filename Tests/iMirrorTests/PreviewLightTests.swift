import XCTest
import AppKit
@testable import iMirror
final class PreviewLightTests: XCTestCase {
    @MainActor func testWhiteLevel() throws {
        let view = PreviewView(frame: NSRect(x: 0,y: 0,width: 64,height: 64))
        view.setLight(85)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(view.bounds)
        view.setFrame(try XCTUnwrap(ctx.makeImage()))
        view.layoutSubtreeIfNeeded()
        view.layer!.render(in: ctx)
        let white = ctx.data!.assumingMemoryBound(to: UInt8.self)[32*256+128]
        XCTAssertLessThan(white, 248)
        XCTAssertGreaterThan(white, 180)
    }
}

extension PreviewLightTests {
    @MainActor func testUSBMidtonesAndHighlights() throws {
        let view = PreviewView(frame: NSRect(x:0,y:0,width:128,height:64))
        view.setLight(100)
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try XCTUnwrap(CGContext(data:nil,width:128,height:64,bitsPerComponent:8,bytesPerRow:512,space:rgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let patches = [[119,119,119],[236,236,236],[250,185,82],[16,90,235]]
        for (i,c) in patches.enumerated() {
            context.setFillColor(CGColor(colorSpace:rgb,components:c.map { CGFloat($0)/255 }+[1])!)
            context.fill(CGRect(x:i*32,y:0,width:32,height:64))
        }
        view.showCaptureFrame(try XCTUnwrap(context.makeImage()))
        view.layoutSubtreeIfNeeded()
        context.clear(view.bounds)
        view.layer!.render(in:context)
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        for (i,c) in patches.enumerated() {
            for j in 0..<3 {
                XCTAssertEqual(Int(bytes[32*512+(i*32+16)*4+j]), c[j], accuracy:2)
            }
        }
    }
}
