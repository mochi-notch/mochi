import SwiftUI

struct SessionSpriteView: View {
    let state: MochiState
    let isPrimarySprite: Bool
    var mirrorSeed: String = "session-sprite"
    var animationStartDate: Date = SpriteAnimationPhase.sharedLoopAnchor
    var repeatsAnimation = true
    /// When the session last changed; an idle mascot stops bobbing a minute after it. Nil keeps it bobbing.
    var idleSince: Date? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isAnimationPaused) private var isAnimationPaused
    @AppStorage(CodexMascot.preferenceKey) private var codexMascot = CodexMascot.defaultChoice
    @AppStorage(CodexPetLibrary.selectionKey) private var petSelection = ""
    @AppStorage("claudePetSelection") private var claudePetSelection = ""
    @AppStorage("geminiPetSelection") private var geminiPetSelection = ""
    private let petLibrary = CodexPetLibrary.shared
    @State private var mirroring = SpriteMirroring()
    @State private var animatedVerticalOffset: CGFloat = 0
    @State private var settleCheck = 0

    private func bobAmplitude(now: Date) -> CGFloat {
        guard !reduceMotion, state.bobAmplitude > 0,
              !GrassSpriteMotion.isIdleSettled(state: state, idleSince: idleSince, now: now) else { return 0 }
        return isPrimarySprite ? state.bobAmplitude : state.bobAmplitude * 0.67
    }

    /// The moment a still-bobbing idle mascot settles, so the view re-evaluates once then.
    private func settlesAt(bobAmplitude: CGFloat) -> Date? {
        guard bobAmplitude > 0 else { return nil }
        return GrassSpriteMotion.idleSettleDate(state: state, idleSince: idleSince)
    }

    private var trembleAmplitude: CGFloat {
        guard !reduceMotion, state.emotion == .sob else { return 0 }
        return Self.sobTrembleAmplitude
    }

    private var spriteVerticalOffset: CGFloat {
        switch state.task {
        case .idle, .sleeping, .compacting: -3
        default: 0
        }
    }

    private static let sobTrembleAmplitude: CGFloat = 0.2
    private var selectedPet: String {
        switch state.spriteFamily {
        case .codex: petSelection
        case .claude: claudePetSelection
        case .gemini: geminiPetSelection
        case .terminal, .grok: ""
        }
    }

    var body: some View {
        let custom = petLibrary.animation(selection: selectedPet, task: state.task)
        let emblem = petLibrary.emblem(selection: selectedPet, provider: state.spriteFamily.petProvider)
        let state = petLibrary.state(state, selection: selectedPet, legacy: codexMascot)
        Group {
            if custom == nil, emblem == nil {
                HeaderSprite(
                    state: state, seed: mirrorSeed, start: effectiveAnimationStartDate,
                    repeats: repeatsAnimation, primary: isPrimarySprite, idleSince: state.task == .idle ? idleSince : nil,
                    reduceMotion: reduceMotion, paused: isAnimationPaused
                )
                .frame(width: 32, height: 32)
                // The layer view takes no clicks itself; this keeps the mascot's click and right-click working.
                .contentShape(Rectangle())
            } else {
                petSprite(state: state, custom: custom, emblem: emblem)
            }
        }
        .offset(y: custom == nil ? animatedVerticalOffset : 0)
        .onAppear {
            animatedVerticalOffset = spriteVerticalOffset
        }
        .onChange(of: spriteVerticalOffset) { _, newValue in
            if reduceMotion {
                animatedVerticalOffset = newValue
            } else {
                withAnimation(MochiMotion.quick) { animatedVerticalOffset = newValue }
            }
        }
    }

    private func petSprite(state: MochiState, custom: CodexPetAnimation?, emblem: BuiltInCodexPet?) -> some View {
        _ = settleCheck
        let bob = bobAmplitude(now: Date())
        let settleDate = settlesAt(bobAmplitude: bob)
        return TimelineView(.animation(minimumInterval: state.motionFrameInterval, paused: isAnimationPaused || (bob == 0 && trembleAmplitude == 0))) { timeline in
            let presentation = mirroring.spriteSheetPresentation(state: state, seed: mirrorSeed, at: timeline.date)
            SpriteSheetView(
                spriteSheet: presentation.spriteSheetName,
                robotDriver: state.robotDriver,
                frameCount: state.frameCount,
                columns: state.columns,
                fps: state.animationFPS,
                animationStartDate: effectiveAnimationStartDate,
                repeatsAnimation: repeatsAnimation,
                isMirrored: presentation.renderMirrored,
                customAnimation: custom,
                providerEmblem: emblem,
                emblemTask: state.task
            )
            .frame(width: 32, height: 32)
            .offset(
                x: trembleOffset(at: timeline.date, amplitude: trembleAmplitude),
                y: bobOffset(at: timeline.date, duration: state.bobDuration, amplitude: bob)
            )
        }
        .spriteMirroring($mirroring, seed: mirrorSeed, state: state)
        .task(id: settleDate) {
            if await GrassSpriteMotion.sleep(until: settleDate) { settleCheck &+= 1 }
        }
    }

    private var effectiveAnimationStartDate: Date {
        guard repeatsAnimation, animationStartDate == SpriteAnimationPhase.sharedLoopAnchor else {
            return animationStartDate
        }

        return SpriteAnimationPhase.variedLoopAnchor(for: mirrorSeed, spriteSheet: state.spriteSheetName)
    }
}
