import SwiftUI

/// Original Mochi companions inspired by each provider's visual language, not official mascot art.
struct ProviderPetEmblemView: View {
    let pet: BuiltInCodexPet
    let task: MochiTask
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isAnimationPaused) private var isAnimationPaused

    var body: some View {
        let active = task == .working || task == .waiting || task == .compacting
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion || isAnimationPaused || !active)) { timeline in
            let phase = reduceMotion || !active ? 0 : sin(timeline.date.timeIntervalSinceReferenceDate * (task == .waiting ? 2 : 4))
            GeometryReader { geometry in
                let size = min(geometry.size.width, geometry.size.height) * 0.78
                ZStack {
                    if pet == .ember {
                        ForEach(0..<12) { index in
                            Capsule().fill(Color(red: 0.88, green: 0.51, blue: 0.36))
                                .frame(width: size * 0.12, height: size * 0.3)
                                .offset(y: -size * 0.34)
                                .rotationEffect(.degrees(Double(index) * 30))
                        }
                        Circle().fill(Color(red: 0.88, green: 0.51, blue: 0.36)).frame(width: size * 0.64, height: size * 0.64)
                    } else {
                        PetSparkShape().fill(LinearGradient(colors: [.cyan, .blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: size, height: size)
                    }
                    HStack(spacing: size * 0.12) {
                        ForEach(0..<2) { _ in
                            Capsule().fill(Color.black.opacity(0.85))
                                .frame(width: size * 0.07, height: size * (task == .sleeping ? 0.035 : 0.15))
                        }
                    }
                }
                .scaleEffect(1 + phase * 0.04)
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }.accessibilityHidden(true)
    }
}

private struct PetSparkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.midY), control: CGPoint(x: rect.midX, y: rect.midY))
        path.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.midY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.midY), control: CGPoint(x: rect.midX, y: rect.midY))
        path.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.midY))
        path.closeSubpath()
        return path
    }
}
