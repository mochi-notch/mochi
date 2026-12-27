import SwiftUI

/// Shelf section header: default actions, selection actions, inline format picker, or failure banner.
struct ShelfHeader: View {
    enum Mode: Equatable {
        case shelf(count: Int)
        case selected(count: Int, convert: Bool, reason: String?)
        case choosing(title: String, formats: [ShelfFormat], kind: ShelfFileKind)
        case failed(count: Int)
    }

    let mode: Mode
    var canAirDropAll = false
    var canAirDropSelected = false
    var onAirDropAll: () -> Void = {}
    var onClear: () -> Void = {}
    var onConvert: () -> Void = {}
    var onAirDropSelected: () -> Void = {}
    var onRemoveSelected: () -> Void = {}
    var onSelectFormat: (ShelfFormat) -> Void = { _ in }
    var onCancel: () -> Void = {}
    var onRetryFailures: () -> Void = {}
    var onDismissFailures: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Priority: choosing, failed, selected, shelf.
    /// `blockedIDs` (unavailable or converting items) still count in "N selected"
    /// but are excluded from the conversion offer and the "Convert N … to" count.
    static func mode(
        items: [FileShelfStore.Item],
        selection: ShelfSelection,
        blockedIDs: Set<UUID> = [],
        failureCount: Int
    ) -> Mode {
        let selectedItems = items.filter { selection.ids.contains($0.id) }
        let eligibleItems = selectedItems.filter { !blockedIDs.contains($0.id) }
        let offerResult = ShelfConversionOffer.make(for: eligibleItems.map(\.url))

        if selection.isChoosingFormat,
           case .success(let offer) = offerResult,
           !offer.formats.isEmpty {
            let convertible = eligibleItems.filter { ShelfFileKind.of($0.url) == offer.kind }
            let title = choosingTitle(for: convertible, kind: offer.kind)
            return .choosing(title: title, formats: offer.formats, kind: offer.kind)
        }

        if failureCount > 0 {
            return .failed(count: failureCount)
        }

        if !selectedItems.isEmpty {
            switch offerResult {
            case .success(let offer) where !offer.formats.isEmpty:
                return .selected(count: selectedItems.count, convert: true, reason: nil)
            case .failure(.mixedKinds):
                return .selected(
                    count: selectedItems.count,
                    convert: false,
                    reason: String(localized: "Select one kind of file to convert")
                )
            case .failure(.nothingConvertible), .success:
                return .selected(
                    count: selectedItems.count,
                    convert: false,
                    reason: String(localized: "These files can't be converted")
                )
            }
        }

        return .shelf(count: items.count)
    }

    private static func choosingTitle(for items: [FileShelfStore.Item], kind: ShelfFileKind) -> String {
        if items.count == 1 {
            return String(localized: "Convert “\(items[0].name)” to")
        }
        return switch kind {
        case .photo: String(localized: "Convert \(items.count) photos to")
        case .video: String(localized: "Convert \(items.count) videos to")
        case .audio: String(localized: "Convert \(items.count) audio files to")
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            switch mode {
            case .shelf(let count):
                captionTitle(String(localized: "Shelf · \(count)"), color: MochiInk.secondary)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    ShelfHeaderTextButton(
                        title: String(localized: "AirDrop all"),
                        color: MochiInk.primary,
                        isEnabled: canAirDropAll,
                        action: onAirDropAll
                    )
                    ShelfHeaderTextButton(
                        title: String(localized: "Clear"),
                        color: MochiInk.secondary,
                        action: onClear
                    )
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)

            case .selected(let count, let canConvert, let reason):
                captionTitle(String(localized: "\(count) selected"), color: MochiInk.secondary)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    ShelfHeaderTextButton(
                        title: String(localized: "Convert"),
                        color: MochiAccent.lavender,
                        isEnabled: canConvert,
                        action: onConvert
                    )
                    .help(reason ?? "")
                    ShelfHeaderTextButton(
                        title: String(localized: "AirDrop"),
                        color: MochiInk.primary,
                        isEnabled: canAirDropSelected,
                        action: onAirDropSelected
                    )
                    ShelfHeaderTextButton(
                        title: String(localized: "Remove"),
                        color: MochiInk.secondary,
                        action: onRemoveSelected
                    )
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)

            case .choosing(let title, let formats, let kind):
                Text(title)
                    .foregroundColor(MochiInk.primary)
                    .panelFont(.body, weight: .semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    ForEach(formats, id: \.self) { format in
                        ShelfFormatPill(title: format.label(for: kind)) {
                            onSelectFormat(format)
                        }
                    }
                    ShelfHeaderTextButton(
                        title: String(localized: "Cancel"),
                        color: MochiInk.secondary,
                        action: onCancel
                    )
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)

            case .failed(let count):
                captionTitle(String(localized: "\(count) couldn't convert"), color: MochiAccent.warning)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    ShelfHeaderTextButton(
                        title: String(localized: "Try again"),
                        color: MochiAccent.lavender,
                        action: onRetryFailures
                    )
                    ShelfHeaderTextButton(
                        title: String(localized: "Dismiss"),
                        color: MochiInk.secondary,
                        action: onDismissFailures
                    )
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }
        }
        .frame(height: FileShelfView.shelfHeaderHeight)
        .animation(reduceMotion ? nil : MochiMotion.quick, value: mode)
    }

    private func captionTitle(_ text: String, color: Color) -> some View {
        Text(text)
            .textCase(.uppercase)
            .tracking(1)
            .foregroundColor(color)
            .panelFont(.caption, weight: .semibold)
            .lineLimit(1)
    }
}

private struct ShelfHeaderTextButton: View {
    let title: String
    let color: Color
    var isEnabled = true
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Text(title)
                .foregroundColor(isEnabled ? (isHovered ? .white : color) : MochiInk.quaternary)
                .panelFont(.footnote, weight: .semibold)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(height: FileShelfView.shelfHeaderHeight + 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : MochiMotion.quick, value: isHovered)
    }
}

private struct ShelfFormatPill: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Text(title)
                .foregroundColor(isHovered ? .black : MochiInk.primary)
                .panelFont(.footnote, weight: .semibold)
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(height: 22)
                .background(
                    Capsule()
                        .fill(isHovered ? MochiAccent.lavender : MochiFill.primary)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : MochiMotion.quick, value: isHovered)
    }
}
