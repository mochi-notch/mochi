import os
import SQLite3
import XCTest
@testable import Mochi

@MainActor
final class T3CodeSessionMonitorTests: XCTestCase {
    func testPollStartsAfterDataDirectoryAppears() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-t3-late-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let monitor = T3CodeSessionMonitor(
            homeURL: home,
            isServerRunning: { false },
            hooksEnabled: { _ in false },
            readSnapshots: { _ in nil }
        )
        monitor.start()
        defer { monitor.stop() }
        XCTAssertFalse(monitor.isPollingForTesting)

        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".t3"), withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(300))
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".t3/userdata"), withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(monitor.isPollingForTesting)
    }

    func testUnrelatedChangesInWatchedAncestorDoNotRefreshOrPoll() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-t3-noise-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let checks = OSAllocatedUnfairLock(initialState: 0)
        let monitor = T3CodeSessionMonitor(
            homeURL: home,
            isServerRunning: { checks.withLock { $0 += 1 }; return false },
            hooksEnabled: { _ in false },
            readSnapshots: { _ in nil }
        )
        monitor.start()
        defer { monitor.stop() }
        try await Task.sleep(for: .milliseconds(500))
        let before = checks.withLock { $0 }

        try Data("x".utf8).write(to: home.appendingPathComponent(".claude.json"))
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertFalse(monitor.isPollingForTesting)
        XCTAssertEqual(checks.withLock { $0 }, before)
    }

    func testPollingStopsWhenDataDirectoryIsDeleted() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-t3-gone-\(UUID().uuidString)")
        let userdata = home.appendingPathComponent(".t3/userdata")
        try FileManager.default.createDirectory(at: userdata, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let monitor = T3CodeSessionMonitor(
            homeURL: home,
            isServerRunning: { false },
            hooksEnabled: { _ in false },
            readSnapshots: { _ in nil }
        )
        monitor.start()
        defer { monitor.stop() }
        XCTAssertTrue(monitor.isPollingForTesting)

        try FileManager.default.removeItem(at: userdata)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(monitor.isPollingForTesting)

        try FileManager.default.createDirectory(at: userdata, withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(monitor.isPollingForTesting)
    }

    func testChangesAreStillNoticedAfterTheDatabaseLogIsReplaced() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-t3-wal-\(UUID().uuidString)")
        let userdata = home.appendingPathComponent(".t3/userdata")
        try FileManager.default.createDirectory(at: userdata, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let log = userdata.appendingPathComponent("statev2.sqlite-wal")
        try Data("old".utf8).write(to: log)

        let checks = OSAllocatedUnfairLock(initialState: 0)
        let monitor = T3CodeSessionMonitor(
            homeURL: home,
            isServerRunning: { checks.withLock { $0 += 1 }; return true },
            hooksEnabled: { _ in false },
            readSnapshots: { _ in nil }
        )
        monitor.start()
        defer { monitor.stop() }
        try await Task.sleep(for: .milliseconds(400))

        let replacement = home.appendingPathComponent("replacement")
        try Data("new".utf8).write(to: replacement)
        XCTAssertEqual(rename(replacement.path, log.path), 0)
        try await Task.sleep(for: .milliseconds(600))
        let before = checks.withLock { $0 }

        // Writing to the file doesn't touch its folder, so only a watcher on the new file can see it.
        let handle = try FileHandle(forWritingTo: log)
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()
        try await Task.sleep(for: .milliseconds(600))

        XCTAssertGreaterThan(checks.withLock { $0 }, before)
    }

    func testSteadyWritingDoesNotHoldOffReading() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-t3-busy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".t3/userdata"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let reads = OSAllocatedUnfairLock(initialState: 0)
        let monitor = T3CodeSessionMonitor(
            homeURL: home,
            isServerRunning: { true },
            hooksEnabled: { _ in false },
            readSnapshots: { _ in reads.withLock { $0 += 1 }; return [] }
        )
        monitor.start()
        defer { monitor.stop() }
        // Restarting the timer on every change would never read: the calls are far closer together than its delay.
        let deadline = ContinuousClock.now + .seconds(20)
        while reads.withLock({ $0 }) < 2, ContinuousClock.now < deadline {
            monitor.scheduleRefresh()
            await Task.yield()
        }
        XCTAssertGreaterThanOrEqual(reads.withLock { $0 }, 2)
    }

    func testPollingSpeedsUpAsSoonAsAChatAppears() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-t3-interval-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".t3/userdata"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let chat = Self.thread()
        let monitor = T3CodeSessionMonitor(
            homeURL: home,
            isServerRunning: { true },
            hooksEnabled: { _ in true },
            activeHookSessionIDs: { [:] },
            hasSessionInStore: { _ in true },
            emitEvent: { _ in },
            updateSessionDetails: { _, _, _, _ in },
            updateLineage: { _, _, _ in },
            readSnapshots: { _ in [chat] },
            codexHomeForInstance: { _ in nil }
        )
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(monitor.pollIntervalForTesting, T3CodeSessionMonitor.idlePollInterval)

        // The first wait started before the first scan, and lasts longer than this one.
        let deadline = ContinuousClock.now + .seconds(20)
        while monitor.pollIntervalForTesting != .seconds(2), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(monitor.pollIntervalForTesting, .seconds(2))
        XCTAssertTrue(monitor.isPollingForTesting)
    }

    func testAChatKeepsWaitingUntilNoRequestIsLeft() throws {
        let store = SessionStore.shared
        let key = ProviderSessionKey(provider: .gemini, rawSessionId: "t3:chat")
        defer { store.dismissSession(key) }
        var events: [HookEvent] = []
        let monitor = Self.monitor(emitEvent: { events.append($0); _ = store.process($0) })
        func show(request: String?, kind: String? = "command", tools: [(String, String)] = []) {
            events.removeAll()
            monitor.applyPollResult(serverRunning: true, snapshots: [Self.thread(
                request: request, kind: request == nil ? nil : kind,
                tools: tools.map {
                    T3CodeToolItemSnapshot(id: $0.0, type: "command_execution", status: $0.1, toolName: "Bash", toolInput: [:])
                }
            )])
        }

        show(request: nil)
        show(request: "first")
        let session = try XCTUnwrap(store.session(for: key))
        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(events.map(\.event), [.permissionRequest])
        XCTAssertFalse(events[0].suppressNotificationSound)

        show(request: "first")
        XCTAssertTrue(events.isEmpty)

        // Tools that start or finish meanwhile don't answer the request, and it doesn't sound again.
        for status in ["running", "completed"] {
            show(request: "first", tools: [("tool", status)])
            XCTAssertEqual(session.task, .waiting)
            XCTAssertFalse(session.isProcessing)
            XCTAssertEqual(events.last?.event, .permissionRequest)
            XCTAssertEqual(events.last?.suppressNotificationSound, true)
        }

        show(request: "second", kind: "file-change", tools: [("tool", "completed")])
        XCTAssertEqual(events.map(\.event), [.permissionRequest])
        XCTAssertEqual(events[0].toolUseId, "second")
        XCTAssertEqual(events[0].tool, "file-change")
        XCTAssertFalse(events[0].suppressNotificationSound)
        XCTAssertTrue(events[0].isWaitingForProviderAction)
        XCTAssertTrue(session.pendingQuestions.isEmpty)

        show(request: nil, tools: [("tool", "completed")])
        XCTAssertEqual(session.task, .working)
        XCTAssertTrue(session.isProcessing)
    }

    func testANewRequestBringsBackADismissedChat() {
        var events: [HookEvent] = []
        var isInStore = true
        let monitor = Self.monitor(hasSessionInStore: { _ in isInStore }, emitEvent: { events.append($0) })
        monitor.applyPollResult(serverRunning: true, snapshots: [Self.thread(request: "first", kind: "command")])
        isInStore = false
        events.removeAll()
        monitor.applyPollResult(serverRunning: true, snapshots: [Self.thread(request: "first", kind: "command")])
        XCTAssertTrue(events.isEmpty)
        monitor.applyPollResult(serverRunning: true, snapshots: [Self.thread(request: "second", kind: "command")])
        XCTAssertEqual(events.map(\.event), [.permissionRequest])
    }

    func testSwitchingProviderReplacesTheSession() {
        let store = SessionStore.shared
        let before = Set(store.sessions.keys)
        func added() -> Set<ProviderSessionKey> { Set(store.sessions.keys).subtracting(before) }
        let claude = ProviderSessionKey(provider: .claude, rawSessionId: "t3:chat")
        let gemini = ProviderSessionKey(provider: .gemini, rawSessionId: "t3:chat")
        defer { [claude, gemini].forEach(store.dismissSession) }
        let monitor = Self.monitor(emitEvent: { _ = store.process($0) })

        monitor.applyPollResult(serverRunning: true, snapshots: [Self.thread()])
        XCTAssertEqual(added(), [gemini])
        // On the same run, and on a new one.
        monitor.applyPollResult(serverRunning: true, snapshots: [Self.thread(provider: .claude)])
        XCTAssertEqual(added(), [claude])
        monitor.applyPollResult(serverRunning: true, snapshots: [Self.thread(run: "run-2")])
        XCTAssertEqual(added(), [gemini])

        // A chat the user dismissed stays away until something happens in it.
        store.dismissSession(gemini)
        monitor.applyPollResult(serverRunning: true, snapshots: [Self.thread(provider: .claude, run: "run-2")])
        XCTAssertEqual(added(), [])
        monitor.applyPollResult(serverRunning: true, snapshots: [Self.thread(provider: .claude, run: "run-3")])
        XCTAssertEqual(added(), [claude])
        monitor.applyPollResult(serverRunning: true, snapshots: [])
        XCTAssertEqual(added(), [])
    }

    func testSQLiteReaderReadsActiveThreadsToolsAndRequests() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-t3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("statev2.sqlite")
        try Self.createFixtureDatabase(at: dbURL)

        let snapshots = try XCTUnwrap(T3CodeSQLiteReader.readActiveSnapshots(databaseURL: dbURL))
        XCTAssertEqual(snapshots.count, 2)

        let agy = try XCTUnwrap(snapshots.first { $0.threadId == "thread-agy" })
        XCTAssertEqual(agy.provider, .gemini)
        XCTAssertEqual(agy.title, "Mochi T3 Support")
        XCTAssertEqual(agy.cwd, "/Users/test/mochi")
        XCTAssertEqual(agy.runtimeMode, "full-access")
        XCTAssertEqual(agy.runStatus, "running")
        XCTAssertEqual(agy.userPrompt, "Add T3 Code support")
        XCTAssertEqual(agy.toolItems.count, 2)
        XCTAssertEqual(agy.toolItems[0].toolName, "Bash")
        XCTAssertEqual(agy.toolItems[0].toolInput["command"], "swift test")
        XCTAssertEqual(agy.toolItems[1].toolName, "Read")
        XCTAssertEqual(agy.toolItems[1].toolInput["file_path"], "/Users/test/mochi/README.md")

        let codex = try XCTUnwrap(snapshots.first { $0.threadId == "thread-codex" })
        XCTAssertEqual(codex.provider, .codex)
        XCTAssertEqual(codex.nativeThreadId, "01a232a4-c6f6-7280-9486-7b8e430baec5")
        XCTAssertEqual(codex.cwd, "/Users/test/mochi/.worktrees/feature")
        XCTAssertEqual(codex.pendingRequestId, "req-1")
        XCTAssertEqual(codex.pendingRequestKind, "command")
    }

    func testOpaqueClaudeThreadStaysDeduplicatedAcrossTurns() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.createFixtureDatabase(at: url)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let setup = """
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, payload_json TEXT
        );
        INSERT INTO orchestration_v2_projection_provider_threads VALUES (
            'provider-thread:opaque', 'thread-agy',
            '{"nativeThreadRef":{"driver":"claudeAgent","nativeId":"claude-parent","strength":"strong"}}'
        );
        UPDATE orchestration_v2_projection_threads SET active_provider_thread_id = 'provider-thread:opaque',
            default_provider = 'claudeAgent' WHERE thread_id = 'thread-agy';
        UPDATE orchestration_v2_projection_runs SET provider = 'claudeAgent',
            provider_thread_id = 'provider-thread:opaque' WHERE run_id = 'run-agy';
        """
        XCTAssertEqual(sqlite3_exec(db, setup, nil, nil, nil), SQLITE_OK)
        var events: [HookEvent] = []
        var hooked = Set<String>()
        let monitor = T3CodeSessionMonitor(
            isServerRunning: { true },
            hooksEnabled: { $0 == .claude },
            activeHookSessionIDs: { [.claude: hooked] },
            sleepRetirementAge: { 120 },
            hasSessionInStore: { _ in true },
            now: { Date() },
            emitEvent: { events.append($0) },
            updateSessionDetails: { _, _, _, _ in },
            readSnapshots: { _ in nil }
        )
        let first = try XCTUnwrap(T3CodeSQLiteReader.readActiveSnapshots(databaseURL: url))
        monitor.reconcile(snapshots: first)
        XCTAssertFalse(events.isEmpty)
        hooked.insert("claude-parent")
        monitor.reconcile(snapshots: first)
        XCTAssertEqual(events.last?.event, .sessionEnded)
        events.removeAll()
        let next = """
        INSERT INTO orchestration_v2_projection_runs VALUES
            ('next', 'thread-agy', 2, 'claudeAgent', NULL, 'running', '2026-12-07T14:40:00Z', NULL, '{}');
        """
        XCTAssertEqual(sqlite3_exec(db, next, nil, nil, nil), SQLITE_OK)
        let second = try XCTUnwrap(T3CodeSQLiteReader.readActiveSnapshots(databaseURL: url))
        XCTAssertEqual(second.first { $0.runId == "next" }?.nativeThreadId, "claude-parent")
        monitor.reconcile(snapshots: second)
        XCTAssertTrue(events.isEmpty)
    }

    func testAnInstanceWithACustomNameIsShownUnderItsDriverAndAccount() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.createFixtureDatabase(at: url)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        // No provider session for this instance yet, so only the provider thread names the driver.
        let setup = """
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, payload_json TEXT
        );
        INSERT INTO orchestration_v2_projection_provider_threads VALUES (
            'provider-thread:business', 'thread-agy',
            '{"nativeThreadRef":{"driver":"codex","nativeId":"native-business","strength":"strong"}}'
        );
        UPDATE orchestration_v2_projection_runs SET provider = 'codex_business',
            provider_thread_id = 'provider-thread:business' WHERE run_id = 'run-agy';
        """
        XCTAssertEqual(sqlite3_exec(db, setup, nil, nil, nil), SQLITE_OK)

        let snapshots = try XCTUnwrap(T3CodeSQLiteReader.readActiveSnapshots(databaseURL: url))
        let business = try XCTUnwrap(snapshots.first { $0.threadId == "thread-agy" })
        XCTAssertEqual(business.provider, .codex)
        XCTAssertEqual(business.nativeThreadId, "native-business")

        var events: [HookEvent] = []
        let monitor = T3CodeSessionMonitor(
            isServerRunning: { true },
            hooksEnabled: { _ in true },
            activeHookSessionIDs: { [:] },
            sleepRetirementAge: { 120 },
            hasSessionInStore: { _ in true },
            now: { Date() },
            emitEvent: { events.append($0) },
            updateSessionDetails: { _, _, _, _ in },
            readSnapshots: { _ in nil },
            codexHomeForInstance: { "/homes/\($0)" }
        )
        monitor.reconcile(snapshots: [business])
        XCTAssertEqual(events.first?.provider, .codex)
        XCTAssertEqual(events.first?.codexHome, "/homes/codex_business")
    }

    func testMonitorDeduplicatesHookClaimedSessionsAndHandlesLifecycle() {
        let now = Date()
        var emittedEvents: [HookEvent] = []
        var activeInStore: Set<ProviderSessionKey> = []
        var hookedIDs: [AgentProvider: Set<String>] = [:]

        let monitor = T3CodeSessionMonitor(
            isServerRunning: { true },
            hooksEnabled: { _ in true },
            activeHookSessionIDs: { hookedIDs },
            sleepRetirementAge: { 120 },
            hasSessionInStore: { activeInStore.contains($0) },
            now: { now },
            emitEvent: { event in
                emittedEvents.append(event)
                if event.event == .sessionEnded {
                    activeInStore.remove(event.sessionKey)
                } else {
                    activeInStore.insert(event.sessionKey)
                }
            },
            updateSessionDetails: { _, _, _, _ in },
            readSnapshots: { _ in nil }
        )

        let runningAgy = T3CodeThreadSnapshot(
            threadId: "thread-agy",
            nativeThreadId: nil,
            provider: .gemini,
            title: "Mochi",
            cwd: "/Users/test/mochi",
            runtimeMode: "full-access",
            interactionMode: "default",
            providerSessionStatus: "ready",
            runId: "run-1",
            runStatus: "running",
            runRequestedAt: now,
            runStartedAt: now,
            runCompletedAt: nil,
            pendingRequestId: nil,
            pendingRequestKind: nil,
            userPrompt: "Help me",
            assistantMessageId: nil,
            assistantMessage: nil,
            toolItems: [],
            updatedAt: now
        )
        let runningCodex = T3CodeThreadSnapshot(
            threadId: "thread-codex",
            nativeThreadId: "native-codex-1",
            provider: .codex,
            title: "Codex Task",
            cwd: "/Users/test/mochi",
            runtimeMode: "auto",
            interactionMode: "default",
            providerSessionStatus: "ready",
            runId: "run-c1",
            runStatus: "running",
            runRequestedAt: now,
            runStartedAt: now,
            runCompletedAt: nil,
            pendingRequestId: nil,
            pendingRequestKind: nil,
            userPrompt: "Check tests",
            assistantMessageId: nil,
            assistantMessage: nil,
            toolItems: [],
            updatedAt: now
        )

        monitor.applyPollResult(serverRunning: true, snapshots: [runningAgy, runningCodex])
        XCTAssertEqual(emittedEvents.count, 2)
        XCTAssertTrue(emittedEvents.allSatisfy { $0.hostBundleIdentifier == T3CodeSessionMonitor.bundleIdentifier })

        // Hook session claims the Codex thread; monitor must end its duplicate t3 session.
        emittedEvents.removeAll()
        hookedIDs[.codex] = ["native-codex-1"]
        monitor.applyPollResult(serverRunning: true, snapshots: [runningAgy, runningCodex])
        XCTAssertEqual(emittedEvents.count, 1)
        XCTAssertEqual(emittedEvents[0].event, .sessionEnded)
        XCTAssertEqual(emittedEvents[0].rawSessionId, "t3:thread-codex")

        // Antigravity thread completes -> emits stop with sound enabled after initial scan.
        emittedEvents.removeAll()
        let completedAgy = T3CodeThreadSnapshot(
            threadId: "thread-agy",
            nativeThreadId: nil,
            provider: .gemini,
            title: "Mochi",
            cwd: "/Users/test/mochi",
            runtimeMode: "full-access",
            interactionMode: "default",
            providerSessionStatus: "ready",
            runId: "run-1",
            runStatus: "completed",
            runRequestedAt: now,
            runStartedAt: now,
            runCompletedAt: now,
            pendingRequestId: nil,
            pendingRequestKind: nil,
            userPrompt: "Help me",
            assistantMessageId: "msg-1",
            assistantMessage: "All set.",
            toolItems: [],
            updatedAt: now
        )
        monitor.applyPollResult(serverRunning: true, snapshots: [completedAgy])
        XCTAssertEqual(emittedEvents.count, 1)
        XCTAssertEqual(emittedEvents[0].event, .stop)
        XCTAssertEqual(emittedEvents[0].lastAssistantMessage, "All set.")
        XCTAssertFalse(emittedEvents[0].suppressNotificationSound)

        // Sleep retirement removes from store -> same idle snapshot does not revive it.
        emittedEvents.removeAll()
        activeInStore.removeAll()
        monitor.applyPollResult(serverRunning: true, snapshots: [completedAgy])
        XCTAssertTrue(emittedEvents.isEmpty)

        // Server exits -> remaining tracked sessions end.
        activeInStore.insert(ProviderSessionKey(provider: .gemini, rawSessionId: "t3:thread-agy"))
        monitor.applyPollResult(serverRunning: false, snapshots: nil)
        XCTAssertEqual(emittedEvents.count, 1)
        XCTAssertEqual(emittedEvents[0].event, .sessionEnded)
    }

    func testThreadsOfProvidersOnlyT3KnowsAreRead() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.createFixtureDatabase(at: url)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func read(instance: String, driver: String) throws -> T3CodeThreadSnapshot? {
            let update = """
            UPDATE orchestration_v2_projection_runs SET provider = '\(instance)' WHERE run_id = 'run-agy';
            UPDATE orchestration_v2_projection_provider_sessions SET provider = '\(instance)', driver = \(driver)
                WHERE thread_id = 'thread-agy';
            UPDATE orchestration_v2_projection_turn_items
                SET type = 'file_change', payload_json = '{"fileName":"notes.txt","title":"Edit"}' WHERE turn_item_id = 'item-2';
            """
            XCTAssertEqual(sqlite3_exec(db, update, nil, nil, nil), SQLITE_OK)
            return try XCTUnwrap(T3CodeSQLiteReader.readActiveSnapshots(databaseURL: url)).first { $0.threadId == "thread-agy" }
        }

        let grok = try XCTUnwrap(read(instance: "cursor", driver: "'cursor'"))
        XCTAssertEqual(grok.provider, .grok)
        XCTAssertNil(grok.nativeThreadId)
        XCTAssertEqual(grok.toolItems.map(\.toolName), ["Bash", "Edit"])
        XCTAssertEqual(grok.toolItems.last?.toolInput["file_path"], "notes.txt")

        XCTAssertEqual(try read(instance: "work", driver: "'cursor'")?.provider, .grok)
        XCTAssertEqual(try read(instance: "helper", driver: "'newAgent'")?.provider, .t3(driver: "newAgent"))
        XCTAssertEqual(try read(instance: "codex_business", driver: "'codex'")?.provider, .codex)
        // Nothing names the driver, so the instance has to.
        XCTAssertEqual(try read(instance: "codex_business", driver: "NULL")?.provider, .codex)
        XCTAssertEqual(try read(instance: "opencode", driver: "''")?.provider, .t3(driver: "opencode"))
        XCTAssertNil(try read(instance: "work", driver: "NULL"))
    }

    func testAGrokChatWaitsForT3AndLeavesWhenSwitchedOff() throws {
        let store = SessionStore.shared
        let key = ProviderSessionKey(provider: .grok, rawSessionId: "t3:chat")
        defer { store.dismissSession(key) }
        var isEnabled = true
        let monitor = T3CodeSessionMonitor(
            homeURL: URL(fileURLWithPath: "/var/empty"),
            hooksEnabled: { $0 != .grok || isEnabled },
            activeHookSessionIDs: { [:] },
            sleepRetirementAge: { nil },
            emitEvent: { _ = store.process($0) },
            readSnapshots: { _ in nil },
            codexHomeForInstance: { _ in nil }
        )

        monitor.reconcile(snapshots: [Self.thread(provider: .grok)])
        let session = try XCTUnwrap(store.session(for: key))
        XCTAssertEqual(session.task, .working)
        XCTAssertEqual(store.displayTitle(for: session), "Chat")
        XCTAssertEqual(session.hostBundleIdentifier, T3CodeSessionMonitor.bundleIdentifier)
        XCTAssertNil(session.monitoredProcessId)

        monitor.reconcile(snapshots: [Self.thread(provider: .grok, request: "r", kind: "command")])
        XCTAssertEqual(session.task, .waiting)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertNil(session.pendingQuestionResponseContext)

        isEnabled = false
        monitor.reconcile(snapshots: [Self.thread(provider: .grok)])
        XCTAssertNil(store.session(for: key))
    }

    func testHookClaimedSessionsShowTheirT3Title() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("statev2.sqlite")
        try Self.createFixtureDatabase(at: databaseURL)
        let snapshots = try XCTUnwrap(T3CodeSQLiteReader.readActiveSnapshots(databaseURL: databaseURL))
            .filter { $0.threadId == "thread-codex" }
        let nativeId = try XCTUnwrap(snapshots.first?.nativeThreadId)

        let store = SessionStore.shared
        let key = ProviderSessionKey(provider: .codex, rawSessionId: nativeId)
        defer { store.dismissSession(key) }
        let session = store.process(
            HookEvent(
                provider: .codex,
                rawSessionId: nativeId,
                transcriptPath: nil,
                cwd: "/Users/test/i-m-build-lead-for-a66677be",
                event: .userPromptSubmitted,
                status: "processing",
                userPrompt: "I'm build lead"
            )
        )
        session.updateCodexTitle("Title from Codex")

        var emitted: [HookEvent] = []
        let monitor = T3CodeSessionMonitor(
            homeURL: directory,
            isServerRunning: { true },
            hooksEnabled: { _ in true },
            activeHookSessionIDs: { [.codex: [nativeId]] },
            sleepRetirementAge: { nil },
            emitEvent: { emitted.append($0) },
            readSnapshots: { _ in nil },
            codexHomeForInstance: { _ in nil }
        )
        monitor.reconcile(snapshots: snapshots)

        XCTAssertTrue(emitted.isEmpty)
        XCTAssertEqual(store.displayTitle(for: session), "Codex Task")
        XCTAssertEqual(session.lastUserPrompt, "I'm build lead")
    }

    func testWaitingForProviderActionSetsWaitingWithoutFakePendingQuestions() {
        let store = SessionStore.shared
        let key = ProviderSessionKey(provider: .gemini, rawSessionId: "t3:waiting-test")
        defer { store.dismissSession(key) }

        _ = store.process(
            HookEvent(
                provider: .gemini,
                rawSessionId: key.rawSessionId,
                transcriptPath: nil,
                cwd: "/Users/test/mochi",
                event: .userPromptSubmitted,
                status: "processing",
                userPrompt: "Run check",
                hostBundleIdentifier: T3CodeSessionMonitor.bundleIdentifier,
                t3ThreadTitle: "T3 Waiting Thread"
            )
        )
        let session = store.process(
            HookEvent(
                provider: .gemini,
                rawSessionId: key.rawSessionId,
                transcriptPath: nil,
                cwd: "/Users/test/mochi",
                event: .permissionRequest,
                status: "waiting_for_input",
                tool: "Bash",
                hostBundleIdentifier: T3CodeSessionMonitor.bundleIdentifier,
                t3ThreadTitle: "T3 Waiting Thread",
                isWaitingForProviderAction: true
            )
        )

        XCTAssertEqual(session.task, .waiting)
        XCTAssertFalse(session.isProcessing)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(store.displayTitle(for: session), "T3 Waiting Thread")
        XCTAssertEqual(session.hostBundleIdentifier, T3CodeSessionMonitor.bundleIdentifier)
    }

    func testReaderListsWorkingSubagentsOnly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-t3-subagents-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.createFixtureDatabase(at: url)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let lineage = #"{"lineage":{"relationshipToParent":"subagent","parentThreadId":"thread-codex","rootThreadId":"thread-codex"}}"#
        XCTAssertEqual(sqlite3_exec(db, """
        CREATE TABLE orchestration_v2_projection_subagents (
            subagent_id TEXT PRIMARY KEY, child_thread_id TEXT, status TEXT NOT NULL,
            started_at TEXT, updated_at TEXT NOT NULL
        );
        INSERT INTO orchestration_v2_projection_threads VALUES
            ('native', 'proj-1', '/root/fix_clicks', 'codex', 'auto', 'default', NULL, '2026-12-07T14:34:00Z', NULL, NULL, '\(lineage)'),
            ('native-done', 'proj-1', '/root/done', 'codex', 'auto', 'default', NULL, '2026-12-07T14:34:00Z', NULL, NULL, '\(lineage)'),
            ('delegated', 'proj-1', 'Restore wake', 'claudeAgent', 'auto', 'default', NULL, '2026-12-07T14:34:00Z', NULL, NULL, '\(lineage)');
        INSERT INTO orchestration_v2_projection_runs VALUES
            ('run-delegated', 'delegated', 1, 'claudeAgent', NULL, 'running', '2026-12-07T14:35:00Z', NULL, '{}');
        INSERT INTO orchestration_v2_projection_messages VALUES
            ('msg-d', 'delegated', 'run-delegated', 'user', 0, '{"text":"Do this part"}');
        INSERT INTO orchestration_v2_projection_subagents VALUES
            ('sa-1', 'native', 'running', '2026-12-07T14:34:00Z', '2026-12-07T14:34:00Z'),
            ('sa-2', 'native-done', 'completed', '2026-12-07T14:34:00Z', '2026-12-07T14:34:00Z'),
            ('sa-3', 'delegated', 'running', '2026-12-07T14:34:00Z', '2026-12-07T14:34:00Z');
        """, nil, nil, nil), SQLITE_OK)

        let snapshots = try XCTUnwrap(T3CodeSQLiteReader.readActiveSnapshots(databaseURL: url))
        let subagents = Dictionary(uniqueKeysWithValues: snapshots.filter(\.isSubagent).map { ($0.threadId, $0) })
        XCTAssertEqual(Set(subagents.keys), ["native", "delegated"])
        XCTAssertEqual(subagents["native"]?.title, "Fix clicks")
        XCTAssertEqual(subagents["native"]?.runId, "sa-1")
        XCTAssertEqual(subagents["native"]?.runStatus, "running")
        XCTAssertEqual(subagents["native"]?.parentThreadId, "thread-codex")
        XCTAssertEqual(subagents["delegated"]?.runId, "run-delegated")
        XCTAssertNil(subagents["delegated"]?.userPrompt)
        XCTAssertTrue(snapshots.contains { $0.threadId == "thread-codex" && !$0.isSubagent })
    }

    func testSubagentsCountOnTheirChatAndLeaveWhenDone() throws {
        let store = SessionStore.shared
        let ids = ["native-parent", "native-claude"]
        let hookedParent = ProviderSessionKey(provider: .codex, rawSessionId: ids[0])
        let hookedChild = ProviderSessionKey(provider: .claude, rawSessionId: ids[1])
        func hook(_ key: ProviderSessionKey, _ event: NormalizedAgentEvent, _ status: String) {
            _ = store.process(HookEvent(
                provider: key.provider, rawSessionId: key.rawSessionId, transcriptPath: nil, cwd: "/tmp/app",
                event: event, status: status, interactive: true
            ))
        }
        let monitor = T3CodeSessionMonitor(
            homeURL: URL(fileURLWithPath: "/var/empty"),
            hooksEnabled: { _ in true },
            activeHookSessionIDs: { [.codex: [ids[0]], .claude: [ids[1]]] },
            emitEvent: { _ = store.process($0) },
            readSnapshots: { _ in nil },
            codexHomeForInstance: { _ in nil }
        )
        func thread(_ id: String, _ provider: AgentProvider, native: String? = nil, parent: String? = nil) -> T3CodeThreadSnapshot {
            T3CodeThreadSnapshot(
                threadId: id, nativeThreadId: native, provider: provider, title: id, cwd: "/tmp/app",
                runtimeMode: nil, interactionMode: nil, providerSessionStatus: "ready", runId: "run-\(id)",
                runStatus: "running", runRequestedAt: Date(), runStartedAt: Date(), runCompletedAt: nil,
                pendingRequestId: nil, pendingRequestKind: nil, userPrompt: nil, assistantMessageId: nil,
                assistantMessage: nil, toolItems: [], updatedAt: Date(),
                isSubagent: parent != nil, parentThreadId: parent, rootThreadId: parent == nil ? nil : "chat"
            )
        }
        hook(hookedParent, .userPromptSubmitted, "processing")
        hook(hookedChild, .userPromptSubmitted, "processing")
        defer { for key in [hookedParent, hookedChild] where store.session(for: key) != nil { hook(key, .sessionEnded, "ended") } }

        let chat = thread("chat", .codex, native: ids[0])
        monitor.reconcile(snapshots: [
            chat,
            thread("delegated", .claude, native: ids[1], parent: "chat"),
            thread("ui", .codex, parent: "chat"),
            thread("nested", .codex, parent: "ui"),
        ])
        let parent = try XCTUnwrap(store.session(for: hookedParent))
        XCTAssertEqual(store.subagentCount(for: parent), 3)
        XCTAssertEqual(store.listedSessions.map(\.sessionKey), [hookedParent])

        monitor.reconcile(snapshots: [chat])
        XCTAssertEqual(store.sessions.keys.map(\.rawSessionId), [ids[0]])

        // A hook that arrives late must not leave the finished subagent behind as a chat.
        hook(hookedChild, .stop, "waiting_for_input")
        monitor.reconcile(snapshots: [chat])
        XCTAssertNil(store.session(for: hookedChild))
    }

    func testAStoppedChatStaysWhileItsSubagentsWork() throws {
        let store = SessionStore.shared
        let hookedKey = ProviderSessionKey(provider: .claude, rawSessionId: "native-chat")
        let keptKey = ProviderSessionKey(provider: .claude, rawSessionId: "t3:chat")
        var now = Date()
        func hook(_ event: NormalizedAgentEvent, _ status: String) {
            _ = store.process(HookEvent(
                provider: .claude, rawSessionId: hookedKey.rawSessionId, transcriptPath: nil, cwd: "/tmp/app",
                event: event, status: status, interactive: true
            ))
        }
        let monitor = T3CodeSessionMonitor(
            homeURL: URL(fileURLWithPath: "/var/empty"),
            hooksEnabled: { _ in true },
            activeHookSessionIDs: { store.session(for: hookedKey) == nil ? [:] : [.claude: [hookedKey.rawSessionId]] },
            now: { now },
            emitEvent: { _ = store.process($0) },
            readSnapshots: { _ in nil },
            codexHomeForInstance: { _ in nil }
        )
        func chat(_ provider: String, run: String = "run-1", status: String = "completed") -> T3CodeThreadSnapshot {
            T3CodeThreadSnapshot(
                threadId: "chat", nativeThreadId: hookedKey.rawSessionId, provider: .claude, title: "Audit", cwd: "/tmp/app",
                runtimeMode: nil, interactionMode: nil, providerSessionStatus: provider, runId: run,
                runStatus: status, runRequestedAt: nil, runStartedAt: nil, runCompletedAt: now.addingTimeInterval(-7200),
                pendingRequestId: nil, pendingRequestKind: nil, userPrompt: nil, assistantMessageId: nil,
                assistantMessage: nil, toolItems: [], updatedAt: nil
            )
        }
        let subagent = T3CodeThreadSnapshot(
            threadId: "review", nativeThreadId: nil, provider: .codex, title: "Review", cwd: "/tmp/app",
            runtimeMode: nil, interactionMode: nil, providerSessionStatus: "ready", runId: "run-review",
            runStatus: "running", runRequestedAt: now, runStartedAt: now, runCompletedAt: nil,
            pendingRequestId: nil, pendingRequestKind: nil, userPrompt: nil, assistantMessageId: nil,
            assistantMessage: nil, toolItems: [], updatedAt: now,
            isSubagent: true, parentThreadId: "chat", rootThreadId: "chat"
        )
        defer { monitor.applyPollResult(serverRunning: false, snapshots: nil) }

        hook(.userPromptSubmitted, "processing")
        monitor.reconcile(snapshots: [chat("ready"), subagent])
        XCTAssertEqual(store.listedSessions.map(\.sessionKey), [hookedKey])

        // T3 stops the waiting agent, which ends the hook's session.
        hook(.sessionEnded, "ended")
        for _ in 0..<3 {
            monitor.reconcile(snapshots: [chat("stopped"), subagent])
            XCTAssertEqual(store.listedSessions.map(\.sessionKey), [keptKey])
            now += 600
        }
        let kept = try XCTUnwrap(store.session(for: keptKey))
        XCTAssertEqual(store.subagentCount(for: kept), 1)
        XCTAssertEqual(kept.t3Title, "Audit")
        XCTAssertFalse(kept.isProcessing)

        // It stays a moment for the chat to pick up the result, then leaves.
        now -= 600
        monitor.reconcile(snapshots: [chat("stopped")])
        XCTAssertNotNil(store.session(for: keptKey))
        now += 61
        monitor.reconcile(snapshots: [chat("stopped")])
        XCTAssertTrue(store.sessions.isEmpty)

        // New subagents bring it back, and a chat that goes on stays without them.
        monitor.reconcile(snapshots: [chat("stopped"), subagent])
        XCTAssertEqual(store.listedSessions.map(\.sessionKey), [keptKey])
        monitor.reconcile(snapshots: [chat("ready", run: "run-2", status: "running")])
        now += 61
        monitor.reconcile(snapshots: [chat("ready", run: "run-2", status: "running")])
        XCTAssertEqual(store.sessions.keys.map(\.rawSessionId), [keptKey.rawSessionId])
    }

    private static func monitor(
        hasSessionInStore: @escaping @MainActor (ProviderSessionKey) -> Bool = { SessionStore.shared.session(for: $0) != nil },
        emitEvent: @escaping @MainActor (HookEvent) -> Void
    ) -> T3CodeSessionMonitor {
        T3CodeSessionMonitor(
            homeURL: URL(fileURLWithPath: "/var/empty"),
            hooksEnabled: { _ in true },
            activeHookSessionIDs: { [:] },
            sleepRetirementAge: { nil },
            hasSessionInStore: hasSessionInStore,
            emitEvent: emitEvent,
            readSnapshots: { _ in nil },
            codexHomeForInstance: { _ in nil }
        )
    }

    private static func thread(
        provider: AgentProvider = .gemini,
        run: String = "run-1",
        request: String? = nil,
        kind: String? = nil,
        tools: [T3CodeToolItemSnapshot] = []
    ) -> T3CodeThreadSnapshot {
        T3CodeThreadSnapshot(
            threadId: "chat", nativeThreadId: nil, provider: provider, title: "Chat", cwd: "/tmp/app",
            runtimeMode: nil, interactionMode: nil, providerSessionStatus: "ready", runId: run,
            runStatus: "running", runRequestedAt: Date(), runStartedAt: Date(), runCompletedAt: nil,
            pendingRequestId: request, pendingRequestKind: kind, userPrompt: "Go", assistantMessageId: nil,
            assistantMessage: nil, toolItems: tools, updatedAt: Date()
        )
    }

    private static func createFixtureDatabase(at url: URL) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let sql = """
        CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT NOT NULL);
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL,
            default_provider TEXT NOT NULL, runtime_mode TEXT NOT NULL, interaction_mode TEXT NOT NULL,
            active_provider_thread_id TEXT, updated_at TEXT NOT NULL, archived_at TEXT, deleted_at TEXT,
            payload_json TEXT NOT NULL
        );
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT PRIMARY KEY, thread_id TEXT, provider TEXT NOT NULL,
            status TEXT NOT NULL, updated_at TEXT NOT NULL, driver TEXT
        );
        CREATE TABLE orchestration_v2_projection_runs (
            run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, ordinal INTEGER NOT NULL,
            provider TEXT NOT NULL, provider_thread_id TEXT, status TEXT NOT NULL,
            requested_at TEXT NOT NULL, completed_at TEXT, payload_json TEXT NOT NULL
        );
        CREATE TABLE orchestration_v2_projection_runtime_requests (
            runtime_request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, kind TEXT NOT NULL, status TEXT NOT NULL
        );
        CREATE TABLE provider_session_runtime (
            thread_id TEXT PRIMARY KEY, resume_cursor_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_turn_items (
            turn_item_id TEXT PRIMARY KEY, run_id TEXT, ordinal INTEGER NOT NULL,
            type TEXT NOT NULL, status TEXT NOT NULL, payload_json TEXT NOT NULL
        );
        CREATE TABLE orchestration_v2_projection_messages (
            message_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, run_id TEXT,
            role TEXT NOT NULL, streaming INTEGER NOT NULL, payload_json TEXT NOT NULL
        );

        INSERT INTO projection_projects VALUES ('proj-1', '/Users/test/mochi');
        INSERT INTO orchestration_v2_projection_threads VALUES (
            'thread-agy', 'proj-1', 'Mochi T3 Support', 'antigravity', 'full-access', 'default',
            'provider-thread:provider:antigravity:native-thread:pending:run1', '2026-12-07T14:35:00Z',
            NULL, NULL, '{"lineage":{"relationshipToParent":null}}'
        );
        INSERT INTO orchestration_v2_projection_threads VALUES (
            'thread-codex', 'proj-1', 'Codex Task', 'codex', 'auto', 'default',
            'provider-thread:provider:codex:provider-instance:codex:native-thread:01a232a4-c6f6-7280-9486-7b8e430baec5',
            '2026-12-07T14:34:00Z', NULL, NULL,
            '{"worktreePath":"/Users/test/mochi/.worktrees/feature","lineage":{"relationshipToParent":null}}'
        );
        INSERT INTO orchestration_v2_projection_threads VALUES (
            'thread-subagent', 'proj-1', 'Subagent', 'antigravity', 'auto', 'default',
            NULL, '2026-12-07T14:34:00Z', NULL, NULL,
            '{"lineage":{"relationshipToParent":"subagent"}}'
        );
        INSERT INTO orchestration_v2_projection_provider_sessions VALUES
            ('ps-1', 'thread-agy', 'antigravity', 'ready', '2026-12-07T14:35:00Z', 'antigravity'),
            ('ps-2', 'thread-codex', 'codex', 'ready', '2026-12-07T14:34:00Z', 'codex'),
            ('ps-3', 'thread-subagent', 'antigravity', 'ready', '2026-12-07T14:34:00Z', 'antigravity');
        INSERT INTO orchestration_v2_projection_runs VALUES
            ('run-agy', 'thread-agy', 1, 'antigravity', NULL, 'running', '2026-12-07T14:35:00Z', NULL, '{"startedAt":"2026-12-07T14:35:01Z"}'),
            ('run-codex', 'thread-codex', 1, 'codex', NULL, 'running', '2026-12-07T14:34:00Z', NULL, '{"startedAt":"2026-12-07T14:34:01Z"}');
        INSERT INTO orchestration_v2_projection_runtime_requests VALUES
            ('req-1', 'thread-codex', 'command', 'pending');
        INSERT INTO orchestration_v2_projection_messages VALUES
            ('msg-u1', 'thread-agy', 'run-agy', 'user', 0, '{"text":"Add T3 Code support"}');
        INSERT INTO orchestration_v2_projection_turn_items VALUES
            ('item-1', 'run-agy', 1, 'command_execution', 'completed', '{"input":"swift test","title":"Ran command"}'),
            ('item-2', 'run-agy', 2, 'dynamic_tool', 'running', '{"toolName":"Read","input":{"Path":"/Users/test/mochi/README.md"}}');
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown sqlite error"
            sqlite3_free(errMsg)
            XCTFail("SQLite fixture setup failed: \(msg)")
        }
    }
}
