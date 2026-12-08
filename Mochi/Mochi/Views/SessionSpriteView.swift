import SwiftUI

struct SessionSpriteView: View {
    let state: MochiState
    let isPrimarySprite: Bool
    var mirrorSeed: String = "session-sprite"
    var animationStartDate: Date = SpriteAnimationPhase.sharedLoopAnchor
    var repeatsAnimation = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isAnimationPaused) private var isAnimationPaused
    @AppStorage(CodexMascot.preferenceKey) private var codexMascot = CodexMascot.defaultChoice
    @AppStorage(CodexPetLibrary.selectionKey) private var petSelection = ""
    @AppStorage("claudePetSelection") private var claudePetSelection = ""
    @AppStorage("geminiPetSelection") private var geminiPetSelection = ""
    private let petLibrary = CodexPetLibrary.shared
    @State private var mirroring = SpriteMirroring()
    @State private var animatedVerticalOffset: CGFloat = 0

    private var bobAmplitude: CGFloat {
        guard !reduceMotion, state.bobAmplitude > 0 else { return 0 }
        return isPrimarySprite ? state.bobAmplitude : state.bobAmplitude * 0.67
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
        case .terminal: ""
        }
    }

    var body: some View {
        let custom = petLibrary.animation(selection: selectedPet, task: state.task)
        let emblem = petLibrary.emblem(selection: selectedPet, provider: state.spriteFamily.petProvider)
        let state = petLibrary.state(state, selection: selectedPet, legacy: codexMascot)
        return TimelineView(.animation(minimumInterval: state.motionFrameInterval, paused: isAnimationPaused || (bobAmplitude == 0 && trembleAmplitude == 0))) { timeline in
            let presentation = mirroring.spriteSheetPresentation(state: state, seed: mirrorSeed, at: timeline.date)
            SpriteSheetView(
                spriteSheet: presentation.spriteSheetName,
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
                y: bobOffset(at: timeline.date, duration: state.bobDuration, amplitude: bobAmplitude)
            )
            .offset(y: custom == nil ? animatedVerticalOffset : 0)
        }
        .spriteMirroring($mirroring, seed: mirrorSeed, state: state)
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

    private var effectiveAnimationStartDate: Date {
        guard repeatsAnimation, animationStartDate == SpriteAnimationPhase.sharedLoopAnchor else {
            return animationStartDate
        }

        return SpriteAnimationPhase.variedLoopAnchor(for: mirrorSeed, spriteSheet: state.spriteSheetName)
    }
}
