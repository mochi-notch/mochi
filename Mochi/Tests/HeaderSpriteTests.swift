import AppKit
import SwiftUI
import XCTest
@testable import Mochi

@MainActor
final class HeaderSpriteTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000.12713)

    func testDiscreteKeyframesMatchTimelineAcrossSheetsAndTurns() throws {
        for family in [MochiSpriteFamily.claude, .codex, .terminal, .gemini, .grok] {
            for task in MochiTask.allCases {
                for emotion in MochiEmotion.allCases {
                    let state = MochiState(task: task, emotion: emotion, spriteFamily: family)
                    for primary in [true, false] {
                        let seed = primary ? "session-a" : "session-b"
                        let start = SpriteAnimationPhase.variedLoopAnchor(for: seed, spriteSheet: state.spriteSheetName)
                        let sprite = HeaderSprite(state: state, seed: seed, start: start, repeats: true,
                                                  primary: primary, idleSince: nil, reduceMotion: false, paused: false)
                        try checkFramesAndTurns(sprite)
                        for scale in [1.0, 2.0] {
                            try checkMotion(sprite, scale: scale)
                        }
                    }
                }
            }
        }
    }

    private func checkFramesAndTurns(_ sprite: HeaderSprite) throws {
        let state = sprite.state
        var old = SpriteMirroring()
        old.update(seed: sprite.seed, state: state)
        let layer = CALayer()
        sprite.animateFrames(on: layer, at: now, time: 100)
        let animation = try XCTUnwrap(layer.animation(forKey: "frames") as? CAKeyframeAnimation)
        XCTAssertEqual(animation.calculationMode, .discrete)
        let frames = try XCTUnwrap(animation.values as? [NSValue])
        XCTAssertEqual(frames.count, state.frameCount)
        for i in 0..<128 {
            let offset = Double(i) * 2.371
            let date = now.addingTimeInterval(offset)
            let index = Int((100 + offset - animation.beginTime) / animation.duration * Double(frames.count)) % frames.count
            let expected = Int(date.timeIntervalSince(sprite.start) * state.animationFPS) % state.frameCount
            let rect = frames[index].rectValue
            XCTAssertEqual(rect.origin.x, Double(expected % state.columns) / Double(state.columns), accuracy: 1e-10)
            XCTAssertEqual(rect.width, 1 / Double(state.columns), accuracy: 1e-10)
            XCTAssertEqual(sprite.presentation(at: date),
                           old.spriteSheetPresentation(state: state, seed: sprite.seed, at: date))
        }
    }

    private func checkMotion(_ sprite: HeaderSprite, scale: CGFloat) throws {
        let layer = CALayer()
        let state = sprite.state
        sprite.animateMotion(on: layer, at: now, time: 100, scale: scale)
        let animation = layer.animation(forKey: "motion") as? CAKeyframeAnimation
        let points = animation?.values as? [NSValue]
        if let animation {
            XCTAssertEqual(animation.calculationMode, .discrete)
            XCTAssertEqual(animation.beginTime, 100)
            XCTAssertEqual(animation.duration, state.emotion == .sob ? 0.5 : state.bobDuration)
            XCTAssertEqual(Double(try XCTUnwrap(points).count) * state.motionFrameInterval, animation.duration, accuracy: 1e-8)
        }
        for i in 0..<90 {
            let date = now.addingTimeInterval(Double(i) * state.motionFrameInterval)
            let point = points.map { $0[i % $0.count].pointValue } ?? layer.position
            let amplitude = state.bobAmplitude * (sprite.primary ? 1 : 0.67)
            let y = bobOffset(at: date, duration: state.bobDuration, amplitude: amplitude)
            let x = trembleOffset(at: date, amplitude: state.emotion == .sob ? 0.5 : 0)
            XCTAssertEqual(point.y - 16, (y * scale).rounded() / scale)
            XCTAssertEqual(point.x - 16, (x * scale).rounded() / scale)
        }
    }

    func testSobTrembleMovesOneRetinaPixelInEitherDirection() throws {
        let sprite = HeaderSprite(state: .init(task: .idle, emotion: .sob), seed: "test", start: now,
                                  repeats: true, primary: true, idleSince: nil, reduceMotion: false, paused: false)
        let layer = CALayer()
        sprite.animateMotion(on: layer, at: now, time: 100, scale: 2)
        let motion = try XCTUnwrap(layer.animation(forKey: "motion") as? CAKeyframeAnimation)
        let points = try XCTUnwrap(motion.values as? [NSValue])
        XCTAssertEqual(Set(points.map { $0.pointValue.x }), [15.5, 16, 16.5])
        XCTAssertTrue(points.allSatisfy { $0.pointValue.y == 16 })
    }

    func testOnlyTimedMirrorsScheduleTurnsWhileMoving() {
        for task in MochiTask.allCases {
            let state = MochiState(task: task)
            for (paused, reduced) in [(false, false), (true, false), (false, true)] {
                let sprite = HeaderSprite(state: state, seed: "test", start: now, repeats: true, primary: true,
                                          idleSince: nil, reduceMotion: reduced, paused: paused)
                let next = sprite.nextTransition(after: now)
                if case .timed(let range) = state.mirrorPolicy, !paused, !reduced {
                    let interval = SpriteMirrorPolicy.timedInterval(seed: "test|\(state.spriteSheetName)|interval", range: range)
                    let window = floor(now.timeIntervalSinceReferenceDate / interval)
                    let end = Date(timeIntervalSinceReferenceDate: (window + 1) * interval)
                    XCTAssertEqual(next, end)
                    XCTAssertEqual(sprite.nextTransition(after: end), end.addingTimeInterval(interval))
                } else {
                    XCTAssertNil(next)
                }
            }
        }
    }

    func testWorkingFrameAtStartAndEitherSideOfBoundary() {
        let sprite = HeaderSprite(state: .init(task: .working), seed: "test", start: now,
                                  repeats: true, primary: true, idleSince: nil, reduceMotion: false, paused: true)
        let layer = CALayer()
        for (offset, index) in [(-1.0, 0), (0, 0), (0.24999, 0), (0.25, 1), (0.25001, 1)] {
            sprite.animateFrames(on: layer, at: now.addingTimeInterval(offset), time: 100)
            XCTAssertEqual(layer.contentsRect, sprite.frameRect(index))
        }
    }

    func testWaveHoldsLastFrameAndDoesNotLoop() throws {
        let state = MochiState(task: .waving)
        let sprite = HeaderSprite(state: state, seed: "launch", start: now, repeats: false,
                                  primary: true, idleSince: nil, reduceMotion: false, paused: false)
        let layer = CALayer()
        sprite.animateFrames(on: layer, at: now.addingTimeInterval(1), time: 100)
        let wave = try XCTUnwrap(layer.animation(forKey: "frames") as? CAKeyframeAnimation)
        XCTAssertEqual(wave.duration, 2.6, accuracy: 1e-8)
        XCTAssertEqual(wave.beginTime, 99)
        XCTAssertEqual(wave.repeatCount, 0)
        XCTAssertEqual(layer.contentsRect, sprite.frameRect(state.frameCount - 1))
        let after = CALayer()
        sprite.animateFrames(on: after, at: now.addingTimeInterval(4), time: 100)
        XCTAssertNil(after.animationKeys())
        XCTAssertEqual(after.contentsRect, layer.contentsRect)
    }

    func testSettledIdleStopsTurnsAndBobButKeepsFrames() {
        let sprite = HeaderSprite(state: .idle, seed: "test", start: now, repeats: true, primary: true,
                                  idleSince: now, reduceMotion: false, paused: false)
        let settle = now.addingTimeInterval(60)
        XCTAssertEqual(sprite.nextTransition(after: settle.addingTimeInterval(-0.1)), settle)
        XCTAssertNil(sprite.nextTransition(after: settle))
        let layer = CALayer()
        sprite.animateMotion(on: layer, at: settle, time: 100, scale: 2)
        sprite.animateFrames(on: layer, at: settle, time: 100)
        XCTAssertNil(layer.animation(forKey: "motion"))
        XCTAssertNotNil(layer.animation(forKey: "frames"))
    }

    func testPauseWakeAndReduceMotion() throws {
        let wakeCenter = NotificationCenter()
        let view = HeaderSpriteView(notificationCenter: wakeCenter)
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.contentView = view
        let layer = try XCTUnwrap(view.layer?.sublayers?.first)
        XCTAssertNil(view.hitTest(CGPoint(x: 16, y: 16)))
        XCTAssertEqual(layer.minificationFilter, .nearest)
        XCTAssertEqual(layer.magnificationFilter, .nearest)
        func update(paused: Bool = false, reduced: Bool = false) {
            view.configure(HeaderSprite(state: .init(task: .working), seed: "test", start: now, repeats: true,
                                        primary: true, idleSince: nil, reduceMotion: reduced, paused: paused))
        }
        update()
        XCTAssertNotNil(layer.animation(forKey: "frames"))
        update(paused: true)
        XCTAssertTrue(layer.animationKeys()?.isEmpty ?? true)
        wakeCenter.post(name: .mochiDidWake, object: nil)
        XCTAssertTrue(layer.animationKeys()?.isEmpty ?? true)
        update()
        XCTAssertNotNil(layer.animation(forKey: "frames"))
        layer.removeAllAnimations()
        wakeCenter.post(name: .mochiDidWake, object: nil)
        XCTAssertNotNil(layer.animation(forKey: "frames"))
        update(reduced: true)
        XCTAssertTrue(layer.animationKeys()?.isEmpty ?? true)
        XCTAssertEqual(layer.contentsRect.minX, 0)
        XCTAssertEqual(layer.position, CGPoint(x: 16, y: 16))
        view.stop()
    }

    func testMascotStillTakesClicksForItsSession() throws {
        let host = NSHostingView(rootView: SessionSpriteView(state: .init(task: .working), isPrimarySprite: true)
            .contextMenu { Button("Timer") {} })
        host.frame = NSRect(x: 0, y: 0, width: 32, height: 32)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.alphaValue = 0.01
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: CGPoint(x: 16, y: 16), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertEqual(host.menu(for: click)?.items.map(\.title), ["Timer"])
    }

    func testStateChangedWhilePausedIsDrawnStandingStill() throws {
        let view = HeaderSpriteView(notificationCenter: NotificationCenter())
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.alphaValue = 0.01
        window.contentView = view
        let layer = try XCTUnwrap(view.layer?.sublayers?.first)
        func show(_ state: MochiState, paused: Bool) {
            view.configure(HeaderSprite(state: state, seed: "test", start: now, repeats: true, primary: true,
                                        idleSince: nil, reduceMotion: false, paused: paused))
        }
        show(.init(task: .working), paused: false)
        XCTAssertTrue(view.accessibilityLabel()?.hasPrefix("claude_working_neutral") ?? false)
        let happy = MochiState(task: .idle, emotion: .happy)
        show(happy, paused: true)
        XCTAssertTrue(layer.animationKeys()?.isEmpty ?? true)
        XCTAssertEqual(layer.contentsRect.width, 1 / Double(happy.columns), accuracy: 1e-10)
        XCTAssertEqual(view.accessibilityLabel(), happy.spriteSheetName)
        XCTAssertEqual(view.accessibilityRole(), .image)
        view.stop()
    }
}
