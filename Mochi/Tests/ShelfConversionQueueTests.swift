import Combine
import Foundation
import os
import XCTest
@testable import Mochi

@MainActor
final class ShelfConversionQueueTests: XCTestCase {
    private var cancellables: Set<AnyCancellable> = []

    override func tearDown() {
        cancellables.removeAll()
        super.tearDown()
    }

    // MARK: - Helpers

    private nonisolated final class FakeConverter: Sendable {
        struct Entry {
            let url: URL
            let format: ShelfFormat
            let progress: @Sendable (Double) -> Void
        }

        private struct State {
            var started: [URL] = []
            var entries: [URL: Entry] = [:]
            var continuations: [URL: CheckedContinuation<URL, Error>] = [:]
            var cancelled: Set<URL> = []
            var active = 0
            var peakActive = 0
            var startWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
            var urlStartWaiters: [URL: CheckedContinuation<Void, Never>] = [:]
            var cancelWaiters: [URL: CheckedContinuation<Void, Never>] = [:]
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func convert(
            _ url: URL,
            to format: ShelfFormat,
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> URL {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                        state.started.append(url)
                        state.entries[url] = Entry(url: url, format: format, progress: progress)
                        state.continuations[url] = continuation
                        state.active += 1
                        state.peakActive = max(state.peakActive, state.active)
                        var toResume: [CheckedContinuation<Void, Never>] = []
                        if let urlWaiter = state.urlStartWaiters.removeValue(forKey: url) {
                            toResume.append(urlWaiter)
                        }
                        state.startWaiters.removeAll { waiter in
                            if state.started.count >= waiter.count {
                                toResume.append(waiter.continuation)
                                return true
                            }
                            return false
                        }
                        return toResume
                    }
                    for waiter in ready {
                        waiter.resume()
                    }
                }
            } onCancel: {
                let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
                    state.cancelled.insert(url)
                    return state.cancelWaiters.removeValue(forKey: url)
                }
                waiter?.resume()
            }
        }

        var startedURLs: [URL] {
            state.withLock { $0.started }
        }

        var activeCount: Int {
            state.withLock { $0.active }
        }

        var peakActiveCount: Int {
            state.withLock { $0.peakActive }
        }

        func lastFormat(for url: URL) -> ShelfFormat? {
            state.withLock { $0.entries[url]?.format }
        }

        func startedCount(for url: URL) -> Int {
            state.withLock { state in
                state.started.filter { $0 == url }.count
            }
        }

        func progressHandler(for url: URL) -> (@Sendable (Double) -> Void)? {
            state.withLock { $0.entries[url]?.progress }
        }

        func waitForStartedCount(_ count: Int) async {
            await withCheckedContinuation { continuation in
                let shouldResume = state.withLock { state -> Bool in
                    if state.started.count >= count {
                        return true
                    }
                    state.startWaiters.append((count, continuation))
                    return false
                }
                if shouldResume {
                    continuation.resume()
                }
            }
        }

        func waitForStart(of url: URL) async {
            await withCheckedContinuation { continuation in
                let shouldResume = state.withLock { state -> Bool in
                    if state.continuations[url] != nil || state.started.contains(url) {
                        return true
                    }
                    state.urlStartWaiters[url] = continuation
                    return false
                }
                if shouldResume {
                    continuation.resume()
                }
            }
        }

        func waitForCancellation(of url: URL) async {
            await withCheckedContinuation { continuation in
                let shouldResume = state.withLock { state -> Bool in
                    if state.cancelled.contains(url) {
                        return true
                    }
                    state.cancelWaiters[url] = continuation
                    return false
                }
                if shouldResume {
                    continuation.resume()
                }
            }
        }

        func succeed(_ url: URL, output: URL) {
            let continuation = state.withLock { state -> CheckedContinuation<URL, Error>? in
                guard let cont = state.continuations.removeValue(forKey: url) else { return nil }
                state.active -= 1
                return cont
            }
            continuation?.resume(returning: output)
        }

        func fail(_ url: URL, error: Error) {
            let continuation = state.withLock { state -> CheckedContinuation<URL, Error>? in
                guard let cont = state.continuations.removeValue(forKey: url) else { return nil }
                state.active -= 1
                return cont
            }
            continuation?.resume(throwing: error)
        }

        func cancelAllPending() {
            let pending = state.withLock { state -> [CheckedContinuation<URL, Error>] in
                let all = Array(state.continuations.values)
                state.continuations.removeAll()
                state.active = 0
                return all
            }
            for cont in pending {
                cont.resume(throwing: CancellationError())
            }
        }
    }

    private func makeStore(isVolumeMounted: @escaping (String) -> Bool = { _ in true }) -> FileShelfStore {
        FileShelfStore(storeURL: nil, isVolumeMounted: isVolumeMounted)
    }

    private func makeURL(_ name: String) -> URL {
        URL(fileURLWithPath: "/tmp/mochi-queue-tests/\(name)").standardizedFileURL
    }

    private func item(for url: URL, in store: FileShelfStore) -> FileShelfStore.Item {
        store.items.first { $0.path == url.standardizedFileURL.path }!
    }

    private func waitForCondition(
        description: String = "condition",
        timeout: TimeInterval = 5,
        _ predicate: @escaping @MainActor () -> Bool,
        observing publishers: [AnyPublisher<Void, Never>]
    ) async {
        if predicate() { return }
        let exp = expectation(description: description)
        var fulfilled = false
        var tokens: [AnyCancellable] = []

        func check() {
            if !fulfilled && predicate() {
                fulfilled = true
                exp.fulfill()
            }
        }

        for publisher in publishers {
            publisher
                .sink { _ in
                    Task { @MainActor in check() }
                }
                .store(in: &tokens)
        }
        check()
        await fulfillment(of: [exp], timeout: timeout)
        tokens.removeAll()
    }

    private func flushMainActor() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    // MARK: - Required Tests

    func testFinishedFilesArriveFirstInOrderAndSelected() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let existing = makeURL("existing.pdf")
        let a = makeURL("a.png")
        let b = makeURL("b.png")
        let c = makeURL("c.png")
        store.add([existing])
        store.add([a, b, c])

        let itemA = item(for: a, in: store)
        let itemB = item(for: b, in: store)
        let itemC = item(for: c, in: store)

        store.selection.select([itemA.id, itemB.id])

        queue.start([itemA, itemB, itemC], to: .jpeg)
        XCTAssertTrue(store.selection.ids.isEmpty)
        XCTAssertEqual(Set(queue.progress.keys), [itemA.id, itemB.id, itemC.id])

        await fake.waitForStartedCount(3)

        let outA = makeURL("a.jpg")
        let outB = makeURL("b.jpg")
        let outC = makeURL("c.jpg")

        // Finish out of order: C, then A. Nothing should be added until B also ends.
        fake.succeed(c, output: outC)
        await waitForCondition(
            description: "C finished",
            { queue.progress[itemC.id] == nil },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )
        XCTAssertEqual(store.items.map(\.url), [a, b, c, existing])

        fake.succeed(a, output: outA)
        await waitForCondition(
            description: "A finished",
            { queue.progress[itemA.id] == nil },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )
        XCTAssertEqual(store.items.map(\.url), [a, b, c, existing])

        fake.succeed(b, output: outB)
        await waitForCondition(
            description: "batch finished",
            { queue.progress.isEmpty && store.items.count == 7 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(store.items.map(\.url), [outA, outB, outC, a, b, c, existing])
        let addedIDs = Set([outA, outB, outC].map { item(for: $0, in: store).id })
        XCTAssertEqual(store.selection.ids, addedIDs)
    }

    func testFinishingKeepsASelectionMadeMeanwhile() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("a.png")
        let b = makeURL("b.png")
        let other = makeURL("other.pdf")
        store.add([a, b, other])

        let itemA = item(for: a, in: store)
        let itemB = item(for: b, in: store)
        let itemOther = item(for: other, in: store)

        queue.start([itemA, itemB], to: .jpeg)
        await fake.waitForStartedCount(2)

        store.selection.click(itemOther.id, .plain, order: store.items.map(\.id))

        let outA = makeURL("a.jpg")
        let outB = makeURL("b.jpg")
        fake.succeed(a, output: outA)
        fake.succeed(b, output: outB)

        await waitForCondition(
            description: "batch finished",
            { queue.progress.isEmpty && store.items.count == 5 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(store.items.prefix(2).map(\.url), [outA, outB])
        XCTAssertEqual(store.selection.ids, [itemOther.id])
    }

    func testOneFailureLetsTheRestFinish() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("a.png")
        let b = makeURL("b.png")
        let c = makeURL("c.png")
        store.add([a, b, c])

        let itemA = item(for: a, in: store)
        let itemB = item(for: b, in: store)
        let itemC = item(for: c, in: store)

        queue.start([itemA, itemB, itemC], to: .jpeg)
        await fake.waitForStartedCount(3)

        let outA = makeURL("a.jpg")
        let outC = makeURL("c.jpg")
        fake.fail(b, error: ShelfConverter.Failure.missing)
        fake.succeed(a, output: outA)
        fake.succeed(c, output: outC)

        await waitForCondition(
            description: "batch finished with one failure",
            { queue.progress.isEmpty && store.items.count == 5 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(store.items.map(\.url), [outA, outC, a, b, c])
        let addedIDs = Set([outA, outC].map { item(for: $0, in: store).id })
        XCTAssertEqual(store.selection.ids, addedIDs)
        XCTAssertEqual(
            queue.failures,
            [itemB.id: .init(format: .jpeg, message: ShelfConverter.Failure.missing.localizedDescription)]
        )
    }

    func testRetryConvertsOnlyTheFailedFile() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("a.png")
        let b = makeURL("b.png")
        store.add([a, b])

        let itemA = item(for: a, in: store)
        let itemB = item(for: b, in: store)

        queue.start([itemA, itemB], to: .jpeg)
        await fake.waitForStartedCount(2)

        let outA = makeURL("a.jpg")
        fake.succeed(a, output: outA)
        fake.fail(b, error: ShelfConverter.Failure.cannotSave)

        await waitForCondition(
            description: "first batch settled",
            { queue.progress.isEmpty && queue.failures[itemB.id] != nil && store.items.count == 3 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                queue.$failures.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        queue.retryFailures()
        XCTAssertTrue(queue.failures.isEmpty)
        XCTAssertTrue(store.selection.ids.isEmpty)
        XCTAssertEqual(Set(queue.progress.keys), [itemB.id])

        await fake.waitForStartedCount(3)
        XCTAssertEqual(fake.startedCount(for: a), 1)
        XCTAssertEqual(fake.startedCount(for: b), 2)

        let outB = makeURL("b.jpg")
        fake.succeed(b, output: outB)

        await waitForCondition(
            description: "retry settled",
            { queue.progress.isEmpty && store.items.count == 4 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(store.items.map(\.url), [outB, outA, a, b])
        XCTAssertEqual(store.selection.ids, [item(for: outB, in: store).id])
    }

    func testDismissForgetsFailures() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("a.png")
        store.add([a])
        let itemA = item(for: a, in: store)

        queue.start([itemA], to: .jpeg)
        await fake.waitForStartedCount(1)
        fake.fail(a, error: ShelfConverter.Failure.unreadable)

        await waitForCondition(
            description: "failure recorded",
            { queue.failures[itemA.id] != nil },
            observing: [queue.$failures.map { _ in () }.eraseToAnyPublisher()]
        )

        queue.dismissFailures()
        XCTAssertTrue(queue.failures.isEmpty)
    }

    func testFilesAlreadyInTheFormatAreSkipped() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let jpg = makeURL("already.jpg")
        let jpeg = makeURL("also.jpeg")
        let png = makeURL("convert.png")
        let pdf = makeURL("doc.pdf")
        store.add([jpg, jpeg, png, pdf])

        let itemJPG = item(for: jpg, in: store)
        let itemJPEG = item(for: jpeg, in: store)
        let itemPNG = item(for: png, in: store)
        let itemPDF = item(for: pdf, in: store)

        // All skipped: does nothing and leaves selection alone.
        store.selection.select([itemJPG.id, itemPDF.id])
        queue.start([itemJPG, itemJPEG, itemPDF], to: .jpeg)
        XCTAssertEqual(store.selection.ids, [itemJPG.id, itemPDF.id])
        XCTAssertTrue(queue.progress.isEmpty)

        // Mixed: only png starts, and selection clears.
        queue.start([itemJPG, itemJPEG, itemPNG, itemPDF], to: .jpeg)
        XCTAssertTrue(store.selection.ids.isEmpty)
        XCTAssertEqual(Set(queue.progress.keys), [itemPNG.id])

        await fake.waitForStartedCount(1)
        XCTAssertEqual(fake.startedURLs, [png])

        let outPNG = makeURL("convert.jpg")
        fake.succeed(png, output: outPNG)
        await waitForCondition(
            description: "png finished",
            { queue.progress.isEmpty && store.items.count == 5 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )
        XCTAssertEqual(store.items.first?.url, outPNG)
    }

    func testUnavailableAndConvertingFilesAreSkipped() async {
        let store = makeStore(isVolumeMounted: { $0 != "/Volumes/Unplugged" })
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let offline = URL(fileURLWithPath: "/Volumes/Unplugged/off.png").standardizedFileURL
        let a = makeURL("a.png")
        let doc = makeURL("doc.pdf")
        store.add([offline, a, doc])

        let itemOffline = item(for: offline, in: store)
        let itemA = item(for: a, in: store)
        let itemDoc = item(for: doc, in: store)
        XCTAssertFalse(store.isAvailable(itemOffline))

        queue.start([itemOffline, itemA, itemDoc], to: .jpeg)
        await fake.waitForStartedCount(1)
        XCTAssertEqual(Set(queue.progress.keys), [itemA.id])
        XCTAssertEqual(fake.startedURLs, [a])

        // Already converting: skipped, selection preserved.
        store.selection.select([itemDoc.id])
        queue.start([itemA], to: .heic)
        XCTAssertEqual(store.selection.ids, [itemDoc.id])
        XCTAssertEqual(fake.startedURLs, [a])
    }

    func testRemovingAFileCancelsItsConversion() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("a.png")
        let b = makeURL("b.png")
        store.add([a, b])

        let itemA = item(for: a, in: store)
        let itemB = item(for: b, in: store)

        queue.start([itemA, itemB], to: .jpeg)
        await fake.waitForStartedCount(2)

        store.remove(itemA)
        XCTAssertNil(queue.progress[itemA.id])
        await fake.waitForCancellation(of: a)

        // Even if the cancelled converter ignores cancellation and returns a URL, it never reaches the shelf.
        let outA = makeURL("a.jpg")
        fake.succeed(a, output: outA)
        await flushMainActor()
        XCTAssertFalse(store.items.contains { $0.url == outA })
        XCTAssertNil(queue.failures[itemA.id])

        let outB = makeURL("b.jpg")
        fake.succeed(b, output: outB)
        await waitForCondition(
            description: "b finished",
            { queue.progress.isEmpty && store.items.count == 2 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(store.items.map(\.url), [outB, b])
        XCTAssertEqual(store.selection.ids, [item(for: outB, in: store).id])
    }

    func testAtMostThreeRunAtOnce() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let urls = (1...6).map { makeURL("file\($0).png") }
        store.add(urls)
        let items = urls.map { item(for: $0, in: store) }

        queue.start(items, to: .jpeg)
        XCTAssertEqual(queue.progress.count, 6)
        XCTAssertTrue(queue.progress.values.allSatisfy { $0 == 0 })

        await fake.waitForStartedCount(3)
        await flushMainActor()
        XCTAssertEqual(fake.activeCount, 3)
        XCTAssertEqual(fake.startedURLs.count, 3)

        fake.succeed(urls[0], output: makeURL("file1.jpg"))
        await fake.waitForStartedCount(4)
        await flushMainActor()
        XCTAssertEqual(fake.activeCount, 3)

        fake.succeed(urls[1], output: makeURL("file2.jpg"))
        fake.succeed(urls[2], output: makeURL("file3.jpg"))
        await fake.waitForStartedCount(6)

        for index in 3..<6 {
            fake.succeed(urls[index], output: makeURL("file\(index + 1).jpg"))
        }

        await waitForCondition(
            description: "all 6 finished",
            { queue.progress.isEmpty && store.items.count == 12 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(fake.peakActiveCount, 3)
        let expectedOutputs = (1...6).map { makeURL("file\($0).jpg") }
        XCTAssertEqual(Array(store.items.prefix(6).map(\.url)), expectedOutputs)
    }

    // MARK: - Additional Edge Cases

    func testRemovingWaitingFileCancelsItAndClearsProgress() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let urls = (1...4).map { makeURL("wait\($0).png") }
        store.add(urls)
        let items = urls.map { item(for: $0, in: store) }

        queue.start(items, to: .jpeg)
        await fake.waitForStartedCount(3)
        XCTAssertEqual(queue.progress[items[3].id], 0)

        store.remove(items[3])
        XCTAssertNil(queue.progress[items[3].id])

        for index in 0..<3 {
            fake.succeed(urls[index], output: makeURL("wait\(index + 1).jpg"))
        }

        await waitForCondition(
            description: "remaining 3 finished",
            { queue.progress.isEmpty && store.items.count == 6 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(fake.startedCount(for: urls[3]), 0)
        XCTAssertEqual(Array(store.items.prefix(3).map(\.url)), (1...3).map { makeURL("wait\($0).jpg") })
    }

    func testReaddingFileCancelsOldConversionAndDropsFailure() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("readd.png")
        let b = makeURL("fail.png")
        store.add([a, b])
        let oldA = item(for: a, in: store)
        let oldB = item(for: b, in: store)

        queue.start([oldA, oldB], to: .jpeg)
        await fake.waitForStartedCount(2)

        fake.fail(b, error: ShelfConverter.Failure.unreadable)
        await waitForCondition(
            description: "b failed",
            { queue.failures[oldB.id] != nil },
            observing: [queue.$failures.map { _ in () }.eraseToAnyPublisher()]
        )

        // Re-adding replaces both UUIDs.
        store.add([a, b])
        XCTAssertNil(queue.progress[oldA.id])
        XCTAssertNil(queue.failures[oldB.id])
        await fake.waitForCancellation(of: a)
    }

    func testRemovingSelectedLastRunningFileAddsAndSelectsEarlierFinishedFile() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("first.png")
        let b = makeURL("second.png")
        store.add([a, b])
        let itemA = item(for: a, in: store)
        let itemB = item(for: b, in: store)

        queue.start([itemA, itemB], to: .jpeg)
        await fake.waitForStartedCount(2)

        let outA = makeURL("first.jpg")
        fake.succeed(a, output: outA)
        await waitForCondition(
            description: "a finished",
            { queue.progress[itemA.id] == nil },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )

        // Select only B, then remove B. Selection was changed after the batch started, so outA arrives unselected.
        store.selection.select([itemB.id])
        store.remove(itemB)
        await fake.waitForCancellation(of: b)

        await waitForCondition(
            description: "batch finalized after removal",
            { store.items.contains { $0.url == outA } },
            observing: [store.$items.map { _ in () }.eraseToAnyPublisher()]
        )

        XCTAssertEqual(store.items.map(\.url), [outA, a])
        XCTAssertTrue(store.selection.ids.isEmpty)
    }

    func testRetryWithDifferentFormatsCreatesOneBatchPerFormat() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let photo = makeURL("photo.png")
        let video = makeURL("clip.mov")
        store.add([photo, video])
        let itemPhoto = item(for: photo, in: store)
        let itemVideo = item(for: video, in: store)

        queue.start([itemPhoto], to: .jpeg)
        queue.start([itemVideo], to: .mp4)
        await fake.waitForStartedCount(2)

        fake.fail(photo, error: ShelfConverter.Failure.unreadable)
        fake.fail(video, error: ShelfConverter.Failure.unreadable)
        await waitForCondition(
            description: "both failed",
            { queue.failures.count == 2 && queue.progress.isEmpty },
            observing: [
                queue.$failures.map { _ in () }.eraseToAnyPublisher(),
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        queue.retryFailures()
        await fake.waitForStartedCount(4)
        XCTAssertEqual(fake.lastFormat(for: photo), .jpeg)
        XCTAssertEqual(fake.lastFormat(for: video), .mp4)

        let outPhoto = makeURL("photo.jpg")
        fake.succeed(photo, output: outPhoto)

        // Photo arrives immediately even though video is still running (separate batches).
        await waitForCondition(
            description: "photo batch finished alone",
            { store.items.contains { $0.url == outPhoto } },
            observing: [store.$items.map { _ in () }.eraseToAnyPublisher()]
        )
        XCTAssertNotNil(queue.progress[itemVideo.id])

        let outVideo = makeURL("clip.mp4")
        fake.succeed(video, output: outVideo)
        await waitForCondition(
            description: "video batch finished",
            { queue.progress.isEmpty && store.items.contains { $0.url == outVideo } },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )
    }

    func testProgressIsClampedMonotonicAndIgnoresLateReports() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("prog.png")
        store.add([a])
        let itemA = item(for: a, in: store)

        queue.start([itemA], to: .jpeg)
        await fake.waitForStartedCount(1)

        let report = try! XCTUnwrap(fake.progressHandler(for: a))

        // Report from a background thread.
        await Task.detached {
            report(0.5)
        }.value

        await waitForCondition(
            description: "progress updated to 0.5",
            { queue.progress[itemA.id] == 0.5 },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )

        // Backwards, NaN, and negative values must not lower progress.
        report(0.3)
        report(.nan)
        report(-0.5)
        report(.infinity)
        await flushMainActor()
        XCTAssertEqual(queue.progress[itemA.id], 0.5)

        // Above 1 clamps to 1.
        report(1.5)
        await waitForCondition(
            description: "progress clamped to 1",
            { queue.progress[itemA.id] == 1.0 },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )

        let outA = makeURL("prog.jpg")
        fake.succeed(a, output: outA)
        await waitForCondition(
            description: "job finished",
            { queue.progress.isEmpty },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )

        // Late report after finishing must not resurrect the entry.
        report(0.8)
        await flushMainActor()
        XCTAssertNil(queue.progress[itemA.id])
    }

    func testCancellationErrorIsNotShownAsFailure() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("cancel.png")
        store.add([a])
        let itemA = item(for: a, in: store)

        queue.start([itemA], to: .jpeg)
        await fake.waitForStartedCount(1)
        fake.fail(a, error: CancellationError())

        await waitForCondition(
            description: "job cleared",
            { queue.progress.isEmpty },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )
        XCTAssertTrue(queue.failures.isEmpty)
        XCTAssertEqual(store.items.map(\.url), [a])
    }

    func testLimitOfThreeAppliesAcrossBatches() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let urls = (1...4).map { makeURL("cross\($0).png") }
        store.add(urls)
        let items = urls.map { item(for: $0, in: store) }

        queue.start([items[0], items[1]], to: .jpeg)
        queue.start([items[2], items[3]], to: .jpeg)

        await fake.waitForStartedCount(3)
        await flushMainActor()
        XCTAssertEqual(fake.activeCount, 3)
        XCTAssertEqual(queue.progress.count, 4)

        fake.succeed(urls[0], output: makeURL("cross1.jpg"))
        await fake.waitForStartedCount(4)
        XCTAssertEqual(fake.peakActiveCount, 3)

        fake.succeed(urls[1], output: makeURL("cross2.jpg"))
        fake.succeed(urls[2], output: makeURL("cross3.jpg"))
        fake.succeed(urls[3], output: makeURL("cross4.jpg"))

        await waitForCondition(
            description: "both batches finished",
            { queue.progress.isEmpty && store.items.count == 8 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )
    }

    func testStartingFailedFileAgainRemovesOldFailure() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("again.png")
        store.add([a])
        let itemA = item(for: a, in: store)

        queue.start([itemA], to: .jpeg)
        await fake.waitForStartedCount(1)
        fake.fail(a, error: ShelfConverter.Failure.unreadable)

        await waitForCondition(
            description: "failure present",
            { queue.failures[itemA.id] != nil },
            observing: [queue.$failures.map { _ in () }.eraseToAnyPublisher()]
        )

        queue.start([itemA], to: .heic)
        XCTAssertNil(queue.failures[itemA.id])
        XCTAssertEqual(queue.progress[itemA.id], 0)
    }

    func testAllFailedBatchLeavesShelfAndSelectionAlone() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("fail-only.png")
        let other = makeURL("other.pdf")
        store.add([a, other])
        let itemA = item(for: a, in: store)
        let itemOther = item(for: other, in: store)

        queue.start([itemA], to: .jpeg)
        await fake.waitForStartedCount(1)

        store.selection.select([itemOther.id])
        fake.fail(a, error: ShelfConverter.Failure.missing)

        await waitForCondition(
            description: "batch failed",
            { queue.progress.isEmpty && queue.failures[itemA.id] != nil },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                queue.$failures.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(store.items.map(\.url), [a, other])
        XCTAssertEqual(store.selection.ids, [itemOther.id])
    }

    func testReleasedQueueIsNotKeptAliveByTasks() async {
        let store = makeStore()
        let fake = FakeConverter()
        let a = makeURL("leak.png")
        store.add([a])
        let itemA = item(for: a, in: store)

        weak var freed: ShelfConversionQueue?
        await {
            let queue = ShelfConversionQueue(store: store, convert: fake.convert)
            freed = queue
            queue.start([itemA], to: .jpeg)
            await fake.waitForStartedCount(1)
        }()

        await flushMainActor()
        XCTAssertNil(freed)
        fake.cancelAllPending()
    }

    func testFinishingBatchOnFullShelfLeavesRunningFileFromAnotherBatchAlone() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        // Put running file at the oldest slot (last in store.items) and 39 other files in front.
        let runningURL = makeURL("oldest-running.png")
        let fillerURLs = (1...39).map { makeURL("filler-\($0).png") }
        store.add([runningURL])
        store.add(fillerURLs)
        XCTAssertEqual(store.items.count, FileShelfStore.maxItems)

        let runningItem = item(for: runningURL, in: store)
        let batchItem = item(for: fillerURLs[0], in: store)

        queue.start([runningItem], to: .jpeg)
        queue.start([batchItem], to: .jpeg)
        await fake.waitForStart(of: runningURL)
        await fake.waitForStart(of: fillerURLs[0])

        let batchOut = makeURL("filler-1.jpg")
        fake.succeed(fillerURLs[0], output: batchOut)
        await waitForCondition(
            description: "second batch finished",
            { store.items.contains { $0.url == batchOut } },
            observing: [store.$items.map { _ in () }.eraseToAnyPublisher()]
        )

        XCTAssertEqual(store.items.count, FileShelfStore.maxItems)
        XCTAssertTrue(store.items.contains { $0.id == runningItem.id })
        XCTAssertNotNil(queue.progress[runningItem.id])
        // The oldest unprotected file (filler-39) was dropped instead.
        XCTAssertFalse(store.items.contains { $0.url == fillerURLs[38] })
    }

    func testFinishingBatchKeepsNewerConversionOfItsOwnResultRunning() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let first = makeURL("a.png")
        let second = makeURL("b.png")
        let firstOutput = makeURL("a.jpg")
        let secondOutput = makeURL("b.jpg")
        store.add([first, second])
        let firstItem = item(for: first, in: store)
        queue.start(store.items, to: .jpeg)
        await fake.waitForStart(of: first)
        await fake.waitForStart(of: second)
        fake.succeed(first, output: firstOutput)
        await waitForCondition(
            description: "a.png settled",
            { queue.progress[firstItem.id] == nil },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )

        // The first result is already on disk, so it can be dropped and converted before the batch ends.
        store.add([firstOutput])
        let dropped = item(for: firstOutput, in: store)
        queue.start([dropped], to: .heic)
        await fake.waitForStart(of: firstOutput)

        fake.succeed(second, output: secondOutput)
        await waitForCondition(
            description: "batch finished",
            { store.items.contains { $0.url == secondOutput } },
            observing: [store.$items.map { _ in () }.eraseToAnyPublisher()]
        )

        XCTAssertEqual(store.items.map(\.url), [firstOutput, secondOutput, first, second])
        XCTAssertEqual(item(for: firstOutput, in: store).id, dropped.id)
        XCTAssertNotNil(queue.progress[dropped.id])
    }

    func testEveryResultArrivesWhenShelfIsOverItsLimit() {
        let store = makeStore()
        let results = (1...41).map { makeURL("result-\($0).jpg") }
        store.add([makeURL("old.png")])
        store.addResults(results)
        XCTAssertEqual(store.items.map(\.url), results)
    }

    func testFortyFilesWithThirtyNineSuccessesAndOneFailureKeepsFailedFileAndRetry() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let urls = (1...40).map { makeURL("batch-\($0).png") }
        store.add(urls)
        let items = urls.map { item(for: $0, in: store) }
        let failedItem = items.last!
        let failedURL = failedItem.url

        queue.start(items, to: .jpeg)

        // Drive all 40 jobs as each one starts (max 3 concurrent).
        for index in 0..<40 {
            let url = urls[index]
            await fake.waitForStart(of: url)
            if url == failedURL {
                fake.fail(url, error: ShelfConverter.Failure.unreadable)
            } else {
                fake.succeed(url, output: makeURL("batch-\(index + 1).jpg"))
            }
        }

        let firstOutput = makeURL("batch-1.jpg")
        await waitForCondition(
            description: "all 40 settled",
            { queue.progress.isEmpty && store.items.contains { $0.url == firstOutput } },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(store.items.count, 40)
        XCTAssertTrue(store.items.contains { $0.id == failedItem.id })
        XCTAssertEqual(
            queue.failures[failedItem.id],
            .init(format: .jpeg, message: ShelfConverter.Failure.unreadable.localizedDescription)
        )
        let headerMode = ShelfHeader.mode(
            items: store.items,
            selection: store.selection,
            blockedIDs: store.unavailableItemIDs.union(queue.progress.keys),
            failureCount: queue.failures.count
        )
        XCTAssertEqual(headerMode, .failed(count: 1))

        guard !queue.failures.isEmpty else { return }
        queue.retryFailures()
        await fake.waitForStartedCount(41)
        XCTAssertEqual(fake.startedCount(for: failedURL), 2)
        XCTAssertTrue(queue.failures.isEmpty)
        XCTAssertNotNil(queue.progress[failedItem.id])
    }

    func testNormalDropOnFullShelfStillDropsOldest() {
        let store = makeStore()
        let queue = ShelfConversionQueue(store: store, convert: { _, _, _ in throw CancellationError() })
        _ = queue

        let oldest = makeURL("oldest.txt")
        let rest = (1...39).map { makeURL("keep-\($0).txt") }
        store.add([oldest])
        store.add(rest)
        XCTAssertEqual(store.items.count, FileShelfStore.maxItems)

        let newcomer = makeURL("new.txt")
        store.add([newcomer])

        XCTAssertEqual(store.items.count, FileShelfStore.maxItems)
        XCTAssertEqual(store.items.first?.url, newcomer)
        XCTAssertFalse(store.items.contains { $0.url == oldest })
    }

    func testClearPreventsEarlierFinishedResultsFromRefillingShelfAndKeepsFilesOnDisk() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MochiClearQueueTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = tempDir.appendingPathComponent("a.png").standardizedFileURL
        let b = tempDir.appendingPathComponent("b.png").standardizedFileURL
        let outA = tempDir.appendingPathComponent("a.jpg").standardizedFileURL
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        try Data("converted-a".utf8).write(to: outA)

        store.add([a, b])
        let itemA = item(for: a, in: store)
        let itemB = item(for: b, in: store)

        queue.start([itemA, itemB], to: .jpeg)
        await fake.waitForStart(of: a)
        await fake.waitForStart(of: b)

        fake.succeed(a, output: outA)
        await waitForCondition(
            description: "a finished",
            { queue.progress[itemA.id] == nil },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )

        store.clear()
        await fake.waitForCancellation(of: b)
        await flushMainActor()
        await flushMainActor()

        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(queue.progress.isEmpty)
        XCTAssertTrue(queue.failures.isEmpty)
        // Converted file stays on disk.
        XCTAssertEqual(try Data(contentsOf: outA), Data("converted-a".utf8))
    }

    func testRemovingSingleLastFileStillLetsEarlierFinishedResultArrive() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("single-a.png")
        let b = makeURL("single-b.png")
        let outA = makeURL("single-a.jpg")
        store.add([a, b])
        let itemA = item(for: a, in: store)
        let itemB = item(for: b, in: store)

        queue.start([itemA, itemB], to: .jpeg)
        await fake.waitForStart(of: a)
        await fake.waitForStart(of: b)

        fake.succeed(a, output: outA)
        await waitForCondition(
            description: "a finished",
            { queue.progress[itemA.id] == nil },
            observing: [queue.$progress.map { _ in () }.eraseToAnyPublisher()]
        )

        store.remove(itemA)
        store.remove(itemB)
        await fake.waitForCancellation(of: b)

        await waitForCondition(
            description: "outA arrived after single removals",
            { store.items.contains { $0.url == outA } },
            observing: [store.$items.map { _ in () }.eraseToAnyPublisher()]
        )
        XCTAssertEqual(store.items.map(\.url), [outA])
    }

    func testCancelledJobHoldsSlotUntilItsTaskActuallyEnds() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let urls = (1...4).map { makeURL("slot-\($0).png") }
        store.add(urls)
        let items = urls.map { item(for: $0, in: store) }

        queue.start(items, to: .jpeg)
        await fake.waitForStartedCount(3)
        XCTAssertEqual(fake.activeCount, 3)

        // Remove a running file while its converter ignores cancellation for now.
        store.remove(items[0])
        // Removed from visible state straight away.
        XCTAssertNil(queue.progress[items[0].id])
        await fake.waitForCancellation(of: urls[0])
        await flushMainActor()
        await flushMainActor()

        // The 4th job must NOT have started yet because job 0's task hasn't ended.
        XCTAssertEqual(fake.activeCount, 3)
        XCTAssertEqual(fake.peakActiveCount, 3)
        XCTAssertEqual(fake.startedCount(for: urls[3]), 0)

        // Once job 0's task actually returns, the slot frees and job 3 starts.
        fake.fail(urls[0], error: CancellationError())
        await fake.waitForStart(of: urls[3])
        XCTAssertEqual(fake.activeCount, 3)
        XCTAssertEqual(fake.peakActiveCount, 3)

        for index in 1..<4 {
            fake.succeed(urls[index], output: makeURL("slot-\(index + 1).jpg"))
        }
        await waitForCondition(
            description: "remaining 3 finished",
            { queue.progress.isEmpty && store.items.count == 6 },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )
        XCTAssertEqual(fake.peakActiveCount, 3)
    }

    func testSelectionClearedAfterUserSelectedDuringBatchIsNotReplacedWhenBatchEnds() async {
        let store = makeStore()
        let fake = FakeConverter()
        let queue = ShelfConversionQueue(store: store, convert: fake.convert)
        defer { fake.cancelAllPending() }

        let a = makeURL("sel-cleared-a.png")
        let other = makeURL("sel-cleared-other.pdf")
        store.add([a, other])
        let itemA = item(for: a, in: store)
        let itemOther = item(for: other, in: store)

        // Pre-existing selection cleared inside start must NOT count as a user selection.
        store.selection.select([itemA.id])
        queue.start([itemA], to: .jpeg)
        XCTAssertTrue(store.selection.ids.isEmpty)
        await fake.waitForStart(of: a)

        // User selects another file, then clears the selection.
        store.selection.click(itemOther.id, .plain, order: store.items.map(\.id))
        store.selection.clear()
        XCTAssertTrue(store.selection.ids.isEmpty)

        let outA = makeURL("sel-cleared-a.jpg")
        fake.succeed(a, output: outA)
        await waitForCondition(
            description: "batch finished",
            { queue.progress.isEmpty && store.items.contains { $0.url == outA } },
            observing: [
                queue.$progress.map { _ in () }.eraseToAnyPublisher(),
                store.$items.map { _ in () }.eraseToAnyPublisher(),
            ]
        )

        XCTAssertEqual(store.items.first?.url, outA)
        XCTAssertTrue(store.selection.ids.isEmpty)
    }
}
