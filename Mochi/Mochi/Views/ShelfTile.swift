import AppKit
import SwiftUI

/// A file on the shelf: icon, name, selection outline, conversion progress, and hover/failure badges.
struct ShelfTile: View {
    let item: FileShelfStore.Item
    @ObservedObject var store: FileShelfStore
    @ObservedObject var queue: ShelfConversionQueue = .shared

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isAvailable: Bool { store.isAvailable(item) }
    private var isSelected: Bool { store.selection.ids.contains(item.id) }
    private var convertingProgress: Double? { queue.progress[item.id] }
    private var isConverting: Bool { convertingProgress != nil }
    private var failureMessage: String? { queue.failures[item.id]?.message }
    private var canConvertThisFile: Bool { ShelfFileKind.of(item.url) != nil }

    private var targetIDs: Set<UUID> { store.selection.targets(for: item.id) }
    private var targetItems: [FileShelfStore.Item] {
        store.items.filter { targetIDs.contains($0.id) }
    }
    private var availableTargetItems: [FileShelfStore.Item] {
        targetItems.filter { store.isAvailable($0) }
    }

    private var showConvertBadge: Bool {
        !isConverting && isAvailable && canConvertThisFile && !store.selection.isChoosingFormat
    }

    private var convertState: (enabled: Bool, tooltip: String) {
        let blockedIDs = store.unavailableItemIDs.union(queue.progress.keys)
        let eligible = targetItems.filter { !blockedIDs.contains($0.id) }
        switch ShelfConversionOffer.make(for: eligible.map(\.url)) {
        case .success:
            return (true, String(localized: "Convert"))
        case .failure(.mixedKinds):
            return (false, String(localized: "Select one kind of file to convert"))
        case .failure(.nothingConvertible):
            return (false, String(localized: "These files can't be converted"))
        }
    }

    private var unavailableHelp: String? {
        guard !isAvailable, let volume = FileShelfStore.externalVolumePath(of: item.path) else { return nil }
        return String(localized: "Connect “\((volume as NSString).lastPathComponent)” to use this file")
    }

    private var tileOpacity: Double {
        if store.selection.isChoosingFormat && isSelected && (!canConvertThisFile || !isAvailable || isConverting) {
            return 0.35
        }
        return isAvailable ? 1 : 0.4
    }

    private var tileHelp: String {
        if !isConverting, let failureMessage {
            return failureMessage
        }
        return unavailableHelp ?? item.name
    }

    var body: some View {
        let convertInfo = convertState
        VStack(spacing: 5) {
            ZStack {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 34, height: 34)
                    .opacity(isConverting ? 0.4 : 1)
                if let progress = convertingProgress {
                    progressBar(progress)
                }
            }
            Text(item.name)
                .foregroundColor(MochiInk.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .panelFont(.caption, weight: .medium)
        }
        .opacity(tileOpacity)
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
        .overlay {
            ShelfTileMouseArea(
                isSelected: isSelected,
                onClick: { click in
                    queue.dismissFailures()
                    store.selection.click(item.id, click, order: store.items.map(\.id))
                },
                onDoubleClick: { store.open(item) },
                dragURLs: { availableTargetItems.map(\.url) }
            )
        }
        .overlay(alignment: .topLeading) {
            if isHovered && showConvertBadge {
                ShelfTileBadgeButton(
                    systemName: "arrow.triangle.2.circlepath",
                    iconSize: 9,
                    label: String(localized: "Convert"),
                    isEnabled: convertInfo.enabled,
                    hoverFill: MochiAccent.lavender,
                    help: convertInfo.tooltip,
                    action: startConvert
                )
                .padding(2)
            }
        }
        .overlay(alignment: .topTrailing) {
            if !isConverting, let failureMessage {
                Text("!")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.black)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(MochiAccent.warning))
                    .padding(2)
                    .help(failureMessage)
            } else if isHovered && !isConverting {
                ShelfTileBadgeButton(
                    systemName: "xmark",
                    iconSize: 8,
                    label: String(localized: "Remove from shelf"),
                    action: { store.remove(ids: targetIDs) }
                )
                .padding(2)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : MochiMotion.quick, value: isHovered)
        .animation(reduceMotion ? nil : MochiMotion.quick, value: isSelected)
        .contextMenu {
            Group {
                Button("Open") { store.open(item) }
                Button("Show in Finder") { store.revealInFinder(item) }
            }
            .disabled(!isAvailable)
            Button("AirDrop") { store.airDrop(availableTargetItems.map(\.url)) }
                .disabled(availableTargetItems.isEmpty)
            Divider()
            Button("Remove from Shelf") { store.remove(ids: targetIDs) }
        }
        .help(tileHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint((!isConverting ? failureMessage : nil) ?? unavailableHelp ?? "")
        .accessibilityActions {
            Button("Open") { store.open(item) }
            if showConvertBadge && convertInfo.enabled {
                Button("Convert") { startConvert() }
            }
            Button("Remove from shelf") { store.remove(ids: targetIDs) }
        }
    }

    private func startConvert() {
        queue.dismissFailures()
        if !store.selection.ids.contains(item.id) {
            store.selection.click(item.id, .plain, order: store.items.map(\.id))
        }
        store.selection.isChoosingFormat = true
    }

    private func progressBar(_ progress: Double) -> some View {
        let clamped = max(0, min(1, progress))
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.black.opacity(0.55))
            Capsule()
                .fill(MochiAccent.lavender)
                .frame(width: 40 * clamped)
        }
        .frame(width: 40, height: 4)
        .overlay(
            Capsule()
                .strokeBorder(Color.black.opacity(0.35), lineWidth: 1)
        )
        .animation(reduceMotion ? nil : MochiMotion.standard, value: clamped)
    }
}

private struct ShelfTileBadgeButton: View {
    let systemName: String
    let iconSize: CGFloat
    let label: String
    var isEnabled = true
    var hoverFill: Color?
    var help: String?
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .bold))
                .foregroundColor(
                    !isEnabled
                        ? MochiInk.quaternary
                        : (isHovered && hoverFill != nil ? .black : .white)
                )
                .frame(width: 18, height: 18)
                .background(
                    Circle().fill(
                        isEnabled && isHovered
                            ? (hoverFill ?? Color.black.opacity(0.7))
                            : Color.black.opacity(0.7)
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help ?? label)
        .accessibilityLabel(label)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : MochiMotion.quick, value: isHovered)
    }
}
