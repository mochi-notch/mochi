import AppKit
import ImageIO
import CryptoKit

@MainActor @Observable
final class CodexPetLibrary {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    static let shared = CodexPetLibrary()
    static let selectionKey = "codexPetSelection"
    static func selectionKey(for provider: AgentProvider) -> String {
        switch provider {
        case .codex: selectionKey
        case .claude: "claudePetSelection"
        case .gemini: "geminiPetSelection"
        case .t3: "\(provider.rawValue)PetSelection"
        }
    }
    private(set) var pets: [ImportedCodexPet] = []
    private(set) var loadWarning: String?
    let directory: URL
    private let images = NSCache<NSString, NSImage>()
    private let defaults: UserDefaults

    init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        self.directory = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Mochi/Pets", isDirectory: true)
        self.defaults = defaults
        images.totalCostLimit = 32 * 1024 * 1024
        images.countLimit = 64
        reload()
    }

    enum ImportError: LocalizedError {
        case invalid(String)
        var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
    }

    static func package(at folder: URL) throws -> (CodexPetManifest, Data) {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let manifestURL = root.appendingPathComponent("pet.json").resolvingSymlinksInPath()
        guard manifestURL.path.hasPrefix(root.path + "/"),
              let size = try manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 64 * 1024 else {
            throw ImportError.invalid("Choose a pet folder containing a small pet.json manifest and its sprite sheet.")
        }
        let manifest: CodexPetManifest
        do { manifest = try JSONDecoder().decode(CodexPetManifest.self, from: Data(contentsOf: manifestURL)) }
        catch { throw ImportError.invalid("The pet.json manifest is missing required fields or is not valid JSON.") }
        guard [1, 2].contains(manifest.version) else { throw ImportError.invalid("This pet version is not supported yet. Mochi supports Codex pet versions 1 and 2.") }
        guard !manifest.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              manifest.displayName.count <= 80, (manifest.description?.count ?? 0) <= 1000 else {
            throw ImportError.invalid("The pet needs a name of 1–80 characters and a description under 1,000 characters.")
        }
        let path = manifest.spritesheetPath
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"),
              !path.split(separator: "/").contains("..") else { throw ImportError.invalid("The sprite sheet must be inside the pet folder.") }
        let sheet = root.appendingPathComponent(path).resolvingSymlinksInPath()
        guard sheet.path.hasPrefix(root.path + "/"),
              let bytes = try sheet.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 32 * 1024 * 1024 else {
            throw ImportError.invalid("The sprite sheet must be inside the pet folder and smaller than 32 MB.")
        }
        let data = try Data(contentsOf: sheet)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, ["public.png", "org.webmproject.webp"].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == 1536,
              properties[kCGImagePropertyPixelHeight] as? Int == manifest.rows * 208,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            throw ImportError.invalid("Expected a transparent PNG or WebP sprite sheet, 1536 × \(manifest.rows * 208) pixels, for pet version \(manifest.version).")
        }
        return (manifest, data)
    }

    func reload() {
        images.removeAllObjects()
        var invalidCount = 0
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey], options: .skipsHiddenFiles)) ?? []
        pets = folders.compactMap { folder in
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                  (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
            guard let (manifest, _) = try? Self.package(at: folder) else { invalidCount += 1; return nil }
            return ImportedCodexPet(id: folder.lastPathComponent, name: manifest.displayName, description: manifest.description ?? "", folder: folder, manifest: manifest)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        loadWarning = invalidCount > 0 ? "Some imported pets could not be loaded. Your built-in pets are still available." : nil
    }

    @discardableResult func importPet(from folder: URL) throws -> ImportedCodexPet {
        let (source, data) = try Self.package(at: folder)
        // Re-importing an unchanged package selects its existing copy instead of creating duplicates.
        let fingerprint = SHA256.hash(data: data)
        if let existing = pets.first(where: { pet in
            guard pet.name == source.displayName, pet.manifest.version == source.version,
                  let bytes = try? Data(contentsOf: pet.folder.appendingPathComponent(pet.manifest.spritesheetPath)) else { return false }
            return SHA256.hash(data: bytes) == fingerprint
        }) { return existing }
        let id = UUID().uuidString
        let destination = directory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        do {
            // Internal copies use a fixed filename; no source-supplied path or id is used for writes.
            var manifest = source
            manifest.id = id
            manifest.spritesheetPath = "spritesheet"
            try data.write(to: destination.appendingPathComponent("spritesheet"), options: .atomic)
            try JSONEncoder().encode(manifest).write(to: destination.appendingPathComponent("pet.json"), options: .atomic)
            reload()
            guard let imported = pets.first(where: { $0.id == id }) else { throw ImportError.invalid("Mochi could not load the imported pet.") }
            return imported
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    func remove(_ pet: ImportedCodexPet) throws {
        guard pets.contains(where: { $0.id == pet.id }), UUID(uuidString: pet.id) != nil,
              pet.folder.standardizedFileURL == directory.appendingPathComponent(pet.id).standardizedFileURL else { return }
        try FileManager.default.trashItem(at: pet.folder, resultingItemURL: nil)
        for provider in AgentProvider.allCases {
            let key = Self.selectionKey(for: provider)
            if defaults.string(forKey: key) == pet.selectionID { defaults.removeObject(forKey: key) }
        }
        reload()
    }

    func selectedID(_ saved: String, legacy: CodexMascot, provider: AgentProvider = .codex) -> String {
        if BuiltInCodexPet.choices(for: provider).contains(where: { $0.selectionID == saved }) || pets.contains(where: { $0.selectionID == saved }) { return saved }
        switch provider {
        case .codex: return legacy == .rocky ? BuiltInCodexPet.rocky.selectionID : BuiltInCodexPet.terminal.selectionID
        case .claude: return BuiltInCodexPet.clawd.selectionID
        case .gemini: return BuiltInCodexPet.orbit.selectionID
        case .t3: return ""
        }
    }

    func state(_ original: MochiState, selection: String, legacy: CodexMascot) -> MochiState {
        guard let provider = original.spriteFamily.petProvider else { return original }
        let id = selectedID(selection, legacy: legacy, provider: provider)
        var result = original
        result.spriteFamily = BuiltInCodexPet.allCases.first(where: { $0.selectionID == id })?.family ?? original.spriteFamily
        return result
    }

    func emblem(selection: String, provider: AgentProvider?) -> BuiltInCodexPet? {
        guard let provider else { return nil }
        return BuiltInCodexPet.choices(for: provider).first { $0.selectionID == selection && $0.isEmblem }
    }

    func animation(selection: String, task: MochiTask) -> CodexPetAnimation? {
        guard let pet = pets.first(where: { $0.selectionID == selection }) else { return nil }
        let image: NSImage
        if let cached = images.object(forKey: pet.id as NSString) { image = cached }
        else {
            guard let data = try? Data(contentsOf: pet.folder.appendingPathComponent(pet.manifest.spritesheetPath)),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            images.setObject(image, forKey: pet.id as NSString, cost: cgImage.width * cgImage.height * 4)
        }
        let layout = CodexPetAnimation.layout(task: task)
        return CodexPetAnimation(image: image, rows: pet.manifest.rows, row: layout.row, durations: layout.durations)
    }

    static var codexDirectory: URL {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return home.appendingPathComponent("pets", isDirectory: true)
    }
}
