import Foundation

nonisolated enum ShelfFileKind {
    case photo, video, audio

    private static let photoExtensions: Set<String> = ["heic", "heif", "png", "jpg", "jpeg", "webp", "tif", "tiff"]
    private static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]
    private static let audioExtensions: Set<String> = ["wav", "mp3", "m4a", "aif", "aiff", "flac"]

    static func of(_ url: URL) -> ShelfFileKind? {
        let ext = url.pathExtension.lowercased()
        if photoExtensions.contains(ext) { return .photo }
        if videoExtensions.contains(ext) { return .video }
        if audioExtensions.contains(ext) { return .audio }
        return nil
    }
}

nonisolated enum ShelfFormat: CaseIterable {
    case jpeg, png, heic, mp4, m4a, flac

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        case .mp4: "mp4"
        case .m4a: "m4a"
        case .flac: "flac"
        }
    }

    func label(for kind: ShelfFileKind) -> String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC"
        case .mp4: "MP4"
        case .m4a: kind == .video ? String(localized: "Audio only") : "M4A"
        case .flac: "FLAC"
        }
    }

    func matches(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return switch self {
        case .jpeg: ext == "jpg" || ext == "jpeg"
        case .heic: ext == "heic" || ext == "heif"
        case .png, .mp4, .m4a, .flac: ext == fileExtension
        }
    }

    fileprivate func supports(_ kind: ShelfFileKind) -> Bool {
        switch kind {
        case .photo: self == .jpeg || self == .png || self == .heic
        case .video: self == .mp4 || self == .m4a
        case .audio: self == .m4a || self == .flac
        }
    }
}

nonisolated struct ShelfConversionOffer: Equatable {
    let kind: ShelfFileKind
    let formats: [ShelfFormat]

    enum Unavailable: Error {
        case nothingConvertible
        case mixedKinds
    }

    static func make(for urls: [URL]) -> Result<ShelfConversionOffer, Unavailable> {
        let convertible = urls.compactMap { url in
            ShelfFileKind.of(url).map { (url: url, kind: $0) }
        }
        guard let firstKind = convertible.first?.kind else {
            return .failure(.nothingConvertible)
        }
        guard convertible.allSatisfy({ $0.kind == firstKind }) else {
            return .failure(.mixedKinds)
        }
        let formats = ShelfFormat.allCases.filter { format in
            format.supports(firstKind) && !convertible.allSatisfy { format.matches($0.url) }
        }
        return .success(ShelfConversionOffer(kind: firstKind, formats: formats))
    }
}
