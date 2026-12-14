#if os(macOS)
import AppKit
import SwiftUI

/// A transparent drag target between the floating toolbar controls.
struct FridayWindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> FridayWindowDragView { FridayWindowDragView() }
    func updateNSView(_ view: FridayWindowDragView, context: Context) {}
}

final class FridayWindowDragView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !visibleRect.isEmpty { addCursorRect(visibleRect, cursor: .arrow) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        window.performDrag(with: event)
    }
}

#endif
