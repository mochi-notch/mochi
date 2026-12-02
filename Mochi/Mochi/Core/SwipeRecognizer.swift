import AppKit

/// Turns a stream of trackpad scroll events into one discrete swipe per gesture.
nonisolated struct SwipeRecognizer {
    enum Axis { case vertical, horizontal }
    /// Physical finger direction.
    enum Swipe: Equatable { case up, down, left, right }

    let axis: Axis
    var threshold: CGFloat = 24

    private var travelX: CGFloat = 0
    private var travelY: CGFloat = 0
    private var hasFired = false

    init(axis: Axis, threshold: CGFloat = 24) {
        self.axis = axis
        self.threshold = threshold
    }

    /// Feed each scroll event. Returns a swipe once per gesture when the accumulated finger travel along `axis`
    /// passes `threshold` and dominates the other axis. Momentum events are ignored. A gesture starts at `.began`
    /// and state resets at `.ended` / `.cancelled`. Events with no phase (mouse wheels) are ignored.
    mutating func feed(
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        deltaX: CGFloat,
        deltaY: CGFloat,
        isDirectionInverted: Bool
    ) -> Swipe? {
        guard momentumPhase.isEmpty else { return nil }
        guard !phase.isEmpty else { return nil }

        if phase.contains(.began) || phase.contains(.mayBegin) {
            reset()
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            reset()
            return nil
        }
        guard !hasFired else { return nil }

        // With natural scrolling, fingers moving down/right give positive deltas.
        travelY += isDirectionInverted ? deltaY : -deltaY
        travelX += isDirectionInverted ? deltaX : -deltaX

        let primary = axis == .vertical ? travelY : travelX
        let other = axis == .vertical ? travelX : travelY
        guard abs(primary) >= threshold, abs(primary) > abs(other) else { return nil }

        hasFired = true
        switch axis {
        case .vertical: return primary > 0 ? .down : .up
        case .horizontal: return primary > 0 ? .right : .left
        }
    }

    /// True once this gesture has produced a swipe, until it ends.
    var hasFiredInCurrentGesture: Bool { hasFired }

    mutating func feed(_ event: NSEvent) -> Swipe? {
        guard event.hasPreciseScrollingDeltas else { return nil }
        return feed(
            phase: event.phase,
            momentumPhase: event.momentumPhase,
            deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY,
            isDirectionInverted: event.isDirectionInvertedFromDevice
        )
    }

    private mutating func reset() {
        travelX = 0
        travelY = 0
        hasFired = false
    }
}
