import Combine
import Foundation
import os

@MainActor
final class ShelfConversionQueue: ObservableObject {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {
        let tasks = runningTasks.withLock { state in
            let all = Array(state.values)
            state.removeAll()
            return all
        }
        for task in tasks {
            task.cancel()
        }
    }

    typealias Convert = @Sendable (URL, ShelfFormat, @escaping @Sendable (Double) -> Void) async throws -> URL

    struct Failure: Equatable {
        let format: ShelfFormat
        let message: String
    }

    static let shared = makeShared()

    // Calls convert from a closure, because Swift 6.2 crashes when an @concurrent function is passed by name.
    private static func makeShared() -> ShelfConversionQueue {
        ShelfConversionQueue(store: .shared, convert: { url, format, progress in
            try await ShelfConverter.convert(url, to: format, progress: progress)
        })
    }

    @Published private(set) var progress: [UUID: Double] = [:]
    @Published private(set) var failures: [UUID: Failure] = [:]

    private static let maxConcurrent = 3

    private struct Job {
        let id: UUID
        let batchID: UUID
        let item: FileShelfStore.Item
        let format: ShelfFormat
    }

    private struct Batch {
        let itemOrder: [UUID]
        var outputs: [UUID: URL] = [:]
        var remaining: Int
        var selectionChanged = false
    }

    private let store: FileShelfStore
    private let convert: Convert
    private var waiting: [Job] = []
    private var activeJobs: [UUID: Job] = [:]
    private var jobIDByItem: [UUID: UUID] = [:]
    private var runningJobIDs: Set<UUID> = []
    private var batches: [UUID: Batch] = [:]
    private var itemsCancellable: AnyCancellable?
    private var clearCancellable: AnyCancellable?
    private var selectionCancellable: AnyCancellable?
    private var isClearingSelectionForStart = false
    // Mirrored behind a lock so nonisolated deinit can cancel in-flight tasks.
    nonisolated private let runningTasks = OSAllocatedUnfairLock<[UUID: Task<Void, Never>]>(initialState: [:])

    init(store: FileShelfStore, convert: @escaping Convert) {
        self.store = store
        self.convert = convert
        store.isProtected = { [weak self] id in
            guard let self else { return false }
            return self.progress[id] != nil || self.failures[id] != nil
        }
        itemsCancellable = store.$items
            .dropFirst()
            .sink { [weak self] newItems in
                self?.handleItemsChange(newItems)
            }
        clearCancellable = store.didClear
            .sink { [weak self] in
                self?.handleClear()
            }
        selectionCancellable = store.$selection
            .dropFirst()
            .sink { [weak self] selection in
                self?.handleSelectionChange(selection)
            }
    }

    func start(_ items: [FileShelfStore.Item], to format: ShelfFormat) {
        var seen: Set<UUID> = []
        let eligible = items.filter { item in
            guard seen.insert(item.id).inserted else { return false }
            guard progress[item.id] == nil else { return false }
            guard store.isAvailable(item) else { return false }
            guard !format.matches(item.url) else { return false }
            guard canConvert(item.url, to: format) else { return false }
            return true
        }
        guard !eligible.isEmpty else { return }

        isClearingSelectionForStart = true
        store.selection.clear()
        isClearingSelectionForStart = false

        let batchID = UUID()
        batches[batchID] = Batch(itemOrder: eligible.map(\.id), remaining: eligible.count)

        var nextProgress = progress
        var nextFailures = failures
        for item in eligible {
            let job = Job(id: UUID(), batchID: batchID, item: item, format: format)
            activeJobs[job.id] = job
            jobIDByItem[item.id] = job.id
            waiting.append(job)
            nextProgress[item.id] = 0
            nextFailures.removeValue(forKey: item.id)
        }
        progress = nextProgress
        if nextFailures != failures {
            failures = nextFailures
        }

        pump()
    }

    func retryFailures() {
        guard !failures.isEmpty else { return }
        var formatOrder: [ShelfFormat] = []
        var byFormat: [ShelfFormat: [FileShelfStore.Item]] = [:]
        for item in store.items {
            guard let failure = failures[item.id] else { continue }
            if byFormat[failure.format] == nil {
                formatOrder.append(failure.format)
            }
            byFormat[failure.format, default: []].append(item)
        }
        for format in formatOrder {
            if let items = byFormat[format] {
                start(items, to: format)
            }
        }
    }

    func dismissFailures() {
        if !failures.isEmpty {
            failures.removeAll()
        }
    }

    // MARK: - Scheduling

    private func canConvert(_ url: URL, to format: ShelfFormat) -> Bool {
        guard case .success(let offer) = ShelfConversionOffer.make(for: [url]) else { return false }
        return offer.formats.contains(format)
    }

    private func pump() {
        while runningJobIDs.count < Self.maxConcurrent, !waiting.isEmpty {
            let job = waiting.removeFirst()
            guard activeJobs[job.id] != nil else { continue }
            runningJobIDs.insert(job.id)

            let jobID = job.id
            let itemID = job.item.id
            let url = job.item.url
            let format = job.format
            let convert = self.convert

            let progressCallback: @Sendable (Double) -> Void = { [weak self] value in
                guard value.isFinite else { return }
                let clamped = min(1, max(0, value))
                Task { @MainActor [weak self] in
                    self?.recordProgress(clamped, for: jobID, itemID: itemID)
                }
            }

            let task = Task { [weak self] in
                do {
                    let output = try await convert(url, format, progressCallback)
                    self?.handleSuccess(output, for: jobID)
                } catch is CancellationError {
                    self?.handleCancellation(for: jobID)
                } catch {
                    self?.handleFailure(error, for: jobID)
                }
                self?.releaseSlot(for: jobID)
            }
            runningTasks.withLock { $0[jobID] = task }
        }
    }

    private func recordProgress(_ value: Double, for jobID: UUID, itemID: UUID) {
        guard activeJobs[jobID] != nil else { return }
        guard let current = progress[itemID], value > current else { return }
        progress[itemID] = value
    }

    private func handleSuccess(_ output: URL, for jobID: UUID) {
        guard let job = activeJobs[jobID] else { return }
        batches[job.batchID]?.outputs[job.item.id] = output
        finishJob(job)
    }

    private func handleCancellation(for jobID: UUID) {
        guard let job = activeJobs[jobID] else { return }
        finishJob(job)
    }

    private func handleFailure(_ error: Error, for jobID: UUID) {
        guard let job = activeJobs[jobID] else { return }
        if !Task.isCancelled {
            failures[job.item.id] = Failure(format: job.format, message: error.localizedDescription)
        }
        finishJob(job)
    }

    private func finishJob(_ job: Job) {
        activeJobs.removeValue(forKey: job.id)
        jobIDByItem.removeValue(forKey: job.item.id)
        progress.removeValue(forKey: job.item.id)

        if var batch = batches[job.batchID] {
            batch.remaining -= 1
            batches[job.batchID] = batch
            if batch.remaining == 0 {
                finalizeBatch(job.batchID)
            }
        }
    }

    private func releaseSlot(for jobID: UUID) {
        runningJobIDs.remove(jobID)
        runningTasks.withLock { _ = $0.removeValue(forKey: jobID) }
        pump()
    }

    private func finalizeBatch(_ batchID: UUID) {
        guard let batch = batches.removeValue(forKey: batchID) else { return }
        let outputURLs = batch.itemOrder.compactMap { batch.outputs[$0] }
        guard !outputURLs.isEmpty else { return }

        let shouldSelectOutputs = !batch.selectionChanged && store.selection.ids.isEmpty
        store.addResults(outputURLs)
        if shouldSelectOutputs {
            let targetPaths = Set(outputURLs.map { $0.standardizedFileURL.path })
            let addedIDs = store.items.filter { targetPaths.contains($0.path) }.map(\.id)
            if !addedIDs.isEmpty {
                store.selection.select(addedIDs)
            }
        }
    }

    // MARK: - Shelf Observation

    private func handleSelectionChange(_ selection: ShelfSelection) {
        guard !isClearingSelectionForStart, !selection.ids.isEmpty else { return }
        for batchID in batches.keys {
            batches[batchID]?.selectionChanged = true
        }
    }

    private func handleClear() {
        // Drop pending batches so results finished earlier in an unfinished batch never refill the shelf.
        batches.removeAll()
    }

    private func handleItemsChange(_ newItems: [FileShelfStore.Item]) {
        let validIDs = Set(newItems.map(\.id))

        let removedJobIDs = jobIDByItem.compactMap { itemID, jobID in
            validIDs.contains(itemID) ? nil : jobID
        }
        if !removedJobIDs.isEmpty {
            let removedSet = Set(removedJobIDs)
            waiting.removeAll { removedSet.contains($0.id) }

            var nextProgress = progress
            var batchesToFinalize: [UUID] = []
            var tasksToCancel: [Task<Void, Never>] = []

            for jobID in removedJobIDs {
                guard let job = activeJobs.removeValue(forKey: jobID) else { continue }
                jobIDByItem.removeValue(forKey: job.item.id)
                nextProgress.removeValue(forKey: job.item.id)
                // Keep the slot reserved in runningJobIDs until the cancelled task actually exits.
                if let task = runningTasks.withLock({ $0[jobID] }) {
                    tasksToCancel.append(task)
                }
                if var batch = batches[job.batchID] {
                    batch.remaining -= 1
                    batches[job.batchID] = batch
                    if batch.remaining == 0 {
                        batchesToFinalize.append(job.batchID)
                    }
                }
            }

            progress = nextProgress

            for task in tasksToCancel {
                task.cancel()
            }
            // Defer until store.items finishes updating and pruneSelection() has run.
            for batchID in batchesToFinalize {
                Task { @MainActor [weak self] in
                    self?.finalizeBatch(batchID)
                }
            }

            pump()
        }

        let removedFailureIDs = failures.keys.filter { !validIDs.contains($0) }
        if !removedFailureIDs.isEmpty {
            var nextFailures = failures
            for id in removedFailureIDs {
                nextFailures.removeValue(forKey: id)
            }
            failures = nextFailures
        }
    }
}
