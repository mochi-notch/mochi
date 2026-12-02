import AppKit
import SwiftUI

/// Invisible background that turns trackpad swipes over its bounds into a callback.
/// It never takes clicks. A swipe (and the rest of that gesture) is consumed so nothing else scrolls.
struct ScrollSwipeCatcher: NSViewRepresentable {
    let axis: SwipeRecognizer.Axis
    let onSwipe: (SwipeRecognizer.Swipe) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView(axis: axis)
        view.onSwipe = onSwipe
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.onSwipe = onSwipe
    }

    static func dismantleNSView(_ nsView: CatcherView, coordinator: ()) {
        nsView.removeMonitor()
    }

    final class CatcherView: NSView {
        var onSwipe: ((SwipeRecognizer.Swipe) -> Void)?
        private var recognizer: SwipeRecognizer
        private var monitor: Any?
        private var consumingGesture = false

        init(axis: SwipeRecognizer.Axis) {
            recognizer = SwipeRecognizer(axis: axis)
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }

            if event.phase.contains(.began) { consumingGesture = false }
            // Momentum after a consumed swipe is swallowed too.
            if consumingGesture, !event.momentumPhase.isEmpty {
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    consumingGesture = false
                }
                return nil
            }

            let wasConsuming = consumingGesture
            let swipe = recognizer.feed(event)
            if let swipe {
                consumingGesture = true
                onSwipe?(swipe)
                return nil
            }
            if wasConsuming {
                // Still the same gesture: keep it from scrolling anything sideways.
                return nil
            }
            return event
        }
    }
}
