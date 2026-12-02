import SwiftUI

/// Identifies a view that morphs between the closed notch and the expanded panel.
enum LiveActivityMorphID: Hashable {
    case albumArt
}

private struct LiveActivityNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var liveActivityNamespace: Namespace.ID? {
        get { self[LiveActivityNamespaceKey.self] }
        set { self[LiveActivityNamespaceKey.self] = newValue }
    }
}

/// Applies a matched geometry effect when a namespace is available and Reduce Motion is off.
struct LiveActivityMorphModifier: ViewModifier {
    let id: LiveActivityMorphID
    @Environment(\.liveActivityNamespace) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if let namespace, !reduceMotion {
            content.matchedGeometryEffect(id: id, in: namespace)
        } else {
            content
        }
    }
}

extension View {
    func liveActivityMorph(_ id: LiveActivityMorphID) -> some View {
        modifier(LiveActivityMorphModifier(id: id))
    }
}

extension AnyTransition {
    /// Blur-replace for live-activity swaps, plain opacity under Reduce Motion.
    static func liveActivitySwap(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }
}
