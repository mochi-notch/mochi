import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import ImageIO
import os
import UniformTypeIdentifiers
import XCTest
@testable import Mochi

final class ShelfConverterTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MochiShelfConverterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        try super.tearDownWithError()
    }

    // MARK: - Photos

    func testPhotoConvertsToEachFormat() async throws {
        let source = tempDir.appendingPathComponent("sample.png")
        let image = makeSolidImage(width: 32, height: 24, r: 0.2, g: 0.6, b: 0.9, a: 1.0)
        try writeImage(image, to: source, type: .png)
        let originalBytes = try Data(contentsOf: source)

        var expectedFiles: Set<String> = ["sample.png"]
        let targets: [(ShelfFormat, UTType)] = [(.jpeg, .jpeg), (.heic, .heic), (.png, .png)]

        for (format, expectedType) in targets {
            let recorder = ProgressRecorder()
            let output = try await ShelfConverter.convert(source, to: format) { recorder.record($0) }
            expectedFiles.insert(output.lastPathComponent)

            XCTAssertEqual(output.deletingLastPathComponent().standardizedFileURL, tempDir.standardizedFileURL)
            XCTAssertEqual(output.pathExtension.lowercased(), format.fileExtension)

            let readBack = try readImageInfo(at: output)
            XCTAssertEqual(readBack.type, expectedType.identifier)
            XCTAssertEqual(readBack.width, 32)
            XCTAssertEqual(readBack.height, 24)
            assertValidProgress(recorder.values, expectsCompletion: true)
        }

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), expectedFiles)
    }

    func testSidewaysPhotoComesOutUpright() async throws {
        let source = tempDir.appendingPathComponent("sideways.jpg")
        // 40x20 raw pixels tagged with orientation 6 (rotated 90 CW) should display as 20x40 upright.
        let image = makeSolidImage(width: 40, height: 20, r: 0.9, g: 0.3, b: 0.2, a: 1.0)
        try writeImage(
            image,
            to: source,
            type: .jpeg,
            properties: [kCGImagePropertyOrientation: 6]
        )
        let originalBytes = try Data(contentsOf: source)

        let output = try await ShelfConverter.convert(source, to: .png) { _ in }
        XCTAssertEqual(output.lastPathComponent, "sideways.png")

        let info = try readImageInfo(at: output)
        XCTAssertEqual(info.type, UTType.png.identifier)
        XCTAssertEqual(info.width, 20)
        XCTAssertEqual(info.height, 40)
        if let orientation = info.orientation {
            XCTAssertEqual(orientation, 1)
        }
        if let tiffOrientation = info.tiffOrientation {
            XCTAssertEqual(tiffOrientation, 1)
        }

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["sideways.jpg", "sideways.png"])
    }

    func testTransparentAreasBecomeWhiteInJPEG() async throws {
        let source = tempDir.appendingPathComponent("clear.png")
        let image = makeSolidImage(width: 16, height: 16, r: 0, g: 0, b: 0, a: 0)
        try writeImage(image, to: source, type: .png)
        let originalBytes = try Data(contentsOf: source)

        let output = try await ShelfConverter.convert(source, to: .jpeg) { _ in }
        XCTAssertEqual(output.lastPathComponent, "clear.jpg")

        let pixel = try centerPixelRGB(at: output)
        XCTAssertGreaterThanOrEqual(pixel.r, 250)
        XCTAssertGreaterThanOrEqual(pixel.g, 250)
        XCTAssertGreaterThanOrEqual(pixel.b, 250)

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["clear.png", "clear.jpg"])
    }

    func testTransparentWideGamutPhotoKeepsColorProfile() async throws {
        let source = tempDir.appendingPathComponent("p3.png")
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let ctx = CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: p3,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.clear(CGRect(x: 0, y: 0, width: 16, height: 16))
        ctx.setFillColor(CGColor(colorSpace: p3, components: [1.0, 0.2, 0.1, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 16))
        let image = ctx.makeImage()!
        try writeImage(image, to: source, type: .png)
        let originalBytes = try Data(contentsOf: source)

        let output = try await ShelfConverter.convert(source, to: .jpeg) { _ in }
        guard let imgSource = CGImageSourceCreateWithURL(output as CFURL, nil),
              let converted = CGImageSourceCreateImageAtIndex(imgSource, 0, nil) else {
            return XCTFail("Failed to read back converted JPEG")
        }
        XCTAssertEqual(converted.colorSpace?.name, CGColorSpace.displayP3)

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["p3.png", "p3.jpg"])
    }

    func testPhotoKeepsItsDate() async throws {
        let source = tempDir.appendingPathComponent("dated.heic")
        let expectedDate = "2024:05:12 09:30:15"
        let image = makeSolidImage(width: 24, height: 24, r: 0.4, g: 0.7, b: 0.3, a: 1.0)
        try writeImage(
            image,
            to: source,
            type: .heic,
            properties: [
                kCGImagePropertyExifDictionary: [
                    kCGImagePropertyExifDateTimeOriginal: expectedDate,
                ],
            ]
        )
        let originalBytes = try Data(contentsOf: source)

        let output = try await ShelfConverter.convert(source, to: .jpeg) { _ in }
        XCTAssertEqual(output.lastPathComponent, "dated.jpg")

        guard let imgSource = CGImageSourceCreateWithURL(output as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(imgSource, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String else {
            return XCTFail("Expected EXIF DateTimeOriginal on converted JPEG")
        }
        XCTAssertEqual(date, expectedDate)

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["dated.heic", "dated.jpg"])
    }

    func testNameClashAddsANumber() async throws {
        let heic = tempDir.appendingPathComponent("IMG.heic")
        let png = tempDir.appendingPathComponent("IMG.png")
        try writeImage(makeSolidImage(width: 20, height: 20, r: 0.9, g: 0.1, b: 0.1, a: 1.0), to: heic, type: .heic)
        try writeImage(makeSolidImage(width: 20, height: 20, r: 0.1, g: 0.9, b: 0.1, a: 1.0), to: png, type: .png)
        let heicBytes = try Data(contentsOf: heic)
        let pngBytes = try Data(contentsOf: png)

        async let out1 = ShelfConverter.convert(heic, to: .jpeg) { _ in }
        async let out2 = ShelfConverter.convert(png, to: .jpeg) { _ in }
        let results = try await [out1, out2]

        let names = Set(results.map(\.lastPathComponent))
        XCTAssertEqual(names, ["IMG.jpg", "IMG 2.jpg"])
        XCTAssertEqual(try Data(contentsOf: heic), heicBytes)
        XCTAssertEqual(try Data(contentsOf: png), pngBytes)
        XCTAssertEqual(try folderContents(tempDir), ["IMG.heic", "IMG.png", "IMG.jpg", "IMG 2.jpg"])
    }

    // MARK: - Audio

    func testAudioConvertsToM4AAndFLAC() async throws {
        let source = tempDir.appendingPathComponent("tone.wav")
        let expectedDuration = 0.5
        try makeWAV(at: source, duration: expectedDuration)
        let originalBytes = try Data(contentsOf: source)

        let m4aRecorder = ProgressRecorder()
        let m4a = try await ShelfConverter.convert(source, to: .m4a) { m4aRecorder.record($0) }
        XCTAssertEqual(m4a.lastPathComponent, "tone.m4a")
        let m4aDuration = try audioDuration(at: m4a)
        XCTAssertEqual(m4aDuration, expectedDuration, accuracy: 0.1)
        assertValidProgress(m4aRecorder.values, expectsCompletion: true)

        let flacRecorder = ProgressRecorder()
        let flac = try await ShelfConverter.convert(source, to: .flac) { flacRecorder.record($0) }
        XCTAssertEqual(flac.lastPathComponent, "tone.flac")
        let flacDuration = try audioDuration(at: flac)
        XCTAssertEqual(flacDuration, expectedDuration, accuracy: 0.1)
        assertValidProgress(flacRecorder.values, expectsCompletion: true)

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["tone.wav", "tone.m4a", "tone.flac"])
    }

    // MARK: - Video

    func testVideoConvertsToMP4AsH264() async throws {
        let source = tempDir.appendingPathComponent("clip.mov")
        try makeSilentMOV(at: source, codec: .hevc, width: 64, height: 48, duration: 0.5)
        let originalBytes = try Data(contentsOf: source)

        let recorder = ProgressRecorder()
        let output = try await ShelfConverter.convert(source, to: .mp4) { recorder.record($0) }
        XCTAssertEqual(output.lastPathComponent, "clip.mp4")

        let asset = AVURLAsset(url: output)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(videoTracks.count, 1)
        let descriptions = try await videoTracks[0].load(.formatDescriptions)
        XCTAssertEqual(descriptions.count, 1)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(descriptions[0]), kCMVideoCodecType_H264)
        assertValidProgress(recorder.values, expectsCompletion: true)

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["clip.mov", "clip.mp4"])
    }

    func testVideoWithUncompressedSoundGetsAACSound() async throws {
        let silent = tempDir.appendingPathComponent("video-only.mov")
        let wav = tempDir.appendingPathComponent("audio-only.wav")
        let source = tempDir.appendingPathComponent("camera.mov")
        try makeSilentMOV(at: silent, codec: .h264, width: 64, height: 48, duration: 0.5)
        try makeWAV(at: wav, duration: 0.5)
        try await muxMOV(video: silent, audio: wav, to: source)

        let output = try await ShelfConverter.convert(source, to: .mp4) { _ in }
        let audioTracks = try await AVURLAsset(url: output).loadTracks(withMediaType: .audio)
        let descriptions = try await XCTUnwrap(audioTracks.first).load(.formatDescriptions)
        XCTAssertEqual(descriptions.map(CMFormatDescriptionGetMediaSubType), [kAudioFormatMPEG4AAC])
    }

    func testH264WithUncompressedSoundCopiesVideoSamplesKeepsRotationAndTranscodesAudio() async throws {
        let silent = tempDir.appendingPathComponent("h264-rot.mov")
        let wav = tempDir.appendingPathComponent("pcm.wav")
        let source = tempDir.appendingPathComponent("camera-rot.mov")
        let transform = CGAffineTransform(rotationAngle: .pi / 2)
        try makeSilentMOV(at: silent, codec: .h264, width: 64, height: 48, duration: 0.6, transform: transform)
        try makeWAV(at: wav, duration: 0.6)
        try await muxMOV(video: silent, audio: wav, to: source, videoTransform: transform)
        try FileManager.default.removeItem(at: silent)
        try FileManager.default.removeItem(at: wav)

        let sourceAsset = AVURLAsset(url: source)
        let sourceSamples = try await readCompressedVideoSamples(from: sourceAsset)
        let sourceDuration = try await sourceAsset.load(.duration).seconds
        XCTAssertFalse(sourceSamples.isEmpty)

        let recorder = ProgressRecorder()
        let output = try await ShelfConverter.convert(source, to: .mp4) { recorder.record($0) }
        let outAsset = AVURLAsset(url: output)
        let outSamples = try await readCompressedVideoSamples(from: outAsset)
        XCTAssertEqual(outSamples, sourceSamples, "Expected H.264 video samples to be copied without re-encoding")

        let outAudioTracks = try await outAsset.loadTracks(withMediaType: .audio)
        let audioDescriptions = try await XCTUnwrap(outAudioTracks.first).load(.formatDescriptions)
        XCTAssertEqual(audioDescriptions.map(CMFormatDescriptionGetMediaSubType), [kAudioFormatMPEG4AAC])

        let outVideoTracks = try await outAsset.loadTracks(withMediaType: .video)
        let outVideoTrack = try XCTUnwrap(outVideoTracks.first)
        let outTransform = try await outVideoTrack.load(.preferredTransform)
        XCTAssertEqual(outTransform.a, transform.a, accuracy: 0.001)
        XCTAssertEqual(outTransform.b, transform.b, accuracy: 0.001)
        XCTAssertEqual(outTransform.c, transform.c, accuracy: 0.001)
        XCTAssertEqual(outTransform.d, transform.d, accuracy: 0.001)

        let outDuration = try await outAsset.load(.duration).seconds
        XCTAssertEqual(outDuration, sourceDuration, accuracy: 0.1)
        assertValidProgress(recorder.values, expectsCompletion: true)
    }

    func testPortraitVideoKeepsRotation() async throws {
        let source = tempDir.appendingPathComponent("portrait.mov")
        let transform = CGAffineTransform(rotationAngle: .pi / 2)
        try makeSilentMOV(at: source, codec: .h264, width: 64, height: 48, duration: 0.4, transform: transform)
        let originalBytes = try Data(contentsOf: source)

        let output = try await ShelfConverter.convert(source, to: .mp4) { _ in }
        let asset = AVURLAsset(url: output)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let videoTrack = try XCTUnwrap(tracks.first)
        let outTransform = try await videoTrack.load(.preferredTransform)
        XCTAssertEqual(outTransform.a, transform.a, accuracy: 0.001)
        XCTAssertEqual(outTransform.b, transform.b, accuracy: 0.001)
        XCTAssertEqual(outTransform.c, transform.c, accuracy: 0.001)
        XCTAssertEqual(outTransform.d, transform.d, accuracy: 0.001)

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["portrait.mov", "portrait.mp4"])
    }

    func testVideoAudioOnly() async throws {
        let silent = tempDir.appendingPathComponent("video-only.mov")
        let wav = tempDir.appendingPathComponent("audio-only.wav")
        let source = tempDir.appendingPathComponent("with-sound.mov")
        try makeSilentMOV(at: silent, codec: .h264, width: 64, height: 48, duration: 0.5)
        try makeWAV(at: wav, duration: 0.5)
        try await muxMOV(video: silent, audio: wav, to: source)
        try FileManager.default.removeItem(at: silent)
        try FileManager.default.removeItem(at: wav)
        let originalBytes = try Data(contentsOf: source)

        let recorder = ProgressRecorder()
        let output = try await ShelfConverter.convert(source, to: .m4a) { recorder.record($0) }
        XCTAssertEqual(output.lastPathComponent, "with-sound.m4a")

        let asset = AVURLAsset(url: output)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(audioTracks.count, 1)
        XCTAssertTrue(videoTracks.isEmpty)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 0.5, accuracy: 0.15)
        assertValidProgress(recorder.values, expectsCompletion: true)

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["with-sound.mov", "with-sound.m4a"])
    }

    func testSilentVideoHasNoSoundToSave() async throws {
        let source = tempDir.appendingPathComponent("silent.mov")
        try makeSilentMOV(at: source, codec: .h264, width: 64, height: 48, duration: 0.4)
        let originalBytes = try Data(contentsOf: source)

        do {
            _ = try await ShelfConverter.convert(source, to: .m4a) { _ in }
            XCTFail("Expected .noSound error")
        } catch let error as ShelfConverter.Failure {
            XCTAssertEqual(error, .noSound)
            XCTAssertEqual(error.errorDescription, "This video has no sound")
        }

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["silent.mov"])
    }

    // MARK: - Failures & Cancellation

    func testMissingFile() async throws {
        let missing = tempDir.appendingPathComponent("gone.png")

        do {
            _ = try await ShelfConverter.convert(missing, to: .jpeg) { _ in }
            XCTFail("Expected .missing error")
        } catch let error as ShelfConverter.Failure {
            XCTAssertEqual(error, .missing)
            XCTAssertEqual(error.errorDescription, "This file has moved or been deleted")
        }

        XCTAssertEqual(try folderContents(tempDir), [])
    }

    func testNotReallyAPhoto() async throws {
        let fake = tempDir.appendingPathComponent("a.png")
        let bytes = Data("not actually a PNG file".utf8)
        try bytes.write(to: fake)

        do {
            _ = try await ShelfConverter.convert(fake, to: .jpeg) { _ in }
            XCTFail("Expected .unreadable error")
        } catch let error as ShelfConverter.Failure {
            XCTAssertEqual(error, .unreadable)
            XCTAssertEqual(error.errorDescription, "Mochi can't read this file")
        }

        XCTAssertEqual(try Data(contentsOf: fake), bytes)
        XCTAssertEqual(try folderContents(tempDir), ["a.png"])
    }

    func testReadOnlyFolder() async throws {
        let readOnlyDir = tempDir.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)
        }

        let source = readOnlyDir.appendingPathComponent("photo.png")
        try writeImage(makeSolidImage(width: 16, height: 16, r: 0.5, g: 0.5, b: 0.5, a: 1.0), to: source, type: .png)
        let originalBytes = try Data(contentsOf: source)

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)

        do {
            _ = try await ShelfConverter.convert(source, to: .jpeg) { _ in }
            XCTFail("Expected .cannotSave error")
        } catch let error as ShelfConverter.Failure {
            XCTAssertEqual(error, .cannotSave)
            XCTAssertEqual(error.errorDescription, "Mochi can't save in this file's folder")
        }

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(readOnlyDir), ["photo.png"])
    }

    func testCancellingLeavesNothingBehind() async throws {
        let source = tempDir.appendingPathComponent("cancel.wav")
        try makeWAV(at: source, duration: 1.0)
        let originalBytes = try Data(contentsOf: source)

        let task = Task<URL, Error> {
            try await ShelfConverter.convert(source, to: .flac) { _ in }
        }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }

        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try folderContents(tempDir), ["cancel.wav"])
    }

    func testCancellingPartwayLeavesNothingBehind() async throws {
        let source = tempDir.appendingPathComponent("long.wav")
        try makeWAV(at: source, duration: 30)
        let recorder = ProgressRecorder()

        do {
            _ = try await ShelfConverter.convert(source, to: .flac) { value in
                recorder.record(value)
                withUnsafeCurrentTask { $0?.cancel() }
            }
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }

        let last = try XCTUnwrap(recorder.values.last)
        XCTAssertGreaterThan(last, 0)
        XCTAssertLessThan(last, 1)
        XCTAssertEqual(try folderContents(tempDir), ["long.wav"])
    }

    func testMoveWithUniqueNameNeverOverwritesCompetingWriter() async throws {
        try await assertNeverOverwritesCompetingWriter(rename: ShelfConverter.exclusiveRename)
    }

    func testMoveOnDrivesWithoutExclusiveRenameNeverOverwritesCompetingWriter() async throws {
        try await assertNeverOverwritesCompetingWriter(rename: { _, _ in ENOTSUP })
    }

    private func assertNeverOverwritesCompetingWriter(rename: ShelfConverter.Rename) async throws {
        let rounds = 500
        let startTime = Date()
        let currentRound = OSAllocatedUnfairLock(initialState: 0)
        let stopFlag = OSAllocatedUnfairLock(initialState: false)
        let rivalWrites = OSAllocatedUnfairLock(initialState: [String: Data]())
        let mochiWrites = OSAllocatedUnfairLock(initialState: [String: Data]())

        let dir = tempDir!
        let rivalTask = Task.detached(priority: .userInitiated) {
            var lastRound = 0
            while !stopFlag.withLock({ $0 }) {
                let round = currentRound.withLock { $0 }
                guard round > 0, round != lastRound else { continue }
                lastRound = round
                let name = "race-\(round).dat"
                let url = dir.appendingPathComponent(name)
                let fd = url.path.withCString { open($0, O_WRONLY | O_CREAT | O_EXCL, 0o644) }
                if fd >= 0 {
                    let payload = Data("rival:\(round)".utf8)
                    payload.withUnsafeBytes { raw in
                        if let base = raw.baseAddress {
                            _ = write(fd, base, raw.count)
                        }
                    }
                    close(fd)
                    rivalWrites.withLock { $0[name] = payload }
                }
            }
        }

        for round in 1...rounds {
            let src = dir.appendingPathComponent("src-\(round).tmp")
            let payload = Data("mochi:\(round)".utf8)
            try payload.write(to: src)
            currentRound.withLock { $0 = round }
            let dest = try ShelfConverter.moveWithUniqueName(
                from: src,
                toDirectory: dir,
                baseName: "race-\(round)",
                fileExtension: "dat",
                rename: rename
            )
            mochiWrites.withLock { $0[dest.lastPathComponent] = payload }
        }
        stopFlag.withLock { $0 = true }
        await rivalTask.value

        let elapsed = Date().timeIntervalSince(startTime)
        XCTAssertLessThan(elapsed, 5.0)

        let rivalSnapshot = rivalWrites.withLock { $0 }
        let mochiSnapshot = mochiWrites.withLock { $0 }
        XCTAssertEqual(mochiSnapshot.count, rounds)
        XCTAssertGreaterThan(rivalSnapshot.count, 0)

        var overwritten = 0
        for (name, expected) in rivalSnapshot {
            let url = dir.appendingPathComponent(name)
            let actual = try? Data(contentsOf: url)
            if actual != expected {
                overwritten += 1
            }
        }
        XCTAssertEqual(overwritten, 0, "Rival files were overwritten by moveWithUniqueName")

        for (name, expected) in mochiSnapshot {
            let url = dir.appendingPathComponent(name)
            XCTAssertEqual(try Data(contentsOf: url), expected)
        }
    }

    func testMoveOnDrivesWithoutExclusiveRenameRemovesOnlyItsOwnFiles() throws {
        let dir = tempDir.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let expected = Data((0..<4096).map { UInt8($0 % 251) })
        let source = tempDir.appendingPathComponent("src.bin")
        try expected.write(to: source)
        let existingBytes = Data("other app file".utf8)
        let existing = dir.appendingPathComponent("photo.bin")
        try existingBytes.write(to: existing)

        // exFAT and FAT drives reject exclusive rename.
        let placed = try ShelfConverter.moveWithUniqueName(
            from: source, toDirectory: dir, baseName: "photo", fileExtension: "bin", rename: { _, _ in ENOTSUP }
        )
        XCTAssertEqual(placed.lastPathComponent, "photo 2.bin")
        XCTAssertEqual(try Data(contentsOf: placed), expected)

        for error in [ENOTSUP, EXDEV] {
            XCTAssertThrowsError(try ShelfConverter.moveWithUniqueName(
                from: tempDir.appendingPathComponent("missing.bin"),
                toDirectory: dir, baseName: "photo", fileExtension: "bin", rename: { _, _ in error }
            )) { XCTAssertEqual($0 as? ShelfConverter.Failure, .cannotSave) }
        }
        XCTAssertEqual(try Data(contentsOf: existing), existingBytes)
        XCTAssertEqual(try folderContents(dir), ["photo 2.bin", "photo.bin"])
    }

    func testTruncatedPhotosFailAndLeaveNothingBehind() async throws {
        let rich = makeGradientImage(width: 128, height: 128)
        let fullJPEG = tempDir.appendingPathComponent("full.jpg")
        let halfJPEG = tempDir.appendingPathComponent("half.jpg")
        try writeImage(rich, to: fullJPEG, type: .jpeg)
        let jpegData = try Data(contentsOf: fullJPEG)
        try jpegData.prefix(jpegData.count / 2).write(to: halfJPEG)
        try FileManager.default.removeItem(at: fullJPEG)

        do {
            _ = try await ShelfConverter.convert(halfJPEG, to: .png) { _ in }
            XCTFail("Expected truncated JPEG to fail with .unreadable")
        } catch let error as ShelfConverter.Failure {
            XCTAssertEqual(error, .unreadable)
        }
        XCTAssertEqual(try folderContents(tempDir), ["half.jpg"])

        let fullPNG = tempDir.appendingPathComponent("full.png")
        let halfPNG = tempDir.appendingPathComponent("half.png")
        try writeImage(rich, to: fullPNG, type: .png)
        let pngData = try Data(contentsOf: fullPNG)
        try pngData.prefix(pngData.count / 2).write(to: halfPNG)
        try FileManager.default.removeItem(at: fullPNG)

        do {
            _ = try await ShelfConverter.convert(halfPNG, to: .jpeg) { _ in }
            XCTFail("Expected truncated PNG to fail with .unreadable")
        } catch let error as ShelfConverter.Failure {
            XCTAssertEqual(error, .unreadable)
        }
        XCTAssertEqual(try folderContents(tempDir), ["half.jpg", "half.png"])

        let fullHEIC = tempDir.appendingPathComponent("full.heic")
        let halfHEIC = tempDir.appendingPathComponent("half.heic")
        try writeImage(rich, to: fullHEIC, type: .heic)
        let heicData = try Data(contentsOf: fullHEIC)
        try heicData.prefix(heicData.count / 2).write(to: halfHEIC)
        try FileManager.default.removeItem(at: fullHEIC)

        do {
            _ = try await ShelfConverter.convert(halfHEIC, to: .jpeg) { _ in }
            XCTFail("Expected truncated HEIC to fail with .unreadable")
        } catch let error as ShelfConverter.Failure {
            XCTAssertEqual(error, .unreadable)
        }
        XCTAssertEqual(try folderContents(tempDir), ["half.heic", "half.jpg", "half.png"])
    }

    func testZeroFrameWAVFailsAndLeavesNothingBehind() async throws {
        let emptyWAV = tempDir.appendingPathComponent("empty.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        do {
            let file = try AVAudioFile(forWriting: emptyWAV, settings: format.settings)
            _ = file
        }
        XCTAssertEqual(try AVAudioFile(forReading: emptyWAV).length, 0)

        for target in [ShelfFormat.flac, .m4a] {
            do {
                _ = try await ShelfConverter.convert(emptyWAV, to: target) { _ in }
                XCTFail("Expected zero-frame WAV to fail with .unreadable for \(target)")
            } catch let error as ShelfConverter.Failure {
                XCTAssertEqual(error, .unreadable)
            }
            XCTAssertEqual(try folderContents(tempDir), ["empty.wav"])
        }
    }

    func testTruncatedFLACFailsInsteadOfConvertingItsFirstHalf() async throws {
        let full = tempDir.appendingPathComponent("full.flac")
        let half = tempDir.appendingPathComponent("half.flac")
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            let file = try AVAudioFile(forWriting: full, settings: [
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200)!
            buffer.frameLength = 88_200
            for frame in 0..<88_200 {
                buffer.floatChannelData![0][frame] = Float.random(in: -0.5...0.5)
            }
            try file.write(from: buffer)
        }
        let data = try Data(contentsOf: full)

        for (kept, target) in [
            (data.count / 2, ShelfFormat.m4a), (data.count / 2, .flac),
            (data.count - 200, .m4a), (data.count - 200, .flac),
        ] {
            try data.prefix(kept).write(to: half)
            do {
                _ = try await ShelfConverter.convert(half, to: target) { _ in }
                XCTFail("Expected FLAC cut to \(kept) bytes to fail with .unreadable for \(target)")
            } catch let error as ShelfConverter.Failure {
                XCTAssertEqual(error, .unreadable)
            }
        }
        XCTAssertEqual(try folderContents(tempDir), ["full.flac", "half.flac"])

        let output = try await ShelfConverter.convert(full, to: .m4a) { _ in }
        let converted = try AVAudioFile(forReading: output)
        XCTAssertEqual(Double(converted.length) / converted.fileFormat.sampleRate, 2, accuracy: 0.1)
    }

    func testTruncatedWAVFailsUnlessItsLengthIsUnknown() async throws {
        func wav(statedBytes: UInt32, actualBytes: Int) -> Data {
            func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
            func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
            var data = Data("RIFF".utf8) + le32(statedBytes == .max ? .max : statedBytes + 36) + Data("WAVEfmt ".utf8) + le32(16)
            data += le16(1) + le16(1) + le32(8_000) + le32(16_000) + le16(2) + le16(16)
            return data + Data("data".utf8) + le32(statedBytes) + Data(repeating: 1, count: actualBytes)
        }
        let cut = tempDir.appendingPathComponent("cut.wav")
        for (stated, target) in [
            (UInt32(32_000), ShelfFormat.m4a), (32_000, .flac),
            (3 << 30, .m4a), (3 << 30, .flac),
        ] {
            try wav(statedBytes: stated, actualBytes: 16_000).write(to: cut)
            do {
                _ = try await ShelfConverter.convert(cut, to: target) { _ in }
                XCTFail("Expected truncated WAV to fail with .unreadable for \(target)")
            } catch let error as ShelfConverter.Failure {
                XCTAssertEqual(error, .unreadable)
            }
        }

        // Programs that stream a WAV can't know its length, so they state the largest one.
        let streamed = tempDir.appendingPathComponent("streamed.wav")
        try wav(statedBytes: .max, actualBytes: 16_000).write(to: streamed)
        let whole = tempDir.appendingPathComponent("whole.wav")
        try wav(statedBytes: 16_000, actualBytes: 16_000).write(to: whole)
        for source in [streamed, whole] {
            let output = try await ShelfConverter.convert(source, to: .flac) { _ in }
            XCTAssertEqual(try AVAudioFile(forReading: output).length, 8_000, source.lastPathComponent)
        }
    }

    func testVariableBitrateMP3KeepsItsEnding() async throws {
        // macOS can't write MP3, so build one from silent frames: 100 at 320 kbps, then 300 at 32 kbps.
        // Guessing the length from the first frame's bitrate gives 3.4 seconds instead of 10.4.
        func silentFrame(bitrateIndex: UInt8, kbps: Int) -> Data {
            Data([0xFF, 0xFB, bitrateIndex << 4, 0xC0]) + Data(count: 144 * kbps * 1000 / 44_100 - 4)
        }
        var mp3 = Data()
        for _ in 0..<100 { mp3 += silentFrame(bitrateIndex: 14, kbps: 320) }
        for _ in 0..<300 { mp3 += silentFrame(bitrateIndex: 1, kbps: 32) }
        let source = tempDir.appendingPathComponent("song.mp3")
        try mp3.write(to: source)

        for target in [ShelfFormat.m4a, .flac] {
            let output = try await ShelfConverter.convert(source, to: target) { _ in }
            let converted = try AVAudioFile(forReading: output)
            let seconds = Double(converted.length) / converted.processingFormat.sampleRate
            XCTAssertEqual(seconds, 400 * 1152 / 44_100, accuracy: 0.1, "\(target)")
        }
    }

    func testTenChannelWAVToFLACReportsUnsupported() async throws {
        let source = tempDir.appendingPathComponent("ten-channel.wav")
        do {
            let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 10)!
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16_000,
                interleaved: false,
                channelLayout: layout
            )
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000.0,
                AVNumberOfChannelsKey: 10,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
                AVChannelLayoutKey: Data(bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size),
            ]
            let file = try AVAudioFile(
                forWriting: source,
                settings: settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
            buffer.frameLength = 1600
            try file.write(from: buffer)
        }

        do {
            _ = try await ShelfConverter.convert(source, to: .flac) { _ in }
            XCTFail("Expected ten-channel WAV to FLAC to fail")
        } catch let error as ShelfConverter.Failure {
            XCTAssertEqual(error, .unsupported)
            XCTAssertEqual(error.errorDescription, "Mochi can't convert this file")
        }
        XCTAssertEqual(try folderContents(tempDir), ["ten-channel.wav"])
    }

    func testStorageErrorDetection() {
        let storageErrors: [Error] = [
            NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError),
            NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError),
            NSError(domain: NSCocoaErrorDomain, code: NSFileWriteVolumeReadOnlyError),
            NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)),
            NSError(domain: NSPOSIXErrorDomain, code: Int(EDQUOT)),
            NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
            NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)),
            NSError(domain: NSPOSIXErrorDomain, code: Int(EROFS)),
            NSError(domain: AVFoundationErrorDomain, code: AVError.Code.diskFull.rawValue),
            NSError(
                domain: AVFoundationErrorDomain,
                code: AVError.Code.exportFailed.rawValue,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))]
            ),
            NSError(
                domain: AVFoundationErrorDomain,
                code: AVError.Code.exportFailed.rawValue,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteVolumeReadOnlyError)]
            ),
        ]
        for error in storageErrors {
            XCTAssertTrue(ShelfConverter.isStorageError(error), "Expected storage error for \(error)")
        }

        let nonStorageErrors: [Error] = [
            NSError(domain: AVFoundationErrorDomain, code: AVError.Code.decodeFailed.rawValue),
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError),
            NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT)),
        ]
        for error in nonStorageErrors {
            XCTAssertFalse(ShelfConverter.isStorageError(error), "Expected non-storage error for \(error)")
        }
    }

    // MARK: - Helpers

    private nonisolated final class ProgressRecorder: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: [Double]())

        func record(_ value: Double) {
            state.withLock { $0.append(value) }
        }

        var values: [Double] {
            state.withLock { $0 }
        }
    }

    private func assertValidProgress(_ values: [Double], expectsCompletion: Bool, file: StaticString = #filePath, line: UInt = #line) {
        var previous = -Double.infinity
        for value in values {
            XCTAssertGreaterThanOrEqual(value, 0, file: file, line: line)
            XCTAssertLessThanOrEqual(value, 1, file: file, line: line)
            XCTAssertGreaterThanOrEqual(value, previous, "Progress went backwards", file: file, line: line)
            previous = value
        }
        if expectsCompletion {
            XCTAssertEqual(values.last, 1, file: file, line: line)
        }
    }

    private func folderContents(_ dir: URL) throws -> Set<String> {
        let items = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        return Set(items)
    }

    private func makeSolidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.clear(rect)
        ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
        ctx.fill(rect)
        return ctx.makeImage()!
    }

    private func makeGradientImage(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8((x * 3 + y * 5) & 0xff)
                pixels[offset + 1] = UInt8((x * 7 ^ y * 11) & 0xff)
                pixels[offset + 2] = UInt8((x * 13 + y * 17) & 0xff)
                pixels[offset + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    private func writeImage(
        _ image: CGImage,
        to url: URL,
        type: UTType,
        properties: [CFString: Any]? = nil
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw NSError(domain: "ShelfConverterTests", code: 1)
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary?)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "ShelfConverterTests", code: 2)
        }
    }

    private struct ImageInfo {
        let type: String?
        let width: Int?
        let height: Int?
        let orientation: Int?
        let tiffOrientation: Int?
    }

    private func readImageInfo(at url: URL) throws -> ImageInfo {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw NSError(domain: "ShelfConverterTests", code: 3)
        }
        let type = CGImageSourceGetType(source) as String?
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        return ImageInfo(
            type: type,
            width: (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            height: (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            orientation: (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue,
            tiffOrientation: (tiff?[kCGImagePropertyTIFFOrientation] as? NSNumber)?.intValue
        )
    }

    private func centerPixelRGB(at url: URL) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NSError(domain: "ShelfConverterTests", code: 4)
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: -(image.width / 2), y: -(image.height / 2), width: image.width, height: image.height))
        return (pixel[0], pixel[1], pixel[2])
    }

    private func makeWAV(at url: URL, duration: Double, sampleRate: Double = 16_000) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCount = AVAudioFrameCount(duration * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        let samples = buffer.floatChannelData![0]
        for i in 0..<Int(frameCount) {
            samples[i] = Float(sin(2.0 * .pi * 440.0 * Double(i) / sampleRate)) * 0.25
        }
        try file.write(from: buffer)
    }

    private func audioDuration(at url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }

    private func makeSilentMOV(
        at url: URL,
        codec: AVVideoCodecType,
        width: Int,
        height: Int,
        duration: Double,
        transform: CGAffineTransform = .identity
    ) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let fps = 10
        let totalFrames = max(1, Int((duration * Double(fps)).rounded()))
        for frame in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32ARGB, nil, &pixelBuffer)
            guard let buffer = pixelBuffer else {
                throw NSError(domain: "ShelfConverterTests", code: 5)
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, 0x80, CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let pts = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
            adaptor.append(buffer, withPresentationTime: pts)
        }
        input.markAsFinished()

        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()
        if writer.status != .completed {
            throw writer.error ?? NSError(domain: "ShelfConverterTests", code: 6)
        }
    }

    private func readCompressedVideoSamples(from asset: AVURLAsset) async throws -> [Data] {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var packets: [Data] = []
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var totalLength = 0
            var pointer: UnsafeMutablePointer<CChar>?
            let status = CMBlockBufferGetDataPointer(
                block,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &totalLength,
                dataPointerOut: &pointer
            )
            XCTAssertEqual(status, kCMBlockBufferNoErr)
            if let pointer, totalLength > 0 {
                packets.append(Data(bytes: pointer, count: totalLength))
            }
        }
        XCTAssertEqual(reader.status, .completed)
        return packets
    }

    private func muxMOV(
        video: URL,
        audio: URL,
        to output: URL,
        videoTransform: CGAffineTransform = .identity
    ) async throws {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)

        let videoTrack = try await videoAsset.loadTracks(withMediaType: .video)[0]
        let videoDuration = try await videoAsset.load(.duration)
        let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try compVideo.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoTrack, at: .zero)
        compVideo.preferredTransform = videoTransform

        let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio)[0]
        let audioDuration = try await audioAsset.load(.duration)
        let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
        let rangeDuration = min(videoDuration, audioDuration)
        try compAudio.insertTimeRange(CMTimeRange(start: .zero, duration: rangeDuration), of: audioTrack, at: .zero)

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw NSError(domain: "ShelfConverterTests", code: 7)
        }
        try await exporter.export(to: output, as: .mov)
    }
}
