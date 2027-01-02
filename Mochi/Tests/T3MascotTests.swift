import AppKit
import XCTest
@testable import Mochi

@MainActor
final class T3MascotTests: XCTestCase {
    private let pi = AgentProvider.t3(driver: "pi")
    private let kiro = AgentProvider.t3(driver: "kiro")

    func testEachProviderGetsItsMascotColorAndLogo() {
        XCTAssertEqual(AgentProvider.grok.spriteFamily, .grok)
        XCTAssertNil(AgentProvider.grok.robotDriver)
        XCTAssertEqual(pi.spriteFamily, .terminal)
        XCTAssertEqual(pi.robotDriver, "pi")
        XCTAssertNil(AgentProvider.codex.robotDriver)

        XCTAssertEqual(AgentProvider.grok.logo, .grok)
        XCTAssertEqual(pi.logo, .letter(name: "Pi"))
        XCTAssertEqual(UsagePool(driver: "cursor", accounts: []).logo, .grok)
        XCTAssertEqual(UsagePool(driver: "codex", accounts: []).logo, .codex)
        XCTAssertNotNil(NSImage(named: "GrokBuildLogo"))

        XCTAssertEqual(ProviderTint(driver: "cursor"), ProviderTint(230, 232, 238))
        XCTAssertEqual(Set(["opencode", "kiro", "pi", "muse"].map(ProviderTint.init(driver:))).count, 4)
        XCTAssertEqual(ProviderTint(driver: "something-new"), ProviderTint(driver: "something-new"))
    }

    func testTheyHaveNoPetChoicesAndKeepTheirMascot() {
        let library = CodexPetLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        for provider in [AgentProvider.grok, pi] {
            XCTAssertTrue(BuiltInCodexPet.choices(for: provider).isEmpty)
            XCTAssertNil(provider.spriteFamily.petProvider)
            let state = MochiState(task: .idle, provider: provider)
            XCTAssertEqual(library.state(state, selection: "", legacy: .rocky), state)
        }
        let buddy = library.state(MochiState(task: .idle, provider: .codex), selection: "builtin:terminal", legacy: .terminal)
        XCTAssertEqual(buddy.spriteFamily, .terminal)
        XCTAssertNil(buddy.robotDriver)
    }

    func testGrokHasEverySheetCodexHas() throws {
        for task in MochiTask.allCases {
            for emotion in MochiEmotion.allCases {
                for suffix in ["", "_flipped"] {
                    let name = "\(task.rawValue)_\(emotion.rawValue)\(suffix)"
                    guard let codex = NSImage(named: "codex_\(name)") else { continue }
                    XCTAssertEqual(try XCTUnwrap(NSImage(named: "grok_\(name)"), name).size, codex.size, name)
                }
            }
        }
    }

    func testRobotIsRecoloredPerDriverAndTheOriginalStaysBlue() throws {
        let name = "terminal_idle_neutral"
        let before = try colors(XCTUnwrap(NSImage(named: name)))
        let piSheet = try XCTUnwrap(RobotSpriteSheet.image(name, driver: "pi"))
        let kiroSheet = try XCTUnwrap(RobotSpriteSheet.image(name, driver: "kiro"))

        XCTAssertNil(RobotSpriteSheet.image(name, driver: nil))
        XCTAssertTrue(RobotSpriteSheet.image(name, driver: "pi") === piSheet)
        XCTAssertEqual(piSheet.size, NSImage(named: name)?.size)

        let shell = ProviderTint(72, 111, 225)
        XCTAssertTrue(before.contains { $0.isClose(to: shell) })
        for (driver, sheet) in [("pi", piSheet), ("kiro", kiroSheet)] {
            let after = try colors(sheet)
            XCTAssertFalse(after.contains { $0.isClose(to: shell) })
            let expected = ProviderTint(driver: driver).mixed(with: ProviderTint(20, 20, 30), by: 0.12)
            XCTAssertTrue(after.contains { $0.isClose(to: expected) })
        }
        XCTAssertNotEqual(try colors(piSheet), try colors(kiroSheet))
        XCTAssertEqual(try colors(XCTUnwrap(NSImage(named: name))), before)
    }

    private func colors(_ image: NSImage) throws -> Set<ProviderTint> {
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: pixels.width * 4,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return Set(stride(from: 0, to: pixels.width * pixels.height * 4, by: 4).filter { bytes[$0 + 3] == 255 }.map {
            ProviderTint(Int(bytes[$0]), Int(bytes[$0 + 1]), Int(bytes[$0 + 2]))
        })
    }
}
