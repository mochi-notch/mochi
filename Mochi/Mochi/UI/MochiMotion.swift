import SwiftUI

enum MochiMotion {
    /// Hover, press, small state flips (toggles, chevrons, hover fades).
    static let quick: Animation = .snappy(duration: 0.18)
    /// Default for in-panel content changes: tabs, disclosure/pickers, bars, rings, row expansion.
    static let standard: Animation = .smooth(duration: 0.3)
    /// Panel open / panel height / full-player swap. Slight lift, no visible overshoot.
    static let panel: Animation = .snappy(duration: 0.38, extraBounce: 0.04)
    /// Panel close and collapsed-hover exit: quicker, fully damped.
    static let panelExit: Animation = .smooth(duration: 0.28)
    /// The one place a small, deliberate bounce is allowed (approval badge arrival, mascot tap).
    static let attention: Animation = .snappy(duration: 0.32, extraBounce: 0.15)

}
