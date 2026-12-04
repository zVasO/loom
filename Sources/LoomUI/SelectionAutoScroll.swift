import AppKit
import SwiftUI

// A selection dragged past the top or the bottom of a scroll view scrolls
// it, as a web page does: the farther past the edge, the faster. Placed in
// the scroll view's content, it finds the `NSScrollView` SwiftUI draws it
// with, and watches the window's drags — a press that began in it only.

/// The speed of the scroll for a pointer `distance` points past the edge
/// (or inside the edge's margin): points per tick, at 60 ticks a second.
/// Pure, for the tests.
public enum SelectionAutoScrollSpeed {
    /// Inside the viewport, this close to the edge already scrolls.
    public static let margin: CGFloat = 10
    /// Past this far, the speed stops growing.
    public static let reach: CGFloat = 160

    public static func step(distance: CGFloat) -> CGFloat {
        guard distance > 0 else { return 0 }
        let ratio = min(distance, reach) / reach
        // Slow by the edge, a page a second or more far past it.
        return 2 + ratio * ratio * 46
    }
}

/// The watch, as a background of a scroll view's content.
///
/// `onScroll` hears each step, in the content's own top-down points
/// (negative upwards): a view that follows the pointer itself (the
/// terminal's selection) moves its head by it. `replaysDrag`: after each
/// step the drag is sent again where the pointer stands, so a selection the
/// view does not own (selectable text) extends over what scrolled in.
public struct SelectionAutoScroll: NSViewRepresentable {
    let replaysDrag: Bool
    let onScroll: ((CGFloat) -> Void)?

    public init(replaysDrag: Bool, onScroll: ((CGFloat) -> Void)? = nil) {
        self.replaysDrag = replaysDrag
        self.onScroll = onScroll
    }

    public func makeNSView(context: Context) -> WatchView {
        let view = WatchView()
        view.replaysDrag = replaysDrag
        view.onScroll = onScroll
        return view
    }

    public func updateNSView(_ view: WatchView, context: Context) {
        view.replaysDrag = replaysDrag
        view.onScroll = onScroll
    }

    public final class WatchView: NSView {
        var replaysDrag = false
        var onScroll: ((CGFloat) -> Void)?

        private var monitor: Any?
        private var timer: Timer?
        /// A press began inside the scroll view's visible part.
        private var tracking = false
        private var lastDrag: NSEvent?
        private var replaying = false

        // Never in the way of a click: the view is a probe only.
        public override func hitTest(_ point: NSPoint) -> NSView? { nil }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
                [weak self] event in
                self?.handle(event)
                return event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            timer?.invalidate()
        }

        private var scrollView: NSScrollView? { enclosingScrollView }

        private func handle(_ event: NSEvent) {
            guard !replaying, event.window === window, let scrollView else { return }
            switch event.type {
            case .leftMouseDown:
                stop()
                let point = scrollView.convert(event.locationInWindow, from: nil)
                // Not on the scroller: that drag is the scroll bar's.
                let scrollerWidth = scrollView.verticalScroller?.frame.width ?? 0
                let inside = scrollView.bounds.contains(point)
                    && point.x < scrollView.bounds.maxX - scrollerWidth
                tracking = inside
            case .leftMouseDragged:
                guard tracking else { return }
                lastDrag = event
                if edgeStep(for: event) != 0 {
                    start()
                } else {
                    stop()
                }
            case .leftMouseUp:
                tracking = false
                stop()
            default:
                break
            }
        }

        /// The step the pointer asks for: negative upwards, 0 between the edges.
        private func edgeStep(for event: NSEvent) -> CGFloat {
            guard let scrollView, let document = scrollView.documentView else { return 0 }
            let clip = scrollView.contentView
            let point = document.convert(event.locationInWindow, from: nil)
            let visible = clip.documentVisibleRect
            let margin = SelectionAutoScrollSpeed.margin
            let above: CGFloat
            let below: CGFloat
            if document.isFlipped {
                above = (visible.minY + margin) - point.y
                below = point.y - (visible.maxY - margin)
            } else {
                above = point.y - (visible.maxY - margin)
                below = (visible.minY + margin) - point.y
            }
            if above > 0 { return -SelectionAutoScrollSpeed.step(distance: above) }
            if below > 0 { return SelectionAutoScrollSpeed.step(distance: below) }
            return 0
        }

        private func start() {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            // Common modes: a drag runs the loop in its tracking mode.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        private func stop() {
            timer?.invalidate()
            timer = nil
        }

        private func tick() {
            guard tracking, let event = lastDrag, let scrollView,
                  let document = scrollView.documentView else { return stop() }
            let step = edgeStep(for: event)
            guard step != 0 else { return stop() }
            let clip = scrollView.contentView
            let visible = clip.documentVisibleRect
            let height = document.frame.height
            let maxOffset = max(0, height - visible.height)
            // The offset from the top of the content, whatever the flip.
            let top = document.isFlipped ? visible.minY : height - visible.maxY
            let next = min(max(0, top + step), maxOffset)
            let moved = next - top
            guard moved != 0 else { return }
            var origin = clip.bounds.origin
            origin.y = document.isFlipped ? next : height - next - visible.height
            clip.scroll(to: origin)
            scrollView.reflectScrolledClipView(clip)
            onScroll?(moved)
            if replaysDrag { replay(event) }
        }

        /// The drag again, where the pointer stands: what selects under it
        /// reads what scrolled in.
        private func replay(_ event: NSEvent) {
            guard let window,
                  let again = NSEvent.mouseEvent(with: .leftMouseDragged,
                                                 location: event.locationInWindow,
                                                 modifierFlags: event.modifierFlags,
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber,
                                                 context: nil,
                                                 eventNumber: 0,
                                                 clickCount: event.clickCount,
                                                 pressure: 1)
            else { return }
            replaying = true
            window.sendEvent(again)
            replaying = false
        }
    }
}
