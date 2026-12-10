import AppKit
import Combine
import os

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "FileShelfStore")

extension Notification.Name {
    /// A file drag reached the notch: open the panel on the Files tab.
    static let mochiFileDragEntered = Notification.Name("mochiFileDragEntered")
}

/// Files dropped on the notch. Only their locations are remembered (nothing is copied),
/// saved to a small JSON file in Application Support so the shelf survives relaunches.
@MainActor
final class FileShelfStore: ObservableObject {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    static let shared = FileShelfStore()

    enum DropZone: Equatable {
        case shelf
        case airDrop
    }

    struct Item: Identifiable, Codable, Equatable {
        let id: UUID
        let path: String
        var url: URL { URL(fileURLWithPath: path) }
        var name: String { url.lastPathComponent }
    }

    static let maxItems = 40

    @Published private(set) var items: [Item] = []
    @Published private(set) var isDragActive = false
    @Published private(set) var hoveredZone: DropZone?
    /// How many files the current drag carries, for the "Release to AirDrop · 2 files" label.
    @Published private(set) var dragItemCount = 0

    private let storeURL: URL?

    init(storeURL: URL? = FileShelfStore.defaultStoreURL) {
        self.storeURL = storeURL
        load()
    }

    nonisolated static var defaultStoreURL: URL? {
        guard NSClassFromString("XCTestCase") == nil else { return nil }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(AppPaths.supportRelativePath + "/shelf.json")
    }

    // MARK: Dragging

    func setDragActive(_ active: Bool, itemCount: Int = 0) {
        if isDragActive != active { isDragActive = active }
        if active {
            dragItemCount = itemCount
        } else {
            hoveredZone = nil
            dragItemCount = 0
        }
    }

    func setHoveredZone(_ zone: DropZone?) {
        if hoveredZone != zone { hoveredZone = zone }
    }

    func handleDrop(_ urls: [URL], zone: DropZone) {
        setDragActive(false)
        guard !urls.isEmpty else { return }
        switch zone {
        case .shelf: add(urls)
        case .airDrop: airDrop(urls)
        }
    }

    // MARK: Items

    func add(_ urls: [URL]) {
        let paths = urls.map { $0.standardizedFileURL.path }
        var updated = items.filter { !paths.contains($0.path) }
        updated.insert(contentsOf: paths.map { Item(id: UUID(), path: $0) }, at: 0)
        items = Array(updated.prefix(Self.maxItems))
        save()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func clear() {
        items = []
        save()
    }

    func airDrop(_ urls: [URL]) {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            logger.warning("AirDrop is not available")
            NSSound.beep()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
    }

    func open(_ item: Item) {
        NSWorkspace.shared.open(item.url)
    }

    func revealInFinder(_ item: Item) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    // MARK: Persistence

    private func load() {
        guard let storeURL, let data = try? Data(contentsOf: storeURL),
              let saved = try? JSONDecoder().decode([Item].self, from: data) else { return }
        // Drop anything that was moved or deleted since.
        items = saved.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func save() {
        guard let storeURL else { return }
        do {
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: storeURL, options: .atomic)
        } catch {
            logger.error("Could not save the shelf: \(error.localizedDescription, privacy: .public)")
        }
    }
}
