import Foundation
import AppKit
@main struct Check {
    @MainActor static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-pet-check-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        guard CommandLine.arguments.count == 2 else { fatalError("Pass a Codex pet folder to check") }
        let original = URL(fileURLWithPath: CommandLine.arguments[1])
        let before = try Data(contentsOf: original.appendingPathComponent("pet.json"))
        let suite = "mochi-pet-check-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = CodexPetLibrary(directory: root.appendingPathComponent("library"), defaults: defaults)
        let pet = try library.importPet(from: original)
        precondition(!pet.name.isEmpty)
        let duplicate = try library.importPet(from: original)
        precondition(duplicate.id == pet.id)
        precondition(library.pets.count == 1)
        let after = try Data(contentsOf: original.appendingPathComponent("pet.json"))
        precondition(after == before)
        precondition(CodexPetLibrary(directory: library.directory).pets.count == 1)
        for task in [MochiTask.idle, .working, .waiting, .sleeping, .waving, .compacting] {
            let animation = library.animation(selection: pet.selectionID, task: task)!
            precondition(animation.rows == pet.manifest.rows)
            for time in [0.0, 0.15, 0.5, 1, 10, 10_000] {
                precondition(animation.durations.indices.contains(animation.frame(elapsed: time, repeats: true)))
            }
        }
        precondition(library.selectedID("imported:missing", legacy: .rocky) == "builtin:rocky")
        precondition(BuiltInCodexPet.choices(for: .codex) == [.terminal, .rocky])
        precondition(BuiltInCodexPet.choices(for: .claude) == [.clawd, .ember])
        precondition(BuiltInCodexPet.choices(for: .gemini) == [.orbit, .spark])
        precondition(library.selectedID("builtin:orbit", legacy: .terminal, provider: .codex) == "builtin:terminal")
        precondition(library.selectedID("builtin:spark", legacy: .terminal, provider: .gemini) == "builtin:spark")
        for provider in AgentProvider.allCases {
            precondition(library.selectedID(pet.selectionID, legacy: .terminal, provider: provider) == pet.selectionID)
        }
        let target = root.appendingPathComponent("malformed")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var manifest = pet.manifest
        manifest.spritesheetPath = "../outside.webp"
        try JSONEncoder().encode(manifest).write(to: target.appendingPathComponent("pet.json"))
        do { _ = try CodexPetLibrary.package(at: target); fatalError("Accepted traversal") } catch {}
        manifest.spritesheetPath = "sheet.webp"
        manifest.spriteVersionNumber = 99
        try JSONEncoder().encode(manifest).write(to: target.appendingPathComponent("pet.json"))
        do { _ = try CodexPetLibrary.package(at: target); fatalError("Accepted future version") } catch {}
        let v1 = root.appendingPathComponent("v1")
        try FileManager.default.createDirectory(at: v1, withIntermediateDirectories: true)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1536, pixelsHigh: 1872, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try bitmap.representation(using: .png, properties: [:])!.write(to: v1.appendingPathComponent("sheet.png"))
        manifest.spriteVersionNumber = 1
        manifest.spritesheetPath = "sheet.png"
        try JSONEncoder().encode(manifest).write(to: v1.appendingPathComponent("pet.json"))
        let older = try CodexPetLibrary.package(at: v1)
        precondition(older.0.rows == 9)
        manifest.spriteVersionNumber = 2
        try JSONEncoder().encode(manifest).write(to: v1.appendingPathComponent("pet.json"))
        do { _ = try CodexPetLibrary.package(at: v1); fatalError("Accepted mismatched dimensions") } catch {}
        manifest.spriteVersionNumber = 1
        manifest.spritesheetPath = "linked.png"
        try FileManager.default.createSymbolicLink(at: v1.appendingPathComponent("linked.png"), withDestinationURL: original.appendingPathComponent("spritesheet.webp"))
        try JSONEncoder().encode(manifest).write(to: v1.appendingPathComponent("pet.json"))
        do { _ = try CodexPetLibrary.package(at: v1); fatalError("Accepted outside symlink") } catch {}
        for provider in AgentProvider.allCases { defaults.set(pet.selectionID, forKey: CodexPetLibrary.selectionKey(for: provider)) }
        try library.remove(pet)
        precondition(library.pets.isEmpty, "Remove did not remove the imported copy")
        precondition(defaults.string(forKey: CodexPetLibrary.selectionKey) == nil)
        for provider in AgentProvider.allCases { precondition(defaults.string(forKey: CodexPetLibrary.selectionKey(for: provider)) == nil) }
        precondition(FileManager.default.fileExists(atPath: original.appendingPathComponent("pet.json").path))
        print("Import, original preservation, deduplication, reload, state mapping, timing, fallback, v1/v2 dimensions, invalid paths, and Trash removal passed")
    }
}
