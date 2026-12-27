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

    @Published private(set) var items: [Item] = [] {
        didSet { pruneSelection() }
    }
    @Published var selection = ShelfSelection()
    @Published private(set) var isDragActive = false
    @Published private(set) var hoveredZone: DropZone?
    /// How many files the current drag carries, for the "Release to AirDrop · 2 files" label.
    @Published private(set) var dragItemCount = 0

    /// Files whose drive isn't connected. They stay on the shelf but can't be used until it is.
    @Published private(set) var unavailableItemIDs: Set<UUID> = []

    var availableItems: [Item] { items.filter(isAvailable) }

    /// Fires when `clear()` empties the shelf (distinct from removing items one by one).
    let didClear = PassthroughSubject<Void, Never>()
    /// Returns true for items that must not be dropped when the shelf trims to `maxItems`.
    var isProtected: (UUID) -> Bool = { _ in false }

    private let storeURL: URL?
    private let isVolumeMounted: (_ volumePath: String) -> Bool
    private var mountObservers: Set<AnyCancellable> = []

    init(
        storeURL: URL? = FileShelfStore.defaultStoreURL,
        isVolumeMounted: @escaping (_ volumePath: String) -> Bool = FileShelfStore.isVolumeMounted,
        workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.storeURL = storeURL
        self.isVolumeMounted = isVolumeMounted
        load()
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            workspaceNotifications.publisher(for: name)
                .sink { [weak self] _ in self?.refreshAvailability() }
                .store(in: &mountObservers)
        }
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

    // MARK: Drives

    func isAvailable(_ item: Item) -> Bool {
        !unavailableItemIDs.contains(item.id)
    }

    /// `/Volumes/<name>` for a path on another drive, nil for the startup disk.
    nonisolated static func externalVolumePath(of path: String) -> String? {
        let components = URL(fileURLWithPath: path).pathComponents
        guard components.count >= 3, components[1] == "Volumes" else { return nil }
        return "/Volumes/" + components[2]
    }

    nonisolated static func isVolumeMounted(_ volumePath: String) -> Bool {
        // The startup disk is a link in /Volumes, and an ejected drive can leave an empty folder behind.
        let url = URL(fileURLWithPath: volumePath, isDirectory: true).resolvingSymlinksInPath()
        guard let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume else { return false }
        return volume.standardizedFileURL.path == url.standardizedFileURL.path
    }

    private func isOnUnmountedVolume(_ path: String) -> Bool {
        Self.externalVolumePath(of: path).map { !isVolumeMounted($0) } ?? false
    }

    private func refreshAvailability() {
        let unavailable = Set(items.filter { isOnUnmountedVolume($0.path) }.map(\.id))
        if unavailableItemIDs != unavailable { unavailableItemIDs = unavailable }
    }

    // MARK: Items

    func add(_ urls: [URL]) {
        insert(urls.prefix(Self.maxItems).map { Item(id: UUID(), path: $0.standardizedFileURL.path) })
    }

    /// Adds converted files. All of them are kept, and a file already on the shelf stays the same item,
    /// so a conversion of it that is already running carries on.
    func addResults(_ urls: [URL]) {
        insert(urls.map { url in
            let path = url.standardizedFileURL.path
            return items.first { $0.path == path } ?? Item(id: UUID(), path: path)
        })
    }

    private func insert(_ newItems: [Item]) {
        let paths = Set(newItems.map(\.path))
        var updated = newItems + items.filter { !paths.contains($0.path) }
        // Drop the oldest first. Protected files stay, even if the shelf then holds more than maxItems.
        var index = updated.count - 1
        while updated.count > Self.maxItems && index >= newItems.count {
            if !isProtected(updated[index].id) {
                updated.remove(at: index)
            }
            index -= 1
        }
        items = updated
        refreshAvailability()
        save()
    }

    func remove(_ item: Item) {
        remove(ids: [item.id])
    }

    func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        save()
    }

    private func pruneSelection() {
        var next = selection
        next.prune(to: items.map(\.id))
        if next != selection { selection = next }
    }

    func clear() {
        didClear.send()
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
        guard isAvailable(item) else { return NSSound.beep() }
        NSWorkspace.shared.open(item.url)
    }

    func revealInFinder(_ item: Item) {
        guard isAvailable(item) else { return NSSound.beep() }
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    // MARK: Persistence

    private func load() {
        guard let storeURL, let data = try? Data(contentsOf: storeURL),
              let saved = try? JSONDecoder().decode([Item].self, from: data) else { return }
        // Drop anything that was moved or deleted since, but not files on a drive that isn't connected:
        // the next change saves this list, and they would be gone for good.
        items = saved.filter { isOnUnmountedVolume($0.path) || FileManager.default.fileExists(atPath: $0.path) }
        refreshAvailability()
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
