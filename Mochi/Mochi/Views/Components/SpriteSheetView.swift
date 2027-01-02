import SwiftUI

enum SpriteAnimationPhase {
    // Anchor legacy looping callers to an absolute phase unless a one-shot animation provides its own start date.
    static let sharedLoopAnchor = Date(timeIntervalSinceReferenceDate: 0)
    private static let variedLoopPhaseSpreadSeconds: UInt64 = 120

    static func variedLoopAnchor(for seed: String, spriteSheet: String) -> Date {
        let offset = TimeInterval(SpriteMirrorPolicy.hash("\(seed)|\(spriteSheet)|phase") % variedLoopPhaseSpreadSeconds)
        return Date(timeIntervalSinceReferenceDate: -offset)
    }
}

enum SpriteMirrorPolicy {
    enum Mode: Equatable {
        // Mirror timing is expressed in whole-second windows for predictable seeded variation.
        case timed(ClosedRange<UInt64>)
        case stateEntry
        case never
    }

    static func isMirrored(
        state: MochiState,
        seed: String,
        date: Date,
        stateMirrored: Bool
    ) -> Bool {
        switch state.mirrorPolicy {
        case .timed(let range):
            let window = timedWindow(state: state, seed: seed, date: date, range: range).index
            return initialMirroring(seed: "\(seed)|\(state.spriteSheetName)|\(window)")
        case .stateEntry:
            return stateMirrored
        case .never:
            return false
        }
    }

    static func timedWindow(
        state: MochiState, seed: String, date: Date, range: ClosedRange<UInt64>
    ) -> (index: Int, end: Date) {
        let interval = timedInterval(seed: "\(seed)|\(state.spriteSheetName)|interval", range: range)
        let index = Int(date.timeIntervalSinceReferenceDate / interval)
        return (index, Date(timeIntervalSinceReferenceDate: Double(index + 1) * interval))
    }

    static func initialMirroring(seed: String) -> Bool {
        hash(seed) & 1 == 0
    }

    static func timedInterval(seed: String, range: ClosedRange<UInt64>) -> TimeInterval {
        let spread = range.upperBound - range.lowerBound
        let divisor = spread == UInt64.max ? UInt64.max : spread + 1
        return TimeInterval(range.lowerBound + (hash(seed) % divisor))
    }

    static func hash(_ value: String) -> UInt64 {
        let offsetBasis: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        var hash = offsetBasis

        for scalar in value.unicodeScalars {
            hash ^= UInt64(scalar.value)
            hash = hash &* prime
        }

        return hash
    }
}

struct SpriteSheetView: View {
    let spriteSheet: String
    var robotDriver: String? = nil
    var frameCount: Int = 6
    var columns: Int = 6
    var fps: Double = 10
    var animationStartDate: Date = SpriteAnimationPhase.sharedLoopAnchor
    var repeatsAnimation: Bool = true
    var isMirrored: Bool = false
    var customAnimation: CodexPetAnimation? = nil
    var providerEmblem: BuiltInCodexPet? = nil
    var emblemTask: MochiTask = .idle

    @Environment(\.isAnimationPaused) private var isAnimationPaused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let customAnimation {
            CodexPetAtlasView(animation: customAnimation, animationStartDate: animationStartDate,
                              repeats: repeatsAnimation)
        } else if let providerEmblem {
            ProviderPetEmblemView(pet: providerEmblem, task: emblemTask)
        } else {
            let sheet = RobotSpriteSheet.image(spriteSheet, driver: robotDriver).map(Image.init(nsImage:)) ?? Image(spriteSheet)
            TimelineView(.animation(minimumInterval: 1.0 / fps, paused: isAnimationPaused || reduceMotion)) { timeline in
                SpriteFrameView(
                    sheet: sheet,
                    frameCount: frameCount,
                    columns: columns,
                    currentFrame: reduceMotion ? 0 : currentFrame(at: timeline.date),
                    isMirrored: isMirrored
                )
            }
        }
    }

    private func currentFrame(at date: Date) -> Int {
        let elapsed = max(0, date.timeIntervalSince(animationStartDate))
        let frame = Int(elapsed * fps)

        if repeatsAnimation {
            return frame % frameCount
        }

        return min(frame, frameCount - 1)
    }
}

private struct CodexPetAtlasView: View {
    let animation: CodexPetAnimation
    let animationStartDate: Date
    let repeats: Bool
    @Environment(\.isAnimationPaused) private var isAnimationPaused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: isAnimationPaused || reduceMotion || animation.durations.count == 1)) { timeline in
            let frame = reduceMotion ? 0 : animation.frame(elapsed: max(0, timeline.date.timeIntervalSince(animationStartDate)), repeats: repeats)
            GeometryReader { geometry in
                let width = min(geometry.size.width, geometry.size.height * 192 / 208) * 0.82
                let height = width * 208 / 192
                Image(nsImage: animation.image)
                    .resizable().interpolation(.high)
                    .frame(width: width * 8, height: height * CGFloat(animation.rows))
                    .offset(x: -width * CGFloat(frame), y: -height * CGFloat(animation.row))
                    .frame(width: width, height: height, alignment: .topLeading)
                    .clipped()
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct SpriteFrameView: View {
    let sheet: Image
    let frameCount: Int
    let columns: Int
    let currentFrame: Int
    let isMirrored: Bool

    var body: some View {
        GeometryReader { geometry in
            let frameWidth = geometry.size.width
            let frameHeight = geometry.size.height
            let rows = (frameCount + columns - 1) / columns

            let col = currentFrame % columns
            let row = currentFrame / columns

            sheet
                .interpolation(.none)
                .resizable()
                .frame(width: frameWidth * CGFloat(columns),
                       height: frameHeight * CGFloat(rows))
                .offset(x: -frameWidth * CGFloat(col),
                        y: -frameHeight * CGFloat(row))
        }
        .clipped()
        .scaleEffect(x: isMirrored ? -1 : 1, y: 1, anchor: .center)
    }
}
