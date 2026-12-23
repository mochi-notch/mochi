import SwiftUI
import UniformTypeIdentifiers

/// Files tab. With an empty shelf it's just the two drop targets; the shelf only appears
/// once something is on it. The drop itself is received by NotchHitTestView, which also
/// tells the store which target the pointer is over so it can light up.
struct FileShelfView: View {
    @ObservedObject var store: FileShelfStore = .shared
    @State private var selectedItemId: UUID?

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

    var body: some View {
        let hasItems = !store.items.isEmpty
        VStack(alignment: .leading, spacing: Self.sectionSpacing) {
            HStack(spacing: 10) {
                dropTarget(.shelf, hasItems: hasItems)
                dropTarget(.airDrop, hasItems: hasItems)
            }
            .frame(height: Self.targetHeight(hasItems: hasItems))

            if hasItems {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(String(localized: "Shelf · \(store.items.count)"))
                            .textCase(.uppercase)
                            .tracking(1)
                            .foregroundColor(MochiInk.secondary)
                            .panelFont(.caption, weight: .semibold)
                        Spacer()
                        textButton(String(localized: "AirDrop all"), emphasized: true) {
                            store.airDrop(store.availableItems.map(\.url))
                        }
                        .disabled(store.availableItems.isEmpty)
                        textButton(String(localized: "Clear"), emphasized: false) { store.clear() }
                    }
                    .frame(height: Self.shelfHeaderHeight)

                    ScrollViewReader { gridProxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVGrid(columns: gridColumns, spacing: Self.tileSpacing) {
                            ForEach(store.items) { item in
                                ShelfTile(
                                    item: item,
                                    store: store,
                                    isSelected: selectedItemId == item.id,
                                    onSelect: { selectedItemId = item.id }
                                )
                                .id(item.id)
                            }
                        }
                    }
                    .onChange(of: selectedItemId) { _, id in
                        if let id { gridProxy.scrollTo(id) }
                    }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.top, Self.topPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(MochiMotion.standard, value: hasItems)
        .onReceive(NotificationCenter.default.publisher(for: .mochiPanelKeyCommand)) { notification in
            guard let command = notification.object as? PanelKeyCommand else { return }
            handleKeyCommand(command)
        }
        .onChange(of: store.items) { _, items in
            if let selectedItemId, !items.contains(where: { $0.id == selectedItemId }) {
                self.selectedItemId = nil
            }
        }
    }

    /// Arrow keys move the selection, Return opens it, Space previews it.
    private func handleKeyCommand(_ command: PanelKeyCommand) {
        let items = store.items
        guard !items.isEmpty else { return }
        let current = selectedItemId.flatMap { id in items.firstIndex { $0.id == id } }

        func move(by step: Int) {
            guard let current else { selectedItemId = items[0].id; return }
            selectedItemId = items[min(max(current + step, 0), items.count - 1)].id
            updateQuickLook()
        }

        switch command {
        case .move(.left): move(by: -1)
        case .move(.right): move(by: 1)
        case .move(.up): move(by: -Self.columns)
        case .move(.down): move(by: Self.columns)
        case .activate:
            if let current { store.open(items[current]) }
        case .quickLook:
            let item = items[current ?? 0]
            selectedItemId = item.id
            let previewable = store.availableItems
            ShelfQuickLook.shared.toggle(
                urls: previewable.map(\.url),
                index: previewable.firstIndex { $0.id == item.id } ?? previewable.count
            )
        case .selectTab, .toggleLyrics:
            break
        }
    }

    /// Keeps an open Quick Look panel on the selected file.
    private func updateQuickLook() {
        let items = store.availableItems
        guard let id = selectedItemId, let index = items.firstIndex(where: { $0.id == id }) else { return }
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
        .animation(MochiMotion.quick, value: isHovered)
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

    private func textButton(_ title: String, emphasized: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .foregroundColor(emphasized ? MochiInk.primary : MochiInk.secondary)
                .panelFont(.footnote, weight: .semibold)
                .padding(.horizontal, 6)
                .frame(height: Self.shelfHeaderHeight + 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A file on the shelf: just its icon and name on the glass, lit up on hover.
private struct ShelfTile: View {
    let item: FileShelfStore.Item
    @ObservedObject var store: FileShelfStore
    var isSelected = false
    var onSelect: () -> Void = {}
    @State private var isHovered = false

    private var isAvailable: Bool { store.isAvailable(item) }

    private var unavailableHelp: String? {
        guard !isAvailable, let volume = FileShelfStore.externalVolumePath(of: item.path) else { return nil }
        return String(localized: "Connect “\((volume as NSString).lastPathComponent)” to use this file")
    }

    var body: some View {
        VStack(spacing: 5) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 34, height: 34)
            Text(item.name)
                .foregroundColor(MochiInk.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .panelFont(.caption, weight: .medium)
        }
        .opacity(isAvailable ? 1 : 0.4)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .frame(height: FileShelfView.tileHeight)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isHovered || isSelected ? MochiFill.secondary : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(isSelected ? 0.25 : 0), lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if isHovered {
                Button { store.remove(item) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.black.opacity(0.7)))
                }
                .buttonStyle(.plain)
                .padding(2)
                .accessibilityLabel("Remove from shelf")
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) { store.open(item) }
        .simultaneousGesture(TapGesture().onEnded { onSelect() })
        // Drag back out into any app; the file itself never moves.
        .onDrag { (isAvailable ? NSItemProvider(contentsOf: item.url) : nil) ?? NSItemProvider() }
        .contextMenu {
            Group {
                Button("Open") { store.open(item) }
                Button("Show in Finder") { store.revealInFinder(item) }
                Button("AirDrop") { store.airDrop([item.url]) }
            }
            .disabled(!isAvailable)
            Divider()
            Button("Remove from Shelf") { store.remove(item) }
        }
        .help(unavailableHelp ?? item.name)
        .accessibilityHint(unavailableHelp ?? "")
    }
}
