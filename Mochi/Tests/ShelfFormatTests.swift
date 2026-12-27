import XCTest
@testable import Mochi

final class ShelfFormatTests: XCTestCase {
    private func offer(_ names: String...) -> Result<ShelfConversionOffer, ShelfConversionOffer.Unavailable> {
        ShelfConversionOffer.make(for: names.map { URL(fileURLWithPath: "/tmp/\($0)") })
    }

    private func formats(_ names: String...) -> [ShelfFormat]? {
        try? ShelfConversionOffer.make(for: names.map { URL(fileURLWithPath: "/tmp/\($0)") }).get().formats
    }

    func testFormatsLeaveOutTheOneEveryFileHas() {
        XCTAssertEqual(formats("a.heic"), [.jpeg, .png])
        XCTAssertEqual(formats("a.PNG"), [.jpeg, .heic])
        XCTAssertEqual(formats("a.heic", "b.png"), [.jpeg, .png, .heic])
        XCTAssertEqual(formats("a.webp"), [.jpeg, .png, .heic])
        XCTAssertEqual(formats("a.jpg", "b.jpeg"), [.png, .heic])
        XCTAssertEqual(formats("a.heic", "b.heif"), [.jpeg, .png])
    }

    func testVideoAndAudioFormats() {
        XCTAssertEqual(formats("a.mov"), [.mp4, .m4a])
        XCTAssertEqual(formats("a.mp4"), [.m4a])
        XCTAssertEqual(formats("a.m4v"), [.mp4, .m4a])
        XCTAssertEqual(formats("a.mp3"), [.m4a, .flac])
        XCTAssertEqual(formats("a.m4a"), [.flac])
        XCTAssertEqual(formats("a.flac"), [.m4a])
        XCTAssertEqual(formats("a.wav"), [.m4a, .flac])
        XCTAssertEqual(formats("a.aif", "b.aiff"), [.m4a, .flac])
    }

    func testFilesThatCannotConvertAreIgnored() {
        XCTAssertEqual(formats("a.heic", "b.pdf"), [.jpeg, .png])
        XCTAssertEqual(offer("b.pdf"), .failure(.nothingConvertible))
        XCTAssertEqual(offer("README"), .failure(.nothingConvertible))
        XCTAssertEqual(offer(), .failure(.nothingConvertible))
    }

    func testMixedKindsAreRefused() {
        XCTAssertEqual(offer("a.heic", "b.mov"), .failure(.mixedKinds))
        XCTAssertEqual(offer("a.mp4", "b.mp3"), .failure(.mixedKinds))
        XCTAssertEqual(offer("a.png", "b.pdf", "c.wav"), .failure(.mixedKinds))
    }

    func testFileExtensionsAndLabels() {
        XCTAssertEqual(ShelfFormat.allCases.map(\.fileExtension), ["jpg", "png", "heic", "mp4", "m4a", "flac"])
        XCTAssertEqual(ShelfFormat.jpeg.label(for: .photo), "JPEG")
        XCTAssertEqual(ShelfFormat.png.label(for: .photo), "PNG")
        XCTAssertEqual(ShelfFormat.heic.label(for: .photo), "HEIC")
        XCTAssertEqual(ShelfFormat.mp4.label(for: .video), "MP4")
        XCTAssertEqual(ShelfFormat.m4a.label(for: .video), String(localized: "Audio only"))
        XCTAssertEqual(ShelfFormat.m4a.label(for: .audio), "M4A")
        XCTAssertEqual(ShelfFormat.flac.label(for: .audio), "FLAC")
    }

    func testFormatMatchesCaseInsensitivelyAndSynonyms() {
        XCTAssertTrue(ShelfFormat.jpeg.matches(URL(fileURLWithPath: "/tmp/photo.JPG")))
        XCTAssertTrue(ShelfFormat.jpeg.matches(URL(fileURLWithPath: "/tmp/photo.jpeg")))
        XCTAssertTrue(ShelfFormat.heic.matches(URL(fileURLWithPath: "/tmp/photo.heic")))
        XCTAssertTrue(ShelfFormat.heic.matches(URL(fileURLWithPath: "/tmp/photo.HEIF")))
        XCTAssertFalse(ShelfFormat.png.matches(URL(fileURLWithPath: "/tmp/photo.webp")))
        XCTAssertEqual(ShelfFileKind.of(URL(fileURLWithPath: "/tmp/scan.TIFF")), .photo)
        XCTAssertEqual(ShelfFileKind.of(URL(fileURLWithPath: "/tmp/scan.tif")), .photo)
        XCTAssertNil(ShelfFileKind.of(URL(fileURLWithPath: "/tmp/notes.txt")))
    }

    func testOfferCarriesMatchedKind() {
        XCTAssertEqual(offer("a.heic"), .success(ShelfConversionOffer(kind: .photo, formats: [.jpeg, .png])))
        XCTAssertEqual(offer("a.MOV"), .success(ShelfConversionOffer(kind: .video, formats: [.mp4, .m4a])))
        XCTAssertEqual(offer("a.wav"), .success(ShelfConversionOffer(kind: .audio, formats: [.m4a, .flac])))
    }
}
