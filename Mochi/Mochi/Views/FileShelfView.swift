import SwiftUI
import UniformTypeIdentifiers

/// Files tab. With an empty shelf it's just the two drop targets; the shelf only appears
/// once something is on it. The drop itself is received by NotchHitTestView, which also
/// tells the store which target the pointer is over so it can light up.
struct FileShelfView: View {
    @ObservedObject var store: FileShelfStore = .shared
    @ObservedObject var queue: ShelfConversionQueue = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let topPadding: CGFloat = 6
    nonisolated static let bottomPadding: CGFloat = 12
    nonisolated static let emptyTargetHeight: CGFloat = 72
    nonisolated static let slimTargetHeight: CGFloat = 44
    nonisolated static let shelfHeaderHeight: CGFloat = 16
    nonisolated static let tileHeight: CGFloat = 66
    nonisolated static let tileSpacing: CGFloat = 8
    nonisolated static let columns = 4
    nonisolated static let maxVisibleRows = 2
    nonisolated static let sectionSpacing: CGFloat = 12

    nonisolated static func targetHeight(hasItems: Bool) -> CGFloat {
        hasItems ? slimTargetHeight : emptyTargetHeight
    }

    /// Distance from the top of the tab content to the bottom of the drop targets.
    nonisolated static func dropZoneBottom(hasItems: Bool) -> CGFloat {
        topPadding + targetHeight(hasItems: hasItems)
    }

    /// Height of the tab below the camera row: about 90 pt empty, growing to two rows of files.
    nonisolated static func height(itemCount: Int) -> CGFloat {
        var height = topPadding + targetHeight(hasItems: itemCount > 0)
        if itemCount > 0 {
            let rows = min(maxVisibleRows, (itemCount + columns - 1) / columns)
            height += sectionSpacing + shelfHeaderHeight + 10
            height += CGFloat(rows) * tileHeight + CGFloat(rows - 1) * tileSpacing
        }
        return height + bottomPadding
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Self.tileSpacing), count: Self.columns)
    }

    private var selectedItemsInOrder: [FileShelfStore.Item] {
        store.items.filter { store.selection.ids.contains($0.id) }
    }

    private var selectedAvailableItems: [FileShelfStore.Item] {
        selectedItemsInOrder.filter { store.isAvailable($0) }
    }

    var body: some View {
        let hasItems = !store.items.isEmpty
        let blockedIDs = store.unavailableItemIDs.union(queue.progress.keys)
        let headerMode = ShelfHeader.mode(
            items: store.items,
            selection: store.selection,
            blockedIDs: blockedIDs,
            failureCount: queue.failures.count
        )
        let isHeaderChoosing: Bool = {
            if case .choosing = headerMode { return true }
            return false
        }()
        let staleFormatChoice = store.selection.isChoosingFormat && !isHeaderChoosing

        VStack(alignment: .leading, spacing: Self.sectionSpacing) {
            HStack(spacing: 10) {
                dropTarget(.shelf, hasItems: hasItems)
                dropTarget(.airDrop, hasItems: hasItems)
            }
            .frame(height: Self.targetHeight(hasItems: hasItems))

            if hasItems {
                VStack(alignment: .leading, spacing: 10) {
                    ShelfHeader(
                        mode: headerMode,
                        canAirDropAll: !store.availableItems.isEmpty,
                        canAirDropSelected: !selectedAvailableItems.isEmpty,
                        onAirDropAll: { store.airDrop(store.availableItems.map(\.url)) },
                        onClear: { store.clear() },
                        onConvert: {
                            queue.dismissFailures()
                            store.selection.isChoosingFormat = true
                        },
                        onAirDropSelected: {
                            let urls = selectedAvailableItems.map(\.url)
                            if !urls.isEmpty { store.airDrop(urls) }
                        },
                        onRemoveSelected: { store.remove(ids: store.selection.ids) },
                        onSelectFormat: { format in
                            queue.start(selectedItemsInOrder, to: format)
                        },
                        onCancel: { store.selection.isChoosingFormat = false },
                        onRetryFailures: { queue.retryFailures() },
                        onDismissFailures: { queue.dismissFailures() }
                    )

                    ScrollViewReader { gridProxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVGrid(columns: gridColumns, spacing: Self.tileSpacing) {
                                ForEach(store.items) { item in
                                    ShelfTile(item: item, store: store, queue: queue)
                                        .id(item.id)
                                }
                            }
                            .background(emptySpaceTapArea)
                        }
                        .onChange(of: store.selection.cursor) { _, id in
                            if let id { gridProxy.scrollTo(id) }
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.top, Self.topPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(emptySpaceTapArea)
        .animation(reduceMotion ? nil : MochiMotion.standard, value: hasItems)
        .onReceive(NotificationCenter.default.publisher(for: .mochiPanelKeyCommand)) { notification in
            guard let command = notification.object as? PanelKeyCommand else { return }
            handleKeyCommand(command)
        }
        .onChange(of: staleFormatChoice, initial: true) { _, isStale in
            guard isStale else { return }
            store.selection.isChoosingFormat = false
        }
        .onDisappear {
            store.selection.clear()
        }
    }

    private var emptySpaceTapArea: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                queue.dismissFailures()
                store.selection.clear()
            }
    }

    /// Arrow keys move the selection, Return opens it, Space previews it, Command-A selects all.
    private func handleKeyCommand(_ command: PanelKeyCommand) {
        let items = store.items
        guard !items.isEmpty else { return }
        let order = items.map(\.id)

        func move(by step: Int) {
            queue.dismissFailures()
            store.selection.move(by: step, order: order)
            updateQuickLook()
        }

        switch command {
        case .move(.left): move(by: -1)
        case .move(.right): move(by: 1)
        case .move(.up): move(by: -Self.columns)
        case .move(.down): move(by: Self.columns)
        case .activate:
            if let id = store.selection.cursor, let item = items.first(where: { $0.id == id }) {
                store.open(item)
            }
        case .quickLook:
            let item: FileShelfStore.Item
            if let id = store.selection.cursor, let current = items.first(where: { $0.id == id }) {
                item = current
            } else {
                item = items[0]
                store.selection.click(item.id, .plain, order: order)
            }
            let previewable = store.availableItems
            ShelfQuickLook.shared.toggle(
                urls: previewable.map(\.url),
                index: previewable.firstIndex { $0.id == item.id } ?? previewable.count
            )
        case .selectAll:
            queue.dismissFailures()
            store.selection.select(order)
        case .selectTab, .toggleLyrics:
            break
        }
    }

    /// Keeps an open Quick Look panel on the cursor file.
    private func updateQuickLook() {
        let items = store.availableItems
        guard let id = store.selection.cursor, let index = items.firstIndex(where: { $0.id == id }) else { return }
        ShelfQuickLook.shared.update(urls: items.map(\.url), index: index)
    }

    @ViewBuilder
    private func dropTarget(_ zone: FileShelfStore.DropZone, hasItems: Bool) -> some View {
        let isHovered = store.hoveredZone == zone
        let tint = zone == .shelf ? MochiAccent.lavender : MochiAccent.peach
        let shape = RoundedRectangle(cornerRadius: hasItems ? 14 : 16, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: zone == .shelf ? "arrow.down.to.line" : "dot.radiowaves.left.and.right")
                .foregroundColor(tint)
                .panelIcon(size: hasItems ? 13 : 16, weight: .semibold)
            VStack(alignment: .leading, spacing: 1) {
                Text(title(for: zone, isHovered: isHovered))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .panelFont(hasItems ? .body : .headline, weight: .semibold)
                if !hasItems || isHovered {
                    Text(subtitle(for: zone, isHovered: isHovered))
                        .foregroundColor(isHovered ? MochiInk.primary : MochiInk.secondary)
                        .lineLimit(1)
                        .panelFont(.caption)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(isHovered ? tint.opacity(0.16) : MochiFill.tertiary))
        .overlay(
            shape.strokeBorder(
                isHovered ? tint.opacity(0.9) : (store.isDragActive ? MochiInk.tertiary : MochiInk.quaternary),
                style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
            )
        )
        .scaleEffect(isHovered ? 1.02 : 1)
        .animation(reduceMotion ? nil : MochiMotion.quick, value: isHovered)
    }

    private func title(for zone: FileShelfStore.DropZone, isHovered: Bool) -> String {
        switch (zone, isHovered) {
        case (.shelf, false): String(localized: "Keep on shelf")
        case (.shelf, true): String(localized: "Release to keep")
        case (.airDrop, false): String(localized: "AirDrop")
        case (.airDrop, true): String(localized: "Release to AirDrop")
        }
    }

    private func subtitle(for zone: FileShelfStore.DropZone, isHovered: Bool) -> String {
        if isHovered {
            let count = max(1, store.dragItemCount)
            return count == 1 ? String(localized: "1 file") : String(localized: "\(count) files")
        }
        return zone == .shelf ? String(localized: "Drop files or folders") : String(localized: "Drop to send nearby")
    }
}
