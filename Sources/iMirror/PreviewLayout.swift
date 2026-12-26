import AppKit
import iMirrorCore

// Always reserve two lines below the phone, even after dismissing a message.
let statusStripHeight: CGFloat = 36

func previewArea(_ content: CGSize) -> CGSize {
    CGSize(width: content.width, height: max(1, content.height - statusStripHeight))
}

func resizedMirrorContent(current: CGSize, proposed: CGSize, video: CGSize) -> CGSize {
    guard video.width > 0, video.height > 0 else { return proposed }
    let ratio = video.width / video.height
    let horizontal = abs(proposed.width - current.width) >= abs(proposed.height - current.height)
    let width = horizontal ? proposed.width : previewArea(proposed).height * ratio
    let w = max(260, 200 * ratio, width)
    return CGSize(width: w, height: w / ratio + statusStripHeight)
}

func adaptPreviewWindow(_ window: NSWindow, to size: NSSize) {
    let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? window.frame
    let available = window.contentRect(forFrameRect: visible).size
    let current = window.contentView?.bounds.size ?? size
    let target = adaptedPreviewSize(current: previewArea(current), frame: size, available: previewArea(available))
    if !window.styleMask.contains(.fullScreen) {
        window.setContentSize(NSSize(width: target.width, height: target.height + statusStripHeight))
        var rect = window.frame
        rect.origin.x = max(visible.minX, min(rect.minX, visible.maxX - rect.width))
        rect.origin.y = max(visible.minY, min(rect.minY, visible.maxY - rect.height))
        window.setFrame(rect, display: true)
    }
}
