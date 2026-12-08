import XCTest
import AppKit
@testable import Mochi

@MainActor final class CodexPetLibraryTests: XCTestCase {
    private func fixture(version: Int = 2) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-pet-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let height = version == 2 ? 2288 : 1872
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1536, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("sheet.png"))
        let manifest = CodexPetManifest(id: "source-id", displayName: "Test Pet", description: "Test", spriteVersionNumber: version, spritesheetPath: "sheet.png")
        try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("pet.json"))
        return folder
    }

    func testImportCopiesDeduplicatesAndSurvivesReload() throws {
        let source = try fixture()
        defer { try? FileManager.default.removeItem(at: source) }
        let storage = source.appendingPathComponent("library")
        let library = CodexPetLibrary(directory: storage)
        let before = try Data(contentsOf: source.appendingPathComponent("pet.json"))
        let pet = try library.importPet(from: source)
        XCTAssertNotEqual(pet.id, "source-id")
        XCTAssertEqual(try library.importPet(from: source).id, pet.id)
        XCTAssertEqual(library.pets.count, 1)
        XCTAssertEqual(CodexPetLibrary(directory: storage).pets.first?.id, pet.id)
        XCTAssertEqual(before, try Data(contentsOf: source.appendingPathComponent("pet.json")))
        XCTAssertNotNil(library.animation(selection: pet.selectionID, task: .working))
    }

    func testRejectsTraversalFutureVersionAndWrongDimensions() throws {
        let source = try fixture()
        defer { try? FileManager.default.removeItem(at: source) }
        var manifest = try CodexPetLibrary.package(at: source).0
        manifest.spritesheetPath = "../outside.png"
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("pet.json"))
        XCTAssertThrowsError(try CodexPetLibrary.package(at: source))
        manifest.spritesheetPath = "sheet.png"
        manifest.spriteVersionNumber = 99
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("pet.json"))
        XCTAssertThrowsError(try CodexPetLibrary.package(at: source))
        manifest.spriteVersionNumber = 1
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("pet.json"))
        XCTAssertThrowsError(try CodexPetLibrary.package(at: source), "A v2 image must not be interpreted as a v1 atlas")
    }

    func testVersionOneAndLegacySelectionFallback() throws {
        let source = try fixture(version: 1)
        defer { try? FileManager.default.removeItem(at: source) }
        XCTAssertEqual(try CodexPetLibrary.package(at: source).0.rows, 9)
        let library = CodexPetLibrary(directory: source.appendingPathComponent("library"))
        XCTAssertEqual(library.selectedID("", legacy: .rocky), "builtin:rocky")
        XCTAssertEqual(library.selectedID("imported:missing", legacy: .terminal), "builtin:terminal")
        let claude = MochiState(task: .working, spriteFamily: .claude)
        XCTAssertEqual(library.state(claude, selection: "builtin:orbit", legacy: .terminal), claude)
    }

    func testRejectsSpriteSymlinkOutsidePackage() throws {
        let source = try fixture()
        let external = try fixture()
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: external) }
        var manifest = try CodexPetLibrary.package(at: source).0
        manifest.spritesheetPath = "linked.png"
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("linked.png"), withDestinationURL: external.appendingPathComponent("sheet.png"))
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("pet.json"))
        XCTAssertThrowsError(try CodexPetLibrary.package(at: source))
    }

    func testStateMappingTimingAndNonRepeatingGreeting() {
        XCTAssertEqual(CodexPetAnimation.layout(task: .working).row, 7)
        XCTAssertEqual(CodexPetAnimation.layout(task: .waiting).row, 6)
        XCTAssertEqual(CodexPetAnimation.layout(task: .compacting).row, 8)
        XCTAssertEqual(CodexPetAnimation.layout(task: .sleeping).durations.count, 1)
        let layout = CodexPetAnimation.layout(task: .waving)
        let animation = CodexPetAnimation(image: NSImage(), rows: 11, row: layout.row, durations: layout.durations)
        XCTAssertEqual(animation.frame(elapsed: 0, repeats: true), 0)
        XCTAssertEqual(animation.frame(elapsed: 0.15, repeats: true), 1)
        XCTAssertEqual(animation.frame(elapsed: 10, repeats: false), 3)
        XCTAssertEqual(animation.frame(elapsed: .infinity, repeats: true), 0)
    }

    func testBuiltInsStayWithTheirProviderAndSelectionsAreIndependent() {
        XCTAssertEqual(BuiltInCodexPet.choices(for: .codex), [.terminal, .rocky])
        XCTAssertEqual(BuiltInCodexPet.choices(for: .claude), [.clawd, .ember])
        XCTAssertEqual(BuiltInCodexPet.choices(for: .gemini), [.orbit, .spark])
        XCTAssertNotEqual(CodexPetLibrary.selectionKey(for: .claude), CodexPetLibrary.selectionKey(for: .codex))
        let library = CodexPetLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        XCTAssertEqual(library.selectedID("builtin:orbit", legacy: .terminal, provider: .codex), "builtin:terminal")
        XCTAssertEqual(library.selectedID("builtin:terminal", legacy: .terminal, provider: .claude), "builtin:clawd")
        XCTAssertEqual(library.selectedID("builtin:spark", legacy: .terminal, provider: .gemini), "builtin:spark")
    }
}
