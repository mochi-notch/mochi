import AVFoundation
import CoreGraphics
import CoreMedia
import Darwin
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

nonisolated enum ShelfConverter {
    enum Failure: LocalizedError {
        case missing
        case unreadable
        case unsupported
        case noSound
        case cannotSave

        var errorDescription: String? {
            switch self {
            case .missing:
                String(localized: "This file has moved or been deleted")
            case .unreadable:
                String(localized: "Mochi can't read this file")
            case .unsupported:
                String(localized: "Mochi can't convert this file")
            case .noSound:
                String(localized: "This video has no sound")
            case .cannotSave:
                String(localized: "Mochi can't save in this file's folder")
            }
        }
    }

    private static let maxUniqueAttempts = 10_000

    // @concurrent keeps decoding and encoding off the caller's actor (usually MainActor).
    @concurrent static func convert(
        _ source: URL,
        to format: ShelfFormat,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()

        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw Failure.missing
        }
        guard !isDirectory.boolValue else {
            throw Failure.unreadable
        }
        guard let kind = ShelfFileKind.of(source) else {
            throw Failure.unreadable
        }
        // Fail now rather than after converting a long video.
        guard fm.isWritableFile(atPath: source.deletingLastPathComponent().path) else {
            throw Failure.cannotSave
        }

        guard kind != .audio || !isCutOffWAV(source) else {
            throw Failure.unreadable
        }

        let tempDir: URL
        do {
            tempDir = try fm.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: source,
                create: true
            )
        } catch {
            if isStorageError(error) {
                throw Failure.cannotSave
            }
            throw Failure.unsupported
        }
        defer { try? fm.removeItem(at: tempDir) }

        let tempOutput = tempDir.appendingPathComponent("output.\(format.fileExtension)")
        let tracker = ProgressTracker(progress)

        switch (kind, format) {
        case (.photo, .jpeg), (.photo, .png), (.photo, .heic):
            try convertPhoto(source, to: format, output: tempOutput)
        case (.video, .mp4):
            try await convertVideoToMP4(source, tempDir: tempDir, output: tempOutput, tracker: tracker)
        case (.video, .m4a), (.audio, .m4a):
            try await convertToM4A(source, kind: kind, output: tempOutput, tracker: tracker)
        case (.audio, .flac):
            try convertToFLAC(source, output: tempOutput, tracker: tracker)
        default:
            throw Failure.unreadable
        }

        try Task.checkCancellation()
        try await verifyOutput(tempOutput, format: format)
        try Task.checkCancellation()

        let destination = try moveWithUniqueName(
            from: tempOutput,
            toDirectory: source.deletingLastPathComponent(),
            baseName: source.deletingPathExtension().lastPathComponent,
            fileExtension: format.fileExtension
        )
        tracker.report(1)
        return destination
    }

    // MARK: - Photos

    private static func convertPhoto(_ source: URL, to format: ShelfFormat, output: URL) throws {
        try Task.checkCancellation()

        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              CGImageSourceGetCount(imageSource) > 0 else {
            throw Failure.unreadable
        }

        let primaryIndex = CGImageSourceGetPrimaryImageIndex(imageSource)
        // Decode and check status before reading properties: calling CopyPropertiesAtIndex
        // first makes ImageIO on macOS 26 report .statusComplete for truncated JPEGs.
        let fullDecodeOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let fullImage = CGImageSourceCreateImageAtIndex(imageSource, primaryIndex, fullDecodeOptions as CFDictionary),
              CGImageSourceGetStatus(imageSource) == .statusComplete,
              CGImageSourceGetStatusAtIndex(imageSource, primaryIndex) == .statusComplete else {
            throw Failure.unreadable
        }
        // ImageIO's PNG decoder reports .statusComplete even on truncated files, so verify the IEND chunk.
        if CGImageSourceGetType(imageSource) as String? == UTType.png.identifier,
           !hasCompletePNGChunks(at: source) {
            throw Failure.unreadable
        }

        var properties = (CGImageSourceCopyPropertiesAtIndex(imageSource, primaryIndex, nil) as? [CFString: Any]) ?? [:]

        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let decoded: CGImage
        if orientation == 1 {
            decoded = fullImage
        } else {
            let maxPixelSize = try primaryMaxPixelSize(in: imageSource, index: primaryIndex, properties: properties)
            let decodeOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            guard let upright = CGImageSourceCreateThumbnailAtIndex(imageSource, primaryIndex, decodeOptions as CFDictionary),
                  CGImageSourceGetStatus(imageSource) == .statusComplete,
                  CGImageSourceGetStatusAtIndex(imageSource, primaryIndex) == .statusComplete else {
                throw Failure.unreadable
            }
            decoded = upright
        }

        try Task.checkCancellation()

        let imageToWrite: CGImage
        if format == .jpeg && hasAlpha(decoded) {
            imageToWrite = try flattenedOnWhite(decoded)
        } else {
            imageToWrite = decoded
        }

        // Pixels are now baked upright, so reset orientation in both dictionaries while preserving all other metadata.
        properties[kCGImagePropertyOrientation] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        if format == .jpeg || format == .heic {
            properties[kCGImageDestinationLossyCompressionQuality] = 0.9
        }

        let utType: UTType
        switch format {
        case .jpeg: utType = .jpeg
        case .png: utType = .png
        case .heic: utType = .heic
        default: throw Failure.unreadable
        }

        try Task.checkCancellation()

        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, utType.identifier as CFString, 1, nil) else {
            throw Failure.cannotSave
        }
        CGImageDestinationAddImage(destination, imageToWrite, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw Failure.cannotSave
        }
    }

    private static func primaryMaxPixelSize(
        in source: CGImageSource,
        index: Int,
        properties: [CFString: Any]
    ) throws -> Int {
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let maxSide = max(width, height)
        if maxSide > 0 {
            return maxSide
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else {
            throw Failure.unreadable
        }
        let fallbackMax = max(image.width, image.height)
        guard fallbackMax > 0 else {
            throw Failure.unreadable
        }
        return fallbackMax
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            false
        case .premultipliedLast, .premultipliedFirst, .last, .first, .alphaOnly:
            true
        @unknown default:
            false
        }
    }

    private static func flattenedOnWhite(_ image: CGImage) throws -> CGImage {
        let width = image.width
        let height = image.height

        let targetSpace: CGColorSpace
        if let cs = image.colorSpace, cs.supportsOutput, cs.model == .rgb || cs.model == .monochrome {
            targetSpace = cs
        } else if let srgb = CGColorSpace(name: CGColorSpace.sRGB) {
            targetSpace = srgb
        } else {
            targetSpace = CGColorSpaceCreateDeviceRGB()
        }

        let bitmapInfo: UInt32 = targetSpace.model == .monochrome
            ? CGImageAlphaInfo.none.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue

        let preferredDepth = (image.bitsPerComponent >= 16 && targetSpace.model == .rgb) ? 16 : 8
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: preferredDepth,
            bytesPerRow: 0,
            space: targetSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: targetSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )

        guard let ctx = context else {
            throw Failure.unreadable
        }

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if ctx.colorSpace?.model == .monochrome {
            ctx.setFillColor(gray: 1, alpha: 1)
        } else {
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        }
        ctx.fill(rect)
        ctx.draw(image, in: rect)

        guard let flattened = ctx.makeImage() else {
            throw Failure.unreadable
        }
        return flattened
    }

    // MARK: - Video & Audio Export

    private static func convertVideoToMP4(
        _ source: URL,
        tempDir: URL,
        output: URL,
        tracker: ProgressTracker
    ) async throws {
        let asset = AVURLAsset(url: source)
        let videoTracks: [AVAssetTrack]
        let audioTracks: [AVAssetTrack]
        let isH264: Bool
        let isAAC: Bool
        do {
            videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty else {
                throw Failure.unreadable
            }
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
            isH264 = try await allTracks(videoTracks, use: kCMVideoCodecType_H264)
            if audioTracks.isEmpty {
                isAAC = true
            } else {
                isAAC = try await allTracks(audioTracks, use: kAudioFormatMPEG4AAC)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as Failure {
            throw error
        } catch {
            throw Task.isCancelled ? CancellationError() : Failure.unreadable
        }

        // Always copy H.264 video without re-encoding. When sound isn't AAC (such as uncompressed
        // PCM from a camera), transcode only the sound to M4A and remux it with the original video.
        if isH264 {
            if isAAC {
                let canPassthrough = await AVAssetExportSession.compatibility(
                    ofExportPreset: AVAssetExportPresetPassthrough,
                    with: asset,
                    outputFileType: .mp4
                )
                let preset = canPassthrough ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
                try await runExport(asset: asset, preset: preset, fileType: .mp4, output: output, tracker: tracker)
                return
            }

            let tempAudio = tempDir.appendingPathComponent("audio.m4a")
            try await runExport(
                asset: asset,
                preset: AVAssetExportPresetAppleM4A,
                fileType: .m4a,
                output: tempAudio,
                tracker: tracker,
                progressRange: 0...0.5
            )
            if let composition = await makeRemuxComposition(videoTracks: videoTracks, audioURL: tempAudio),
               await AVAssetExportSession.compatibility(
                   ofExportPreset: AVAssetExportPresetPassthrough,
                   with: composition,
                   outputFileType: .mp4
               ) {
                try await runExport(
                    asset: composition,
                    preset: AVAssetExportPresetPassthrough,
                    fileType: .mp4,
                    output: output,
                    tracker: tracker,
                    progressRange: 0.5...0.99
                )
                return
            }
            try Task.checkCancellation()
            try await runExport(
                asset: asset,
                preset: AVAssetExportPresetHighestQuality,
                fileType: .mp4,
                output: output,
                tracker: tracker,
                progressRange: 0.5...0.99
            )
            return
        }

        try await runExport(
            asset: asset,
            preset: AVAssetExportPresetHighestQuality,
            fileType: .mp4,
            output: output,
            tracker: tracker
        )
    }

    private static func makeRemuxComposition(
        videoTracks: [AVAssetTrack],
        audioURL: URL
    ) async -> AVMutableComposition? {
        let composition = AVMutableComposition()
        do {
            for videoTrack in videoTracks {
                let timeRange = try await videoTrack.load(.timeRange)
                let transform = try await videoTrack.load(.preferredTransform)
                guard let mutableVideo = composition.addMutableTrack(
                    withMediaType: .video,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) else {
                    return nil
                }
                let insertAt = timeRange.start.isValid && timeRange.start >= .zero ? timeRange.start : .zero
                try mutableVideo.insertTimeRange(timeRange, of: videoTrack, at: insertAt)
                mutableVideo.preferredTransform = transform
            }
            let audioAsset = AVURLAsset(url: audioURL)
            let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
            guard !audioTracks.isEmpty else { return nil }
            for audioTrack in audioTracks {
                let timeRange = try await audioTrack.load(.timeRange)
                guard let mutableAudio = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) else {
                    return nil
                }
                let insertAt = timeRange.start.isValid && timeRange.start >= .zero ? timeRange.start : .zero
                try mutableAudio.insertTimeRange(timeRange, of: audioTrack, at: insertAt)
            }
            return composition
        } catch {
            return nil
        }
    }

    private static func allTracks(_ tracks: [AVAssetTrack], use codec: FourCharCode) async throws -> Bool {
        for track in tracks {
            let descriptions = try await track.load(.formatDescriptions)
            guard !descriptions.isEmpty,
                  descriptions.allSatisfy({ CMFormatDescriptionGetMediaSubType($0) == codec }) else { return false }
        }
        return true
    }

    private static func convertToM4A(
        _ source: URL,
        kind: ShelfFileKind,
        output: URL,
        tracker: ProgressTracker
    ) async throws {
        // Without this the length of a variable-bitrate MP3 is a guess, and the export can lose its ending.
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let audioTracks: [AVAssetTrack]
        do {
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Task.isCancelled ? CancellationError() : Failure.unreadable
        }
        guard !audioTracks.isEmpty else {
            throw kind == .video ? Failure.noSound : Failure.unreadable
        }
        let sourceFile = kind == .audio ? try? AVAudioFile(forReading: source) : nil
        if let sourceFile, sourceFile.length <= 0 {
            throw Failure.unreadable
        }

        try await runExport(asset: asset, preset: AVAssetExportPresetAppleM4A, fileType: .m4a, output: output, tracker: tracker)

        if let sourceFile {
            try requireWholeAudio(of: sourceFile, in: output)
        }
    }

    /// A cut-off FLAC or MP3 can state its full length, and the export then stops early without an error.
    /// Only reading the source to its end shows that.
    private static func requireWholeAudio(of source: AVAudioFile, in output: URL) throws {
        let seconds = Double(try readToEnd(source)) / source.processingFormat.sampleRate
        guard let converted = try? AVAudioFile(forReading: output),
              Double(converted.length) / converted.processingFormat.sampleRate >= seconds - 0.05 else {
            throw Failure.unreadable
        }
    }

    /// macOS plays a cut-off WAV as if it were just shorter, so compare the audio size it states with the file.
    private static func isCutOffWAV(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let fileSize = try? file.seekToEnd() else { return false }

        func read(_ count: Int, at offset: UInt64) -> [UInt8]? {
            guard (try? file.seek(toOffset: offset)) != nil,
                  let data = try? file.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        }
        guard let riff = read(12, at: 0),
              riff[0..<4].elementsEqual("RIFF".utf8), riff[8..<12].elementsEqual("WAVE".utf8) else { return false }

        var offset: UInt64 = 12
        while let chunk = read(8, at: offset) {
            let size = chunk[4..<8].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            if chunk[0..<4].elementsEqual("data".utf8) {
                // Programs that stream a WAV can't know its size, so they state about 2 or 4 GB.
                let isUnknown = (0x7FFF_0000...0x8000_FFFF).contains(size) || size >= 0xFFFF_0000
                // Some programs count their header too, so allow a few bytes.
                return !isUnknown && offset + 8 + size > fileSize + 64
            }
            offset += 8 + size + size % 2
        }
        return false
    }

    /// Reads the rest of `input`, passing on each buffer, and throws if the file ends before it should.
    @discardableResult
    private static func readToEnd(
        _ input: AVAudioFile,
        onBuffer: (AVAudioPCMBuffer) throws -> Void = { _ in }
    ) throws -> AVAudioFramePosition {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 65_536) else {
            throw Failure.unreadable
        }
        var framesRead: AVAudioFramePosition = 0
        while input.framePosition < input.length {
            try Task.checkCancellation()
            do {
                try input.read(into: buffer)
            } catch {
                throw Failure.unreadable
            }
            if buffer.frameLength == 0 { break }
            framesRead += AVAudioFramePosition(buffer.frameLength)
            try Task.checkCancellation()
            try onBuffer(buffer)
        }
        // MP3 frame counts from AVAudioFile are estimates, so only require exact length for other formats.
        let isMP3 = input.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEGLayer3
        guard framesRead > 0, isMP3 || input.framePosition >= input.length else {
            throw Failure.unreadable
        }
        return framesRead
    }

    private static func runExport(
        asset: AVAsset,
        preset: String,
        fileType: AVFileType,
        output: URL,
        tracker: ProgressTracker,
        progressRange: ClosedRange<Double> = 0...0.99
    ) async throws {
        try Task.checkCancellation()

        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw Failure.unreadable
        }

        let lower = progressRange.lowerBound
        let span = progressRange.upperBound - lower
        let progressTask = Task {
            for await state in session.states(updateInterval: 0.1) {
                if case .exporting(let exportProgress) = state {
                    tracker.report(min(0.99, lower + span * exportProgress.fractionCompleted))
                }
            }
        }
        defer { progressTask.cancel() }

        do {
            try await withTaskCancellationHandler {
                try await session.export(to: output, as: fileType)
            } onCancel: {
                session.cancelExport()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled || isExportCancelledError(error) {
                throw CancellationError()
            }
            if isStorageError(error) {
                throw Failure.cannotSave
            }
            throw Failure.unreadable
        }

        try Task.checkCancellation()
    }

    // MARK: - FLAC

    private static func convertToFLAC(
        _ source: URL,
        output: URL,
        tracker: ProgressTracker
    ) throws {
        try Task.checkCancellation()

        let input: AVAudioFile
        do {
            input = try AVAudioFile(forReading: source)
        } catch {
            throw Failure.unreadable
        }

        let format = input.processingFormat
        let totalFrames = input.length
        guard totalFrames > 0 else {
            throw Failure.unreadable
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatFLAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderBitDepthHintKey: 24,
        ]

        let outputFile: AVAudioFile
        do {
            outputFile = try AVAudioFile(
                forWriting: output,
                settings: settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
        } catch {
            if isStorageError(error) {
                throw Failure.cannotSave
            }
            throw Failure.unsupported
        }

        try readToEnd(input) { buffer in
            do {
                try outputFile.write(from: buffer)
            } catch {
                throw isStorageError(error) ? Failure.cannotSave : Failure.unsupported
            }
            tracker.report(min(0.99, Double(input.framePosition) / Double(totalFrames)))
        }

        try Task.checkCancellation()
        // Returning releases outputFile so Core Audio flushes its header before moveItem runs.
    }

    // MARK: - Output Verification

    private static func verifyOutput(_ url: URL, format: ShelfFormat) async throws {
        switch format {
        case .jpeg, .png, .heic:
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else {
                throw Failure.unreadable
            }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
            guard CGImageSourceCreateImageAtIndex(source, index, options as CFDictionary) != nil,
                  CGImageSourceGetStatus(source) == .statusComplete,
                  CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else {
                throw Failure.unreadable
            }
            if format == .png, !hasCompletePNGChunks(at: url) {
                throw Failure.unreadable
            }
        case .m4a, .flac:
            do {
                let file = try AVAudioFile(forReading: url)
                guard file.length > 0 else {
                    throw Failure.unreadable
                }
            } catch let error as Failure {
                throw error
            } catch {
                throw Failure.unreadable
            }
        case .mp4:
            let asset = AVURLAsset(url: url)
            do {
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                let duration = try await asset.load(.duration)
                guard !videoTracks.isEmpty, duration.seconds > 0 else {
                    throw Failure.unreadable
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as Failure {
                throw error
            } catch {
                throw Task.isCancelled ? CancellationError() : Failure.unreadable
            }
        }
    }

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let pngIENDType: [UInt8] = [0x49, 0x45, 0x4E, 0x44] // "IEND"

    private static func hasCompletePNGChunks(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count >= pngSignature.count,
              data.starts(with: pngSignature) else {
            return false
        }
        var offset = pngSignature.count
        let total = data.count
        while offset + 12 <= total {
            let length = (Int(data[offset]) << 24)
                | (Int(data[offset + 1]) << 16)
                | (Int(data[offset + 2]) << 8)
                | Int(data[offset + 3])
            guard length >= 0, length <= total - offset - 12 else { return false }
            let typeStart = offset + 4
            let isIEND = data[typeStart] == pngIENDType[0]
                && data[typeStart + 1] == pngIENDType[1]
                && data[typeStart + 2] == pngIENDType[2]
                && data[typeStart + 3] == pngIENDType[3]
            if isIEND {
                return length == 0
            }
            offset += 12 + length
        }
        return false
    }

    // MARK: - File Placement & Errors

    /// Moves a file without replacing one that exists. Returns 0 or an errno.
    typealias Rename = @Sendable (_ from: URL, _ to: URL) -> Int32

    static let exclusiveRename: Rename = { from, to in
        renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
    }

    static func moveWithUniqueName(
        from tempOutput: URL,
        toDirectory directory: URL,
        baseName: String,
        fileExtension: String,
        rename: Rename = exclusiveRename
    ) throws -> URL {
        for attempt in 1...maxUniqueAttempts {
            try Task.checkCancellation()
            let name = attempt == 1 ? baseName : "\(baseName) \(attempt)"
            let destination = directory.appendingPathComponent("\(name).\(fileExtension)")
            switch rename(tempOutput, destination) {
            case 0:
                return destination
            case EEXIST:
                continue
            case ENOTSUP, EINVAL:
                // exFAT and some network drives have no exclusive rename.
                if try claimAndReplace(destination, with: tempOutput) {
                    return destination
                }
            default:
                throw Failure.cannotSave
            }
        }
        throw Failure.cannotSave
    }

    /// Claims a free name with an empty file, then puts the finished file in its place in one step, so the name
    /// never holds a partial file. Returns `false` if the name is taken. Never touches a file it didn't make.
    private static func claimAndReplace(_ destination: URL, with file: URL) throws -> Bool {
        let descriptor = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard descriptor >= 0 else {
            if errno == EEXIST { return false }
            throw Failure.cannotSave
        }
        defer { close(descriptor) }

        func isStillOurs() -> Bool {
            var ours = stat()
            var current = stat()
            return fstat(descriptor, &ours) == 0
                && lstat(destination.path, &current) == 0
                && ours.st_dev == current.st_dev
                && ours.st_ino == current.st_ino
                && current.st_size == 0
        }
        guard isStillOurs() else { return false }
        if Darwin.rename(file.path, destination.path) == 0 {
            return true
        }
        if isStillOurs() {
            unlink(destination.path)
        }
        throw Failure.cannotSave
    }

    static func isStorageError(_ error: Error) -> Bool {
        let nsError = error as NSError
        switch nsError.domain {
        case NSCocoaErrorDomain:
            if [
                NSFileWriteOutOfSpaceError,
                NSFileWriteNoPermissionError,
                NSFileWriteVolumeReadOnlyError,
            ].contains(nsError.code) {
                return true
            }
        case NSPOSIXErrorDomain:
            if [Int(ENOSPC), Int(EDQUOT), Int(EACCES), Int(EPERM), Int(EROFS)].contains(nsError.code) {
                return true
            }
        case AVFoundationErrorDomain:
            if nsError.code == AVError.Code.diskFull.rawValue {
                return true
            }
        default:
            break
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
           isStorageError(underlying) {
            return true
        }
        if let multiple = nsError.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError],
           multiple.contains(where: { isStorageError($0) }) {
            return true
        }
        return false
    }

    private static func isExportCancelledError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == AVFoundationErrorDomain && nsError.code == AVError.Code.operationCancelled.rawValue {
            return true
        }
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isExportCancelledError(underlying)
        }
        return false
    }

    private nonisolated final class ProgressTracker: Sendable {
        private let highest = OSAllocatedUnfairLock(initialState: -1.0)
        private let handler: @Sendable (Double) -> Void

        init(_ handler: @escaping @Sendable (Double) -> Void) {
            self.handler = handler
        }

        func report(_ value: Double) {
            guard value.isFinite else { return }
            let clamped = min(1, max(0, value))
            let shouldEmit = highest.withLock { current -> Bool in
                guard clamped > current else { return false }
                current = clamped
                return true
            }
            if shouldEmit {
                handler(clamped)
            }
        }
    }
}
