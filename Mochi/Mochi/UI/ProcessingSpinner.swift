import SwiftUI

struct ProcessingSpinner: View {
    let color: Color
    @Environment(\.isAnimationPaused) private var isAnimationPaused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let symbols = WorkingIndicatorPresentation.animatedSymbols
    private static let frameInterval: TimeInterval = 0.15

    init(color: Color = TerminalColors.claudeOrange) {
        self.color = color
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: Self.frameInterval, paused: isAnimationPaused || reduceMotion)) { context in
            Text(reduceMotion ? WorkingIndicatorPresentation.waitingSymbol : Self.symbols[Self.phase(at: context.date, paused: isAnimationPaused)])
                .panelFont(.body, weight: .bold)
                .foregroundColor(color)
                .frame(width: 12, alignment: .center)
        }
    }

    static func phase(at date: Date, paused: Bool) -> Int {
        guard !paused else { return 0 }
        return Int(date.timeIntervalSinceReferenceDate / frameInterval) % symbols.count
    }
}
