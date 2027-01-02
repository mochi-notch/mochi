import Darwin
import Foundation
import SQLite3

nonisolated struct T3CodeToolItemSnapshot: Equatable, Sendable {
    let id: String
    let type: String
    let status: String
    let toolName: String
    let toolInput: [String: String]
}

nonisolated struct T3CodeThreadSnapshot: Equatable, Sendable {
    let threadId: String
    let nativeThreadId: String?
    let provider: AgentProvider
    let title: String?
    let cwd: String
    let runtimeMode: String?
    let interactionMode: String?
    let providerSessionStatus: String?
    let runId: String?
    let runStatus: String?
    let runRequestedAt: Date?
    let runStartedAt: Date?
    let runCompletedAt: Date?
    let pendingRequestId: String?
    let pendingRequestKind: String?
    let userPrompt: String?
    let assistantMessageId: String?
    let assistantMessage: String?
    let toolItems: [T3CodeToolItemSnapshot]
    let updatedAt: Date?
    /// T3's own ID for the configured provider, such as `codex_business`; it tells accounts apart.
    var providerInstanceId: String? = nil
    /// Working for another chat. T3 lists these only while they work.
    var isSubagent = false
    var parentThreadId: String? = nil
    var rootThreadId: String? = nil

    var latestActivityDate: Date? {
        [runCompletedAt, runStartedAt, runRequestedAt, updatedAt].compactMap { $0 }.max()
    }
}

nonisolated enum T3CodeProviderMapper {
    static func agentProvider(from rawProvider: String?) -> AgentProvider? {
        switch rawProvider?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "antigravity":
            return .gemini
        case "codex":
            return .codex
        case "claudeAgent", "claude":
            return .claude
        default:
            return nil
        }
    }

    /// The provider behind one of T3's drivers, including those only T3 knows.
    static func provider(driver: String) -> AgentProvider {
        // Grok's own command-line tool, which T3 still lists apart, goes with Grok Build.
        agentProvider(from: driver) ?? .t3(driver: driver == "grok" ? AgentProvider.grokDriver : driver)
    }

    /// T3's drivers that Mochi has no integration of its own for, and what T3 calls them.
    private static let otherDriverNames = [
        "cursor": "Grok Build", "grok": "Grok Build", "opencode": "OpenCode", "githubCopilot": "GitHub Copilot",
        "kiro": "Kiro", "muse": "Muse Code", "pi": "Pi", "fx": "fx", "acpRegistry": "ACP",
    ]

    static func driverName(_ driver: String) -> String {
        otherDriverNames[driver] ?? driver.prefix(1).uppercased() + driver.dropFirst()
    }

    /// The provider of a T3 instance when nothing says which driver runs it. T3 starts an instance's ID
    /// with its driver: "codex", then "codex_business" for a second account.
    static func provider(instanceId: String?) -> AgentProvider? {
        guard let instanceId else { return nil }
        if let known = agentProvider(from: instanceId) { return known }
        let drivers = ["antigravity", "claudeAgent", "claude", "codex"] + otherDriverNames.keys
        return drivers
            .filter { instanceId == $0 || instanceId.hasPrefix($0 + "_") || instanceId.hasPrefix($0 + "-") }
            .max { $0.count < $1.count }
            .map(provider(driver:))
    }

    /// Codex names its subagents by path: "/root/monitor" reads as "Monitor", like in T3 Code.
    static func subagentTitle(_ title: String) -> String {
        guard title.hasPrefix("/root/"), let name = title.split(separator: "/").last else { return title }
        let words = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    static func permissionMode(runtimeMode: String?, interactionMode: String?) -> String? {
        if interactionMode == "plan" {
            return "plan"
        }
        switch runtimeMode {
        case "full-access":
            return CodexPermissionMode.fullAccess
        case "auto":
            return "auto"
        case "auto-accept-edits":
            return "acceptEdits"
        case "approval-required":
            return "default"
        default:
            return nil
        }
    }

    static func nativeThreadId(
        provider: AgentProvider,
        activeProviderThreadId: String?,
        runProviderThreadId: String?,
        resumeCursorJSON: String?,
        resolveOpaqueId: (String) -> String? = { _ in nil }
    ) -> String? {
        guard provider == .codex || provider == .claude else { return nil }
        for case let candidate? in [runProviderThreadId, activeProviderThreadId] {
            if let extracted = extractNativeThreadId(from: candidate) ?? resolveOpaqueId(candidate) {
                return extracted
            }
        }
        if let resumeCursorJSON,
           let data = resumeCursorJSON.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["threadId", "sessionId"] {
                if let value = json[key] as? String, !value.isEmpty {
                    return value
                }
            }
        }
        return nil
    }

    private static func extractNativeThreadId(from raw: String?) -> String? {
        guard let raw, let marker = raw.range(of: ":native-thread:") else { return nil }
        let suffix = String(raw[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !suffix.isEmpty, !suffix.hasPrefix("pending:") else { return nil }
        return suffix
    }
}

nonisolated enum T3CodeSQLiteReader {
    private static let activeStatuses = "('queued', 'preparing', 'starting', 'pending', 'running', 'waiting')"

    // Subagents a provider starts itself have no runs, so their status is in a table older T3 builds lack.
    private static let subagentTableJoin = """
    LEFT JOIN orchestration_v2_projection_subagents sa
        ON sa.rowid = (
            SELECT sa2.rowid
            FROM orchestration_v2_projection_subagents sa2
            WHERE sa2.child_thread_id = t.thread_id AND sa2.status IN \(activeStatuses)
            ORDER BY sa2.updated_at DESC, sa2.rowid DESC
            LIMIT 1
        )
    """
    private static let noSubagentTableJoin =
        "LEFT JOIN (SELECT NULL AS subagent_id, NULL AS status, NULL AS started_at) sa ON 0"

    // Older T3 builds may lack the date. Rows are numbered as they are added, so that order is the next best.
    private static let requestOrders = ["rr.created_at, rr.runtime_request_id", "rr.rowid"]

    private static func activeThreadsQuery(subagentJoin: String, requestOrder: String) -> String {
    """
    WITH latest_run AS (
        SELECT r1.thread_id, r1.run_id, r1.provider, r1.provider_thread_id,
               r1.status, r1.requested_at, r1.completed_at, r1.payload_json
        FROM orchestration_v2_projection_runs r1
        WHERE r1.ordinal = (
            SELECT MAX(r2.ordinal)
            FROM orchestration_v2_projection_runs r2
            WHERE r2.thread_id = r1.thread_id
        )
    )
    SELECT
        t.thread_id,
        t.title,
        t.default_provider,
        t.runtime_mode,
        t.interaction_mode,
        t.active_provider_thread_id,
        t.updated_at,
        COALESCE(NULLIF(json_extract(t.payload_json, '$.worktreePath'), ''), p.workspace_root, '') AS cwd,
        ps.driver AS ps_driver,
        ps.provider AS ps_provider,
        ps.status AS ps_status,
        ps.updated_at AS ps_updated_at,
        COALESCE(lr.run_id, sa.subagent_id) AS run_id,
        lr.provider AS run_provider,
        lr.provider_thread_id AS run_provider_thread_id,
        CASE WHEN lr.run_id IS NULL THEN sa.status ELSE lr.status END AS run_status,
        lr.requested_at AS run_requested_at,
        lr.completed_at AS run_completed_at,
        COALESCE(json_extract(lr.payload_json, '$.startedAt'), sa.started_at) AS run_started_at,
        pr.runtime_request_id,
        pr.kind AS pending_kind,
        psr.resume_cursor_json,
        (COALESCE(json_extract(t.payload_json, '$.lineage.relationshipToParent'), '') = 'subagent'
            OR json_type(t.payload_json, '$.delegatedFrom') IS 'object') AS is_subagent,
        json_extract(t.payload_json, '$.lineage.parentThreadId') AS parent_thread_id,
        json_extract(t.payload_json, '$.lineage.rootThreadId') AS root_thread_id
    FROM orchestration_v2_projection_threads t
    LEFT JOIN projection_projects p ON t.project_id = p.project_id
    LEFT JOIN orchestration_v2_projection_provider_sessions ps
        ON ps.rowid = (
            SELECT ps2.rowid
            FROM orchestration_v2_projection_provider_sessions ps2
            WHERE ps2.thread_id = t.thread_id
            ORDER BY ps2.updated_at DESC, ps2.rowid DESC
            LIMIT 1
        )
    LEFT JOIN latest_run lr ON lr.thread_id = t.thread_id
    LEFT JOIN orchestration_v2_projection_runtime_requests pr
        ON pr.rowid = (
            SELECT rr.rowid
            FROM orchestration_v2_projection_runtime_requests rr
            WHERE rr.thread_id = t.thread_id AND rr.status = 'pending'
            ORDER BY \(requestOrder)
            LIMIT 1
        )
    LEFT JOIN provider_session_runtime psr ON psr.thread_id = t.thread_id
    \(subagentJoin)
    WHERE t.deleted_at IS NULL
      AND t.archived_at IS NULL
      AND COALESCE(json_extract(t.payload_json, '$.lineage.sideChat'), 0) <> 1
      AND COALESCE(json_extract(t.payload_json, '$.lineage.workflowStep'), 0) <> 1
      AND (
          (ps.provider_session_id IS NOT NULL AND NOT is_subagent)
          OR lr.status IN \(activeStatuses)
          OR (lr.run_id IS NULL AND sa.subagent_id IS NOT NULL)
          OR pr.runtime_request_id IS NOT NULL
      );
    """
    }

    // Recent T3 builds keep the hook session ID separately from the opaque
    // provider thread ID. A separate lookup keeps older databases readable.
    private static let nativeThreadQuery = """
    SELECT NULLIF(json_extract(payload_json, '$.nativeThreadRef.nativeId'), '')
    FROM orchestration_v2_projection_provider_threads
    WHERE provider_thread_id = ? AND thread_id = ?
      AND json_extract(payload_json, '$.nativeThreadRef.strength') = 'strong';
    """

    // What an instance with a custom ID actually runs.
    private static let threadDriverQuery = """
    SELECT COALESCE(json_extract(payload_json, '$.driver'), json_extract(payload_json, '$.nativeThreadRef.driver'))
    FROM orchestration_v2_projection_provider_threads
    WHERE provider_thread_id = ? AND thread_id = ?;
    """

    private static let runToolItemsQuery = """
    SELECT turn_item_id, type, status, payload_json
    FROM orchestration_v2_projection_turn_items
    WHERE run_id = ?
      AND type IN ('command_execution', 'dynamic_tool', 'file_change', 'file_search', 'web_search')
    ORDER BY ordinal ASC;
    """

    // The same items without their payloads, which are long and rarely change.
    private static let runToolItemStampsQuery = """
    SELECT rowid, turn_item_id, type, status, updated_at, octet_length(payload_json)
    FROM orchestration_v2_projection_turn_items
    WHERE run_id = ?
      AND type IN ('command_execution', 'dynamic_tool', 'file_change', 'file_search', 'web_search')
    ORDER BY ordinal ASC;
    """

    private static let toolItemPayloadQuery =
        "SELECT payload_json FROM orchestration_v2_projection_turn_items WHERE rowid = ?;"

    // Finding the newest message first saves reading the text of every earlier one.
    private static let latestRunUserPromptQuery = """
    SELECT json_extract(payload_json, '$.text')
    FROM orchestration_v2_projection_messages
    WHERE rowid = (
        SELECT MAX(rowid)
        FROM orchestration_v2_projection_messages
        WHERE thread_id = ? AND role = 'user' AND run_id = ?
    );
    """

    private static let latestThreadUserPromptQuery = """
    SELECT json_extract(payload_json, '$.text')
    FROM orchestration_v2_projection_messages
    WHERE rowid = (
        SELECT MAX(rowid)
        FROM orchestration_v2_projection_messages
        WHERE thread_id = ? AND role = 'user'
    );
    """

    private static let latestRunAssistantMessageQuery = """
    SELECT message_id, json_extract(payload_json, '$.text')
    FROM orchestration_v2_projection_messages
    WHERE thread_id = ?
      AND run_id = ?
      AND role = 'assistant'
      AND streaming = 0
    ORDER BY rowid DESC
    LIMIT 1;
    """

    /// What a read worked out, so the next one can reuse whatever is still the same.
    struct Memory {
        fileprivate struct ToolItem {
            let id: String
            let type: String
            let status: String
            let updatedAt: String?
            let payloadLength: Int64
            /// Nil if the payload can't be read, so it isn't tried again until it changes.
            let item: T3CodeToolItemSnapshot?
        }

        /// By run, then by row.
        fileprivate var toolItems: [String: [Int64: ToolItem]] = [:]
        fileprivate var dates: [String: Date] = [:]
    }

    /// One open connection. The thread list stays open until the end, so everything read belongs to one moment.
    private final class Connection {
        private let db: OpaquePointer
        /// Nil reads everything anew.
        let earlier: Memory?
        var memory = Memory()
        /// Something went wrong on the way, so what was read may be incomplete.
        private(set) var hasFailed = false
        private var statements: [String: OpaquePointer?] = [:]

        init(db: OpaquePointer, earlier: Memory?) {
            self.db = db
            self.earlier = earlier
        }

        /// Nil if this database has no such table or column.
        func statement(_ query: String, _ bindings: [String]) -> OpaquePointer? {
            let statement: OpaquePointer
            if let prepared = statements[query] {
                guard let prepared else { return nil }
                sqlite3_reset(prepared)
                statement = prepared
            } else {
                var prepared: OpaquePointer?
                check(sqlite3_prepare_v2(db, query, -1, &prepared, nil))
                statements[query] = .some(prepared)
                guard let prepared else { return nil }
                statement = prepared
            }
            for (index, value) in bindings.enumerated() {
                sqlite3_bind_text(statement, Int32(index + 1), value, -1, sqliteTransient)
            }
            return statement
        }

        func nextRow(_ statement: OpaquePointer) -> Bool {
            let result = sqlite3_step(statement)
            if result != SQLITE_DONE { check(result) }
            return result == SQLITE_ROW
        }

        /// A plain error is an older database or unreadable JSON, which only leaves that detail out.
        private func check(_ result: Int32) {
            if ![SQLITE_OK, SQLITE_ROW, SQLITE_ERROR].contains(result & 0xff) { hasFailed = true }
        }

        func close() {
            statements.values.forEach { sqlite3_finalize($0) }
            statements.removeAll()
            sqlite3_close_v2(db)
        }
    }

    static func readActiveSnapshots(databaseURL: URL) -> [T3CodeThreadSnapshot]? {
        read(databaseURL: databaseURL, reusing: nil)?.snapshots
    }

    /// Returns nil if any part could not be read.
    static func read(
        databaseURL: URL,
        reusing earlier: Memory?
    ) -> (snapshots: [T3CodeThreadSnapshot], memory: Memory)? {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return nil
        }

        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(databaseURL.path, &db, openFlags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close_v2(db) }
            return nil
        }
        let connection = Connection(db: db, earlier: earlier)
        defer { connection.close() }
        sqlite3_busy_timeout(db, 100)

        let queries = [subagentTableJoin, noSubagentTableJoin].lazy.flatMap { join in
            requestOrders.lazy.map { activeThreadsQuery(subagentJoin: join, requestOrder: $0) }
        }
        var statement: OpaquePointer?
        for query in queries where statement == nil {
            sqlite3_prepare_v2(db, query, -1, &statement, nil)
        }
        guard let statement else { return nil }
        defer { sqlite3_finalize(statement) }

        var snapshots: [T3CodeThreadSnapshot] = []
        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_ROW {
                if let snapshot = parseThreadRow(statement: statement, connection: connection) {
                    snapshots.append(snapshot)
                }
            } else if stepResult == SQLITE_DONE {
                break
            } else {
                return nil
            }
        }
        return connection.hasFailed ? nil : (snapshots, connection.memory)
    }

    private static func parseThreadRow(statement: OpaquePointer, connection: Connection) -> T3CodeThreadSnapshot? {
        guard let threadId = columnText(statement, 0), !threadId.isEmpty else { return nil }
        let isSubagent = sqlite3_column_int(statement, 22) != 0
        let title = columnText(statement, 1).map { isSubagent ? T3CodeProviderMapper.subagentTitle($0) : $0 }
        let defaultProvider = columnText(statement, 2)
        let runtimeMode = columnText(statement, 3)
        let interactionMode = columnText(statement, 4)
        let activeProviderThreadId = columnText(statement, 5)
        let threadUpdatedAt = columnDate(statement, 6, connection: connection)
        let cwd = columnText(statement, 7) ?? ""
        let psDriver = columnText(statement, 8)
        let psProvider = columnText(statement, 9)
        let psStatus = columnText(statement, 10)
        let psUpdatedAt = columnDate(statement, 11, connection: connection)
        let runId = columnText(statement, 12)
        let runProvider = columnText(statement, 13)
        let runProviderThreadId = columnText(statement, 14)
        let runStatus = columnText(statement, 15)
        let runRequestedAt = columnDate(statement, 16, connection: connection)
        let runCompletedAt = columnDate(statement, 17, connection: connection)
        let runStartedAt = columnDate(statement, 18, connection: connection)
        let pendingRequestId = columnText(statement, 19)
        let pendingRequestKind = columnText(statement, 20)
        let resumeCursorJSON = columnText(statement, 21)

        // T3 names a run's provider after the configured instance ("codex_business"), so an unknown
        // name needs its driver. The session's driver counts only when it is for the same instance.
        let instanceId = runProvider ?? psProvider ?? defaultProvider
        let sessionDriver = psProvider == instanceId ? psDriver : nil
        guard let provider = T3CodeProviderMapper.agentProvider(from: instanceId)
            ?? sessionDriver.flatMap(storableProvider(driver:))
            ?? (runProviderThreadId ?? activeProviderThreadId).flatMap({
                readSingleText(query: threadDriverQuery, bindings: [$0, threadId], connection: connection)
            }).flatMap(storableProvider(driver:))
            ?? T3CodeProviderMapper.provider(instanceId: instanceId) else {
            return nil
        }

        let nativeThreadId = T3CodeProviderMapper.nativeThreadId(
            provider: provider,
            activeProviderThreadId: activeProviderThreadId,
            runProviderThreadId: runProviderThreadId,
            resumeCursorJSON: resumeCursorJSON
        ) { providerThreadId in
            readSingleText(query: nativeThreadQuery, bindings: [providerThreadId, threadId], connection: connection)
        }

        let toolItems = runId.map { readToolItems(runId: $0, connection: connection) } ?? []
        // The chat wrote a subagent's prompt, so it says nothing about the user.
        let userPrompt = isSubagent ? nil : readUserPrompt(threadId: threadId, runId: runId, connection: connection)
        let assistant = runId.flatMap { readAssistantMessage(threadId: threadId, runId: $0, connection: connection) }
        let updatedAt = [psUpdatedAt, threadUpdatedAt].compactMap { $0 }.max()

        return T3CodeThreadSnapshot(
            threadId: threadId,
            nativeThreadId: nativeThreadId,
            provider: provider,
            title: title,
            cwd: cwd,
            runtimeMode: runtimeMode,
            interactionMode: interactionMode,
            providerSessionStatus: psStatus,
            runId: runId,
            runStatus: runStatus,
            runRequestedAt: runRequestedAt,
            runStartedAt: runStartedAt,
            runCompletedAt: runCompletedAt,
            pendingRequestId: pendingRequestId,
            pendingRequestKind: pendingRequestKind,
            userPrompt: userPrompt,
            assistantMessageId: assistant?.id,
            assistantMessage: assistant?.text,
            toolItems: toolItems,
            updatedAt: updatedAt,
            providerInstanceId: instanceId,
            isSubagent: isSubagent,
            parentThreadId: columnText(statement, 23),
            rootThreadId: columnText(statement, 24)
        )
    }

    /// Nil for a name that couldn't be part of a session's ID.
    private static func storableProvider(driver: String) -> AgentProvider? {
        AgentProvider(rawValue: T3CodeProviderMapper.provider(driver: driver).rawValue)
    }

    private static func readToolItems(runId: String, connection: Connection) -> [T3CodeToolItemSnapshot] {
        guard let earlier = connection.earlier,
              let statement = connection.statement(runToolItemStampsQuery, [runId]) else {
            return readAllToolItems(runId: runId, connection: connection)
        }
        let known = earlier.toolItems[runId] ?? [:]
        var current: [Int64: Memory.ToolItem] = [:]
        var items: [T3CodeToolItemSnapshot] = []
        while connection.nextRow(statement) {
            guard let id = columnText(statement, 1),
                  let type = columnText(statement, 2),
                  let status = columnText(statement, 3) else {
                continue
            }
            let row = sqlite3_column_int64(statement, 0)
            let updatedAt = columnText(statement, 4)
            let payloadLength = sqlite3_column_int64(statement, 5)
            let entry: Memory.ToolItem
            if let old = known[row], old.id == id, old.type == type, old.status == status,
               old.updatedAt == updatedAt, old.payloadLength == payloadLength {
                entry = old
            } else {
                let payload = readSingleText(query: toolItemPayloadQuery, bindings: [String(row)], connection: connection)
                entry = Memory.ToolItem(
                    id: id, type: type, status: status, updatedAt: updatedAt, payloadLength: payloadLength,
                    item: payload.flatMap { parseToolItem(id: id, type: type, status: status, payloadJSON: $0) }
                )
            }
            current[row] = entry
            if let item = entry.item { items.append(item) }
        }
        connection.memory.toolItems[runId] = current
        return items
    }

    private static func readAllToolItems(runId: String, connection: Connection) -> [T3CodeToolItemSnapshot] {
        guard let statement = connection.statement(runToolItemsQuery, [runId]) else { return [] }
        var items: [T3CodeToolItemSnapshot] = []
        while connection.nextRow(statement) {
            guard let id = columnText(statement, 0),
                  let type = columnText(statement, 1),
                  let status = columnText(statement, 2),
                  let payload = columnText(statement, 3),
                  let item = parseToolItem(id: id, type: type, status: status, payloadJSON: payload) else {
                continue
            }
            items.append(item)
        }
        return items
    }

    private static func readUserPrompt(threadId: String, runId: String?, connection: Connection) -> String? {
        if let runId, let runPrompt = readSingleText(
            query: latestRunUserPromptQuery,
            bindings: [threadId, runId],
            connection: connection
        ) {
            return runPrompt
        }
        return readSingleText(query: latestThreadUserPromptQuery, bindings: [threadId], connection: connection)
    }

    private static func readAssistantMessage(
        threadId: String,
        runId: String,
        connection: Connection
    ) -> (id: String, text: String)? {
        guard let statement = connection.statement(latestRunAssistantMessageQuery, [threadId, runId]),
              connection.nextRow(statement),
              let id = columnText(statement, 0),
              let text = columnText(statement, 1),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return (id: id, text: text)
    }

    private static func readSingleText(query: String, bindings: [String], connection: Connection) -> String? {
        guard let statement = connection.statement(query, bindings), connection.nextRow(statement) else { return nil }
        return columnText(statement, 0)
    }

    static func parseToolItem(
        id: String,
        type: String,
        status: String,
        payloadJSON: String
    ) -> T3CodeToolItemSnapshot? {
        guard let data = payloadJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let title = json["title"] as? String
        switch type {
        case "command_execution":
            let command = (json["input"] as? String) ?? (json["command"] as? String) ?? title
            let toolInput = command.flatMap { $0.isEmpty ? nil : ["command": String($0.prefix(2000))] } ?? [:]
            return T3CodeToolItemSnapshot(id: id, type: type, status: status, toolName: "Bash", toolInput: toolInput)

        case "file_change":
            let filePath = (json["fileName"] as? String)
                ?? (json["filePath"] as? String)
                ?? (json["path"] as? String)
                ?? title
            let toolInput = filePath.flatMap { $0.isEmpty ? nil : ["file_path": String($0.prefix(2000))] } ?? [:]
            return T3CodeToolItemSnapshot(id: id, type: type, status: status, toolName: "Edit", toolInput: toolInput)

        case "file_search":
            let pattern = (json["pattern"] as? String) ?? (json["query"] as? String) ?? title
            let toolInput = pattern.flatMap { $0.isEmpty ? nil : ["pattern": String($0.prefix(2000))] } ?? [:]
            return T3CodeToolItemSnapshot(id: id, type: type, status: status, toolName: "Grep", toolInput: toolInput)

        case "web_search":
            let description = (json["query"] as? String) ?? title
            let toolInput = description.flatMap { $0.isEmpty ? nil : ["description": String($0.prefix(2000))] } ?? [:]
            return T3CodeToolItemSnapshot(id: id, type: type, status: status, toolName: "WebSearch", toolInput: toolInput)

        case "dynamic_tool":
            let rawToolName = (json["toolName"] as? String) ?? title ?? "Tool"
            let normalizedTool = normalizeDynamicToolName(rawToolName)
            let input = json["input"] as? [String: Any]
            var toolInput: [String: String] = [:]
            if let path = firstString(in: input, keys: ["file_path", "Path", "path", "TargetFile", "SearchPath"]) {
                toolInput["file_path"] = String(path.prefix(2000))
            }
            if let command = firstString(in: input, keys: ["command", "CommandLine"]) {
                toolInput["command"] = String(command.prefix(2000))
            }
            if let pattern = firstString(in: input, keys: ["pattern", "Query", "query"]) {
                toolInput["pattern"] = String(pattern.prefix(2000))
            }
            if toolInput.isEmpty,
               let desc = firstString(in: input, keys: ["description", "toolSummary"]) ?? title,
               !desc.isEmpty {
                toolInput["description"] = String(desc.prefix(2000))
            }
            return T3CodeToolItemSnapshot(id: id, type: type, status: status, toolName: normalizedTool, toolInput: toolInput)

        default:
            return nil
        }
    }

    private static func normalizeDynamicToolName(_ name: String) -> String {
        switch name.lowercased() {
        case "read", "read_file", "view_file":
            return "Read"
        case "write", "write_file", "write_to_file":
            return "Write"
        case "edit", "edit_file", "replace_file_content", "multi_replace_file_content":
            return "Edit"
        case "bash", "run_command":
            return "Bash"
        case "grep", "grep_search":
            return "Grep"
        case "glob", "find_by_name":
            return "Glob"
        default:
            return name
        }
    }

    private static func firstString(in dict: [String: Any]?, keys: [String]) -> String? {
        guard let dict else { return nil }
        for key in keys {
            if let value = dict[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, index) else {
            return nil
        }
        return String(cString: pointer)
    }

    private static func columnDate(_ statement: OpaquePointer, _ index: Int32, connection: Connection) -> Date? {
        guard let string = columnText(statement, index) else { return nil }
        let date = connection.earlier?.dates[string] ?? ISO8601Timestamps.date(from: string)
        connection.memory.dates[string] = date
        return date
    }

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}

/// Reads T3's database again and again, doing only the work that changes call for.
/// Not thread-safe: the monitor uses it from its own queue only.
nonisolated final class T3CodeSnapshotReader: @unchecked Sendable {
    private struct FileState: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: [Int]
        let changed: [Int]

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }

        var lastChange: TimeInterval {
            [modified, changed].map { TimeInterval($0[0]) + TimeInterval($0[1]) / 1e9 }.max() ?? 0
        }
    }

    private struct Files: Equatable {
        let database: FileState
        /// Nil while there is no log.
        let log: FileState?

        init?(databaseURL: URL) {
            var info = stat()
            guard stat(databaseURL.path, &info) == 0 else { return nil }
            database = FileState(info)
            if stat(databaseURL.path + "-wal", &info) == 0 {
                log = FileState(info)
            } else if errno == ENOENT {
                log = nil
            } else {
                return nil
            }
        }

        var lastChange: TimeInterval { max(database.lastChange, log?.lastChange ?? 0) }
    }

    /// SQLite writes the log a moment before the change can be read, so files that just changed prove nothing.
    private static let settleTime: TimeInterval = 1
    /// Limits how long a change that slipped through stays unnoticed. Polls 2 s apart keep that within 30 s.
    private static let longestSkip: TimeInterval = 28

    private let now: () -> Date
    private var memory = T3CodeSQLiteReader.Memory()
    private var lastRead: (files: Files, date: Date, snapshots: [T3CodeThreadSnapshot])?
    private(set) var readCountForTesting = 0

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func read(databaseURL: URL) -> [T3CodeThreadSnapshot]? {
        let date = now()
        // Taken before reading, so a change during the read is seen next time.
        let files = Files(databaseURL: databaseURL)
        if let lastRead, lastRead.files == files,
           (0..<Self.longestSkip).contains(date.timeIntervalSince(lastRead.date)) {
            return lastRead.snapshots
        }
        lastRead = nil
        readCountForTesting += 1
        guard let result = T3CodeSQLiteReader.read(databaseURL: databaseURL, reusing: memory) else { return nil }
        memory = result.memory
        if let files, date.timeIntervalSince1970 - files.lastChange >= Self.settleTime {
            lastRead = (files, date, result.snapshots)
        }
        return result.snapshots
    }
}

final class T3CodeSessionMonitor {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    static let shared = T3CodeSessionMonitor()
    nonisolated static let bundleIdentifier = "com.t3tools.t3code"

    private enum RunPhase: Equatable {
        case working
        case waiting
        case idle
    }

    private struct TrackedThread {
        var snapshot: T3CodeThreadSnapshot
        var sessionKey: ProviderSessionKey
        var isActiveInStore: Bool
        var emittedRunId: String?
        var emittedPhase: RunPhase
        /// The request the session was last said to wait for.
        var emittedRequestId: String?
        var emittedToolStatuses: [String: String]
        var emittedAssistantMessageId: String?
        /// Set while only its subagents keep a stopped chat listed: when they last worked.
        var keptForSubagentsAt: Date?
    }

    private nonisolated struct ServerRuntimeInfo: Decodable {
        let pid: Int?
    }

    private static let activeRunStatuses: Set<String> = ["queued", "preparing", "starting", "pending", "running", "waiting"]
    /// How long after a subagent finished a late hook may still bring its session back, or its chat may pick up the result.
    private static let finishedSubagentGrace: TimeInterval = 60
    private static let inactiveProviderSessionStatuses: Set<String> = ["stopped", "closed", "error"]
    private static let defaultInitialIdleWindow: TimeInterval = 30 * 60
    private static let activePollInterval: Duration = .seconds(2)
    static let idlePollInterval: Duration = .seconds(30)
    private static let walDebounceInterval: Duration = .milliseconds(150)

    private let stateDirectoryURL: URL
    private let databaseURL: URL
    private let walURL: URL
    private let runtimeJSONURL: URL
    private let isServerRunning: @Sendable () -> Bool
    private let hooksEnabled: @MainActor (AgentProvider) -> Bool
    private let activeHookSessionIDs: @MainActor () -> [AgentProvider: Set<String>]
    private let sleepRetirementAge: @MainActor () -> TimeInterval?
    private let hasSessionInStore: @MainActor (ProviderSessionKey) -> Bool
    private let now: @MainActor () -> Date
    private let emitEvent: @MainActor (HookEvent) -> Void
    private let updateSessionDetails: @MainActor (ProviderSessionKey, String?, UserPromptContent?, String?) -> Void
    private let updateLineage: @MainActor (ProviderSessionKey, Bool, ProviderSessionKey?) -> Void
    private let readSnapshots: @Sendable (URL) -> [T3CodeThreadSnapshot]?
    private let codexHomeForInstance: @MainActor (String) -> String?
    /// Keeps another server's threads apart from this Mac's; empty for this Mac.
    private let sessionNamespace: String

    private let ioQueue = DispatchQueue(label: "com.mktaher.mochi.t3-monitor.io", qos: .utility)
    private var trackedThreads: [String: TrackedThread] = [:]
    /// Subagents whose sessions come from hooks, and when T3 last had them working.
    private var hookedSubagents: [ProviderSessionKey: Date] = [:]
    private var hasCompletedInitialScan = false
    private var isStarted = false
    private var isRefreshInFlight = false
    private var needsAnotherRefresh = false
    private var pollTask: Task<Void, Never>?
    private var pollInterval = T3CodeSessionMonitor.idlePollInterval
    private var debounceTask: Task<Void, Never>?
    private var walSource: DispatchSourceFileSystemObject?
    private var dirSource: DispatchSourceFileSystemObject?
    private var defaultsObserver: NSObjectProtocol?

    init(
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        isServerRunning: (@Sendable () -> Bool)? = nil,
        hooksEnabled: @escaping @MainActor (AgentProvider) -> Bool = { AppSettings.areHooksEnabled(for: $0) },
        activeHookSessionIDs: @escaping @MainActor () -> [AgentProvider: Set<String>] = T3CodeSessionMonitor.defaultActiveHookSessionIDs,
        sleepRetirementAge: @escaping @MainActor () -> TimeInterval? = { AppSettings.sleepRetirement.duration },
        hasSessionInStore: @escaping @MainActor (ProviderSessionKey) -> Bool = { SessionStore.shared.session(for: $0) != nil },
        now: @escaping @MainActor () -> Date = Date.init,
        emitEvent: @escaping @MainActor (HookEvent) -> Void = { MochiStateMachine.shared.handleEvent($0) },
        updateSessionDetails: @escaping @MainActor (ProviderSessionKey, String?, UserPromptContent?, String?) -> Void = { key, title, prompt, mode in
            SessionStore.shared.updateT3SessionDetails(for: key, title: title, userPrompt: prompt, permissionMode: mode)
        },
        updateLineage: @escaping @MainActor (ProviderSessionKey, Bool, ProviderSessionKey?) -> Void = { key, isSubagent, parent in
            SessionStore.shared.session(for: key)?.updateLineage(isSubagent: isSubagent, parentKey: parent)
        },
        readSnapshots: (@Sendable (URL) -> [T3CodeThreadSnapshot]?)? = nil,
        codexHomeForInstance: @escaping @MainActor (String) -> String? = { CodexAccountStore.shared.home(forT3Instance: $0) },
        sessionNamespace: String = ""
    ) {
        self.sessionNamespace = sessionNamespace
        let stateDir = homeURL.appendingPathComponent(".t3/userdata", isDirectory: true)
        self.stateDirectoryURL = stateDir
        self.databaseURL = stateDir.appendingPathComponent("statev2.sqlite")
        self.walURL = stateDir.appendingPathComponent("statev2.sqlite-wal")
        self.runtimeJSONURL = stateDir.appendingPathComponent("server-runtime.json")
        self.isServerRunning = isServerRunning ?? { [runtimeURL = self.runtimeJSONURL] in
            Self.defaultIsServerRunning(runtimeJSONURL: runtimeURL)
        }
        self.hooksEnabled = hooksEnabled
        self.activeHookSessionIDs = activeHookSessionIDs
        self.sleepRetirementAge = sleepRetirementAge
        self.hasSessionInStore = hasSessionInStore
        self.now = now
        self.emitEvent = emitEvent
        self.updateSessionDetails = updateSessionDetails
        self.updateLineage = updateLineage
        self.readSnapshots = readSnapshots ?? { [reader = T3CodeSnapshotReader()] in reader.read(databaseURL: $0) }
        self.codexHomeForInstance = codexHomeForInstance
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        installWatchers()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleRefresh()
            }
        }
        scheduleRefresh()
        startPollLoopIfDataDirectoryExists()
    }

    var isPollingForTesting: Bool { pollTask != nil }
    var pollIntervalForTesting: Duration { pollInterval }

    func stop() {
        isStarted = false
        pollTask?.cancel()
        pollTask = nil
        debounceTask?.cancel()
        debounceTask = nil
        walSource?.cancel()
        walSource = nil
        dirSource?.cancel()
        dirSource = nil
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
            self.defaultsObserver = nil
        }
    }

    func reconcileIfHookClaimed(_ event: HookEvent) {
        guard isStarted, !event.rawSessionId.hasPrefix("t3:"),
              event.provider == .codex || event.provider == .claude else { return }
        let hasMatchingNativeThread = trackedThreads.values.contains {
            $0.isActiveInStore && $0.snapshot.provider == event.provider && $0.snapshot.nativeThreadId == event.rawSessionId
        }
        if hasMatchingNativeThread {
            scheduleRefresh()
        }
    }

    func scheduleRefresh() {
        // Later changes join the refresh already on its way. Restarting its timer would let steady writing hold it off.
        guard isStarted, debounceTask == nil else { return }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: Self.walDebounceInterval)
            guard let self, !Task.isCancelled else { return }
            self.debounceTask = nil
            self.refreshNow()
        }
    }

    func refreshNow() {
        guard !isRefreshInFlight else {
            needsAnotherRefresh = true
            return
        }
        isRefreshInFlight = true
        let dbURL = databaseURL
        let checkRunning = isServerRunning
        let reader = readSnapshots

        ioQueue.async { [weak self] in
            let running = checkRunning()
            let snapshots = running ? reader(dbURL) : nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyPollResult(serverRunning: running, snapshots: snapshots)
                self.isRefreshInFlight = false
                if self.needsAnotherRefresh {
                    self.needsAnotherRefresh = false
                    self.scheduleRefresh()
                }
            }
        }
    }

    func applyPollResult(serverRunning: Bool, snapshots: [T3CodeThreadSnapshot]?) {
        guard serverRunning else {
            endAllTrackedThreads()
            hasCompletedInitialScan = false
            return
        }

        if walSource == nil && FileManager.default.fileExists(atPath: walURL.path) {
            installWALWatcher()
        }

        guard let snapshots else {
            if !FileManager.default.fileExists(atPath: databaseURL.path) {
                endAllTrackedThreads()
            }
            return
        }

        reconcile(snapshots: snapshots)
        hasCompletedInitialScan = true
        // The first chats appeared during a long wait, so start over with the short one.
        if pollTask != nil, !trackedThreads.isEmpty, pollInterval != Self.activePollInterval {
            startPollLoop()
        }
    }

    func reconcile(snapshots: [T3CodeThreadSnapshot]) {
        let currentNow = now()
        let hookedByProvider = activeHookSessionIDs()
        let idleWindow = min(sleepRetirementAge() ?? Self.defaultInitialIdleWindow, Self.defaultInitialIdleWindow)

        var eligibleByThreadId: [String: T3CodeThreadSnapshot] = [:]
        var keysByThreadId: [String: ProviderSessionKey] = [:]
        var workingHookedSubagents: Set<ProviderSessionKey> = []
        for snapshot in snapshots {
            guard hooksEnabled(snapshot.provider) else { continue }
            if let nativeId = snapshot.nativeThreadId,
               hookedByProvider[snapshot.provider]?.contains(nativeId) == true {
                // The hook's session stays the only row, but only T3 knows the thread's title.
                let hookedKey = ProviderSessionKey(provider: snapshot.provider, rawSessionId: nativeId)
                updateSessionDetails(hookedKey, snapshot.title, nil, nil)
                keysByThreadId[snapshot.threadId] = hookedKey
                if snapshot.isSubagent { workingHookedSubagents.insert(hookedKey) }
                continue
            }
            eligibleByThreadId[snapshot.threadId] = snapshot
            keysByThreadId[snapshot.threadId] = sessionKey(for: snapshot)
        }

        let parents = Self.parentThreadIds(in: snapshots)
        let awaitingSubagents = Set(parents.filter { keysByThreadId[$0.key] != nil }.values)

        let removedThreadIds = trackedThreads.keys.filter { eligibleByThreadId[$0] == nil }
        for threadId in removedThreadIds {
            if let removed = trackedThreads.removeValue(forKey: threadId), removed.isActiveInStore {
                emitEnd(for: removed)
            }
        }

        // Oldest first, so the newest thread's account ends up as the most recently active one.
        let oldestFirst = eligibleByThreadId.sorted {
            ($0.value.latestActivityDate ?? .distantPast) < ($1.value.latestActivityDate ?? .distantPast)
        }
        for (threadId, snapshot) in oldestFirst {
            let phase = Self.phase(for: snapshot)
            let awaitsSubagents = awaitingSubagents.contains(threadId)
            if let existing = trackedThreads[threadId], existing.sessionKey != sessionKey(for: snapshot) {
                switchProvider(of: existing, to: snapshot, phase: phase, awaitsSubagents: awaitsSubagents, now: currentNow)
            } else if let existing = trackedThreads[threadId] {
                updateExistingThread(existing, with: snapshot, phase: phase, awaitsSubagents: awaitsSubagents, now: currentNow)
            } else {
                handleNewThread(
                    snapshot, phase: phase, idleWindow: idleWindow, awaitsSubagents: awaitsSubagents, now: currentNow
                )
            }
        }

        for snapshot in snapshots {
            guard let key = keysByThreadId[snapshot.threadId] else { continue }
            updateLineage(key, snapshot.isSubagent, parents[snapshot.threadId].flatMap { keysByThreadId[$0] })
        }
        endChatsWithoutSubagents(awaitingSubagents: awaitingSubagents, now: currentNow)
        endFinishedHookedSubagents(working: workingHookedSubagents, now: currentNow)
    }

    /// The chat each subagent works for, by the subagent's thread.
    private static func parentThreadIds(in snapshots: [T3CodeThreadSnapshot]) -> [String: String] {
        let byId = Dictionary(snapshots.map { ($0.threadId, $0) }, uniquingKeysWith: { first, _ in first })
        var parents: [String: String] = [:]
        for snapshot in snapshots where snapshot.isSubagent {
            // A subagent's own subagent counts toward the chat at the top.
            var parent = snapshot.parentThreadId.flatMap { byId[$0] }
            var climbed: Set<String> = [snapshot.threadId]
            while let current = parent, current.isSubagent, climbed.insert(current.threadId).inserted,
                  let next = current.parentThreadId.flatMap({ byId[$0] }) {
                parent = next
            }
            // The subagent in between may have finished and left the list.
            if parent?.isSubagent != false {
                parent = snapshot.rootThreadId.flatMap { byId[$0] }.flatMap { $0.isSubagent ? nil : $0 }
            }
            parents[snapshot.threadId] = parent?.threadId
        }
        return parents
    }

    /// T3 stops a chat's agent while it waits for long subagents. Such a chat stays until they are done, then
    /// leaves like any stopped one, unless it picked up their work.
    private func endChatsWithoutSubagents(awaitingSubagents: Set<String>, now: Date) {
        for (threadId, thread) in trackedThreads {
            guard let keptAt = thread.keptForSubagentsAt else { continue }
            if thread.emittedPhase != .idle || Self.hasActiveProviderSession(thread.snapshot) {
                trackedThreads[threadId]?.keptForSubagentsAt = nil
            } else if awaitingSubagents.contains(threadId) {
                trackedThreads[threadId]?.keptForSubagentsAt = now
            } else if now.timeIntervalSince(keptAt) > Self.finishedSubagentGrace {
                emitEnd(for: thread)
                trackedThreads[threadId]?.keptForSubagentsAt = nil
                trackedThreads[threadId]?.isActiveInStore = false
            }
        }
    }

    private static func hasActiveProviderSession(_ snapshot: T3CodeThreadSnapshot) -> Bool {
        snapshot.providerSessionStatus.map { !inactiveProviderSessionStatuses.contains($0) } ?? false
    }

    /// Hooks only say a turn ended, so T3 is what tells that a subagent is done and its session can leave.
    private func endFinishedHookedSubagents(working: Set<ProviderSessionKey>, now: Date) {
        for key in working { hookedSubagents[key] = now }
        for (key, lastWorking) in hookedSubagents where !working.contains(key) {
            if hasSessionInStore(key) {
                emitEvent(
                    HookEvent(
                        provider: key.provider,
                        rawSessionId: key.rawSessionId,
                        transcriptPath: nil,
                        cwd: "",
                        event: .sessionEnded,
                        status: "ended",
                        interactive: true,
                        hostBundleIdentifier: Self.bundleIdentifier,
                        suppressNotificationSound: true
                    )
                )
            }
            if now.timeIntervalSince(lastWorking) > Self.finishedSubagentGrace { hookedSubagents[key] = nil }
        }
    }

    func sessionKey(for snapshot: T3CodeThreadSnapshot) -> ProviderSessionKey {
        ProviderSessionKey(provider: snapshot.provider, rawSessionId: "t3:\(sessionNamespace)\(snapshot.threadId)")
    }

    private func handleNewThread(
        _ snapshot: T3CodeThreadSnapshot,
        phase: RunPhase,
        idleWindow: TimeInterval,
        awaitsSubagents: Bool,
        now: Date
    ) {
        let sessionKey = sessionKey(for: snapshot)
        var keptForSubagentsAt: Date?
        guard snapshot.runId != nil || snapshot.pendingRequestId != nil else {
            return
        }

        if phase == .idle {
            let recentEnough = snapshot.latestActivityDate.map { now.timeIntervalSince($0) <= idleWindow } ?? false
            let isOpen = Self.hasActiveProviderSession(snapshot) && recentEnough
            if !isOpen, awaitsSubagents { keptForSubagentsAt = now }
            guard isOpen || awaitsSubagents else {
                trackedThreads[snapshot.threadId] = TrackedThread(
                    snapshot: snapshot,
                    sessionKey: sessionKey,
                    isActiveInStore: false,
                    emittedRunId: snapshot.runId,
                    emittedPhase: .idle,
                    emittedRequestId: nil,
                    emittedToolStatuses: Dictionary(
                        uniqueKeysWithValues: snapshot.toolItems.map { ($0.id, $0.status) }
                    ),
                    emittedAssistantMessageId: snapshot.assistantMessageId
                )
                return
            }
        }

        let prompt = parsedPrompt(snapshot.userPrompt)
        let mode = T3CodeProviderMapper.permissionMode(
            runtimeMode: snapshot.runtimeMode,
            interactionMode: snapshot.interactionMode
        )

        emitEvent(
            HookEvent(
                provider: snapshot.provider,
                rawSessionId: sessionKey.rawSessionId,
                transcriptPath: nil,
                cwd: snapshot.cwd,
                event: .userPromptSubmitted,
                status: "processing",
                userPrompt: prompt.text,
                userPromptHasAttachments: prompt.hasAttachments,
                userPromptImageAttachments: prompt.imageAttachments,
                userPromptHasOtherAttachments: prompt.hasOtherAttachments,
                permissionMode: mode,
                interactive: true,
                codexHome: codexHome(for: snapshot),
                hostBundleIdentifier: Self.bundleIdentifier,
                t3ThreadTitle: snapshot.title,
                suppressNotificationSound: true
            )
        )

        var toolStatuses = Dictionary(uniqueKeysWithValues: snapshot.toolItems.map { ($0.id, $0.status) })
        for item in snapshot.toolItems.suffix(20) {
            emitToolTransition(
                item: item,
                previousStatus: nil,
                snapshot: snapshot,
                sessionKey: sessionKey,
                permissionMode: mode,
                suppressSound: true
            )
            toolStatuses[item.id] = item.status
        }

        if phase == .waiting {
            emitWaitingEvent(
                snapshot: snapshot,
                sessionKey: sessionKey,
                permissionMode: mode,
                suppressSound: !hasCompletedInitialScan
            )
        } else if phase == .idle {
            emitStopEvent(
                snapshot: snapshot,
                sessionKey: sessionKey,
                permissionMode: mode,
                inactiveSince: snapshot.latestActivityDate,
                suppressSound: true
            )
        }

        trackedThreads[snapshot.threadId] = TrackedThread(
            snapshot: snapshot,
            sessionKey: sessionKey,
            isActiveInStore: true,
            emittedRunId: snapshot.runId,
            emittedPhase: phase,
            emittedRequestId: snapshot.pendingRequestId,
            emittedToolStatuses: toolStatuses,
            emittedAssistantMessageId: phase == .idle ? snapshot.assistantMessageId : nil,
            keptForSubagentsAt: keptForSubagentsAt
        )
    }

    /// Sessions belong to one provider, so a chat that changes provider gets a new one.
    private func switchProvider(
        of previous: TrackedThread,
        to snapshot: T3CodeThreadSnapshot,
        phase: RunPhase,
        awaitsSubagents: Bool,
        now: Date
    ) {
        let wasShown = hasSessionInStore(previous.sessionKey)
        if previous.isActiveInStore { emitEnd(for: previous) }
        guard wasShown || Self.isNews(snapshot, phase: phase, since: previous) else {
            // Nothing happened that would bring back a chat the user dismissed or that was too old to show.
            var hidden = previous
            hidden.snapshot = snapshot
            hidden.sessionKey = sessionKey(for: snapshot)
            trackedThreads[snapshot.threadId] = hidden
            return
        }
        trackedThreads[snapshot.threadId] = nil
        handleNewThread(
            snapshot, phase: phase, idleWindow: .greatestFiniteMagnitude, awaitsSubagents: awaitsSubagents, now: now
        )
    }

    /// Whether a chat without a session has something new to show: a new run, state or request.
    private static func isNews(_ snapshot: T3CodeThreadSnapshot, phase: RunPhase, since previous: TrackedThread) -> Bool {
        snapshot.runId != previous.emittedRunId
            || phase != previous.emittedPhase
            || (phase == .waiting && snapshot.pendingRequestId != previous.emittedRequestId)
    }

    private func updateExistingThread(
        _ previous: TrackedThread,
        with snapshot: T3CodeThreadSnapshot,
        phase: RunPhase,
        awaitsSubagents: Bool,
        now: Date
    ) {
        var current = previous
        let runChanged = snapshot.runId != previous.emittedRunId
        let mode = T3CodeProviderMapper.permissionMode(
            runtimeMode: snapshot.runtimeMode,
            interactionMode: snapshot.interactionMode
        )

        if !previous.isActiveInStore {
            guard runChanged || phase != .idle || awaitsSubagents else {
                current.snapshot = snapshot
                trackedThreads[snapshot.threadId] = current
                return
            }
            handleNewThread(
                snapshot, phase: phase, idleWindow: .greatestFiniteMagnitude, awaitsSubagents: awaitsSubagents, now: now
            )
            return
        }

        let sessionInStore = hasSessionInStore(current.sessionKey)
        if !sessionInStore {
            // Respect user dismissal or sleep retirement until a new run or active state change happens.
            guard Self.isNews(snapshot, phase: phase, since: previous) else {
                current.snapshot = snapshot
                trackedThreads[snapshot.threadId] = current
                return
            }
        }

        if runChanged {
            let prompt = parsedPrompt(snapshot.userPrompt)
            emitEvent(
                HookEvent(
                    provider: snapshot.provider,
                    rawSessionId: current.sessionKey.rawSessionId,
                    transcriptPath: nil,
                    cwd: snapshot.cwd,
                    event: .userPromptSubmitted,
                    status: "processing",
                    userPrompt: prompt.text,
                    userPromptHasAttachments: prompt.hasAttachments,
                    userPromptImageAttachments: prompt.imageAttachments,
                    userPromptHasOtherAttachments: prompt.hasOtherAttachments,
                    permissionMode: mode,
                    interactive: true,
                    codexHome: codexHome(for: snapshot),
                    hostBundleIdentifier: Self.bundleIdentifier,
                    t3ThreadTitle: snapshot.title,
                    suppressNotificationSound: true
                )
            )
            current.emittedRunId = snapshot.runId
            current.emittedToolStatuses = [:]
            current.emittedAssistantMessageId = nil
            current.emittedPhase = .working
        } else {
            let prompt = snapshot.userPrompt.map { parsedPrompt($0) }
            updateSessionDetails(current.sessionKey, snapshot.title, prompt, mode)
        }

        var hasToolEvent = false
        for item in snapshot.toolItems {
            let previousStatus = current.emittedToolStatuses[item.id]
            if previousStatus != item.status {
                emitToolTransition(
                    item: item,
                    previousStatus: previousStatus,
                    snapshot: snapshot,
                    sessionKey: current.sessionKey,
                    permissionMode: mode,
                    suppressSound: !hasCompletedInitialScan
                )
                current.emittedToolStatuses[item.id] = item.status
                hasToolEvent = true
            }
        }

        if phase != current.emittedPhase {
            switch phase {
            case .waiting:
                emitWaitingEvent(
                    snapshot: snapshot,
                    sessionKey: current.sessionKey,
                    permissionMode: mode,
                    suppressSound: !hasCompletedInitialScan
                )
            case .working:
                emitResumeWorkingEvent(snapshot: snapshot, sessionKey: current.sessionKey, permissionMode: mode)
            case .idle:
                emitStopEvent(
                    snapshot: snapshot,
                    sessionKey: current.sessionKey,
                    permissionMode: mode,
                    inactiveSince: nil,
                    suppressSound: !hasCompletedInitialScan
                )
                current.emittedAssistantMessageId = snapshot.assistantMessageId
            }
            current.emittedPhase = phase
        } else if phase == .waiting, hasToolEvent || snapshot.pendingRequestId != current.emittedRequestId {
            // A tool event shows the session as working, but T3 is still waiting. Only a new request makes a sound.
            emitWaitingEvent(
                snapshot: snapshot,
                sessionKey: current.sessionKey,
                permissionMode: mode,
                suppressSound: !hasCompletedInitialScan || snapshot.pendingRequestId == current.emittedRequestId
            )
        } else if phase == .idle,
                  let messageId = snapshot.assistantMessageId,
                  messageId != current.emittedAssistantMessageId,
                  sessionInStore {
            emitStopEvent(
                snapshot: snapshot,
                sessionKey: current.sessionKey,
                permissionMode: mode,
                inactiveSince: nil,
                suppressSound: true
            )
            current.emittedAssistantMessageId = messageId
        }

        current.emittedRequestId = snapshot.pendingRequestId
        current.snapshot = snapshot
        trackedThreads[snapshot.threadId] = current
    }

    private func emitToolTransition(
        item: T3CodeToolItemSnapshot,
        previousStatus: String?,
        snapshot: T3CodeThreadSnapshot,
        sessionKey: ProviderSessionKey,
        permissionMode: String?,
        suppressSound: Bool
    ) {
        let input = item.toolInput.isEmpty ? nil : item.toolInput.mapValues { AnyCodable($0) }
        let isRunning = Self.isToolRunning(item.status)
        if previousStatus == nil {
            emitEvent(
                HookEvent(
                    provider: snapshot.provider,
                    rawSessionId: sessionKey.rawSessionId,
                    transcriptPath: nil,
                    cwd: snapshot.cwd,
                    event: .preToolUse,
                    status: "running_tool",
                    tool: item.toolName,
                    toolInput: input,
                    toolUseId: item.id,
                    permissionMode: permissionMode,
                    interactive: true,
                    codexHome: codexHome(for: snapshot),
                    hostBundleIdentifier: Self.bundleIdentifier,
                    t3ThreadTitle: snapshot.title,
                    suppressNotificationSound: suppressSound
                )
            )
            if !isRunning {
                emitEvent(
                    HookEvent(
                        provider: snapshot.provider,
                        rawSessionId: sessionKey.rawSessionId,
                        transcriptPath: nil,
                        cwd: snapshot.cwd,
                        event: .postToolUse,
                        status: item.status == "failed" ? "error" : "processing",
                        tool: item.toolName,
                        toolInput: input,
                        toolUseId: item.id,
                        permissionMode: permissionMode,
                        interactive: true,
                        codexHome: codexHome(for: snapshot),
                        hostBundleIdentifier: Self.bundleIdentifier,
                        t3ThreadTitle: snapshot.title,
                        suppressNotificationSound: suppressSound
                    )
                )
            }
        } else if Self.isToolRunning(previousStatus ?? "") && !isRunning {
            emitEvent(
                HookEvent(
                    provider: snapshot.provider,
                    rawSessionId: sessionKey.rawSessionId,
                    transcriptPath: nil,
                    cwd: snapshot.cwd,
                    event: .postToolUse,
                    status: item.status == "failed" ? "error" : "processing",
                    tool: item.toolName,
                    toolInput: input,
                    toolUseId: item.id,
                    permissionMode: permissionMode,
                    interactive: true,
                    codexHome: codexHome(for: snapshot),
                    hostBundleIdentifier: Self.bundleIdentifier,
                    t3ThreadTitle: snapshot.title,
                    suppressNotificationSound: suppressSound
                )
            )
        }
    }

    private func emitWaitingEvent(
        snapshot: T3CodeThreadSnapshot,
        sessionKey: ProviderSessionKey,
        permissionMode: String?,
        suppressSound: Bool
    ) {
        let toolName = snapshot.pendingRequestKind == "command" ? "Bash" : (snapshot.pendingRequestKind ?? "Approval")
        emitEvent(
            HookEvent(
                provider: snapshot.provider,
                rawSessionId: sessionKey.rawSessionId,
                transcriptPath: nil,
                cwd: snapshot.cwd,
                event: .permissionRequest,
                status: "waiting_for_input",
                tool: toolName,
                toolUseId: snapshot.pendingRequestId,
                permissionMode: permissionMode,
                interactive: true,
                codexHome: codexHome(for: snapshot),
                hostBundleIdentifier: Self.bundleIdentifier,
                t3ThreadTitle: snapshot.title,
                suppressNotificationSound: suppressSound,
                isWaitingForProviderAction: true
            )
        )
    }

    private func emitResumeWorkingEvent(
        snapshot: T3CodeThreadSnapshot,
        sessionKey: ProviderSessionKey,
        permissionMode: String?
    ) {
        emitEvent(
            HookEvent(
                provider: snapshot.provider,
                rawSessionId: sessionKey.rawSessionId,
                transcriptPath: nil,
                cwd: snapshot.cwd,
                event: .postToolUse,
                status: "processing",
                permissionMode: permissionMode,
                interactive: true,
                codexHome: codexHome(for: snapshot),
                hostBundleIdentifier: Self.bundleIdentifier,
                t3ThreadTitle: snapshot.title,
                suppressNotificationSound: true
            )
        )
    }

    private func emitStopEvent(
        snapshot: T3CodeThreadSnapshot,
        sessionKey: ProviderSessionKey,
        permissionMode: String?,
        inactiveSince: Date?,
        suppressSound: Bool
    ) {
        emitEvent(
            HookEvent(
                provider: snapshot.provider,
                rawSessionId: sessionKey.rawSessionId,
                transcriptPath: nil,
                cwd: snapshot.cwd,
                event: .stop,
                status: "waiting_for_input",
                permissionMode: permissionMode,
                interactive: true,
                codexHome: codexHome(for: snapshot),
                lastAssistantMessage: snapshot.assistantMessage,
                hostBundleIdentifier: Self.bundleIdentifier,
                t3ThreadTitle: snapshot.title,
                inactiveSinceOverride: inactiveSince,
                suppressNotificationSound: suppressSound
            )
        )
    }

    private func endAllTrackedThreads() {
        for tracked in trackedThreads.values where tracked.isActiveInStore {
            emitEnd(for: tracked)
        }
        trackedThreads.removeAll()
    }

    private func emitEnd(for tracked: TrackedThread) {
        guard hasSessionInStore(tracked.sessionKey) else { return }
        emitEvent(
            HookEvent(
                provider: tracked.sessionKey.provider,
                rawSessionId: tracked.sessionKey.rawSessionId,
                transcriptPath: nil,
                cwd: tracked.snapshot.cwd,
                event: .sessionEnded,
                status: "ended",
                interactive: true,
                hostBundleIdentifier: Self.bundleIdentifier,
                suppressNotificationSound: true
            )
        )
    }

    private func codexHome(for snapshot: T3CodeThreadSnapshot) -> String? {
        guard snapshot.provider == .codex, let instanceId = snapshot.providerInstanceId else { return nil }
        return codexHomeForInstance(instanceId)
    }

    private func parsedPrompt(_ rawPrompt: String?) -> UserPromptContent {
        UserPromptContentParser.parse(rawPrompt, supportsFilesPreamble: true)
    }

    private static func phase(for snapshot: T3CodeThreadSnapshot) -> RunPhase {
        if snapshot.pendingRequestId != nil {
            return .waiting
        }
        if let runStatus = snapshot.runStatus, activeRunStatuses.contains(runStatus) {
            return .working
        }
        return .idle
    }

    private static func isToolRunning(_ status: String) -> Bool {
        status == "pending" || status == "running" || status == "waiting" || status == "starting"
    }

    private func installWatchers() {
        installDirectoryWatcher()
        installWALWatcher()
    }

    private func installDirectoryWatcher() {
        dirSource?.cancel()
        dirSource = nil
        // WHY: Without T3 Code installed there is no data directory to watch or poll. Watch the nearest
        // existing parent instead, so the watcher fires when the directory appears and polling starts then.
        let watchedURL = nearestExistingAncestor(of: stateDirectoryURL)
        let fd = open(watchedURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            // The watcher follows the old folder, not whatever took its place at this path.
            let wasReplaced = source?.data.isDisjoint(with: [.delete, .rename]) == false
            let dataDirectoryExists = FileManager.default.fileExists(atPath: self.stateDirectoryURL.path)
            if watchedURL == self.stateDirectoryURL {
                // The data directory itself was deleted: stop polling and fall back to watching its parent.
                if !dataDirectoryExists {
                    self.pollTask?.cancel()
                    self.pollTask = nil
                    self.installWatchers()
                    self.scheduleRefresh()
                    return
                }
                if wasReplaced { self.installWatchers() }
            } else {
                // WHY: Watching an ancestor reports every change to its other children (dotfiles, history);
                // only the data directory, or a closer ancestor, appearing matters.
                guard wasReplaced || self.nearestExistingAncestor(of: self.stateDirectoryURL) != watchedURL else { return }
                self.installWatchers()
                self.startPollLoopIfDataDirectoryExists()
            }
            self.scheduleRefresh()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        dirSource = source
    }

    private func installWALWatcher() {
        walSource?.cancel()
        walSource = nil
        let fd = open(walURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            // SQLite can replace the file, and this watcher would stay with the old one.
            if source?.data.isDisjoint(with: [.delete, .rename]) == false { self?.installWALWatcher() }
            self?.scheduleRefresh()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        walSource = source
    }

    private func nearestExistingAncestor(of url: URL) -> URL {
        var candidate = url
        while !FileManager.default.fileExists(atPath: candidate.path), candidate.path != "/" {
            candidate = candidate.deletingLastPathComponent()
        }
        return candidate
    }

    private func startPollLoopIfDataDirectoryExists() {
        guard isStarted, pollTask == nil,
              FileManager.default.fileExists(atPath: stateDirectoryURL.path) else { return }
        startPollLoop()
    }

    private func startPollLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.choosePollInterval() else { return }
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                self.refreshNow()
            }
        }
    }

    private func choosePollInterval() -> Duration {
        pollInterval = trackedThreads.isEmpty ? Self.idlePollInterval : Self.activePollInterval
        return pollInterval
    }

    nonisolated static func defaultIsServerRunning(runtimeJSONURL: URL) -> Bool {
        if let data = try? Data(contentsOf: runtimeJSONURL),
           let info = try? JSONDecoder().decode(ServerRuntimeInfo.self, from: data),
           let pid = info.pid,
           pid > 0,
           pid <= Int(Int32.max) {
            errno = 0
            if kill(pid_t(pid), 0) == 0 || errno == EPERM {
                return true
            }
        }
        return false
    }

    private static func defaultActiveHookSessionIDs() -> [AgentProvider: Set<String>] {
        var result: [AgentProvider: Set<String>] = [:]
        for session in SessionStore.shared.sessions.values where !session.rawSessionId.hasPrefix("t3:") {
            result[session.provider, default: []].insert(session.rawSessionId)
        }
        return result
    }
}
