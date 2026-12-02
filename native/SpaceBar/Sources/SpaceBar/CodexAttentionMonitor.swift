import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct CodexProject: Equatable {
    let id: String
    let roots: [String]
}

struct CodexProjectState: Equatable {
    let selectedProjectID: String?
    let projects: [CodexProject]
    let threadProjects: [String: String]

    static func load(from url: URL) throws -> CodexProjectState {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        let selected = (object["selected-project"] as? [String: Any])?["projectId"] as? String
        let locals = object["local-projects"] as? [String: [String: Any]] ?? [:]
        let projects = locals.compactMap { key, value -> CodexProject? in
            let roots = value["rootPaths"] as? [String] ?? []
            return roots.isEmpty ? nil : CodexProject(id: value["id"] as? String ?? key, roots: roots)
        }
        let rawAssignments = object["thread-project-assignments"] as? [String: [String: Any]] ?? [:]
        let assignments = rawAssignments.reduce(into: [String: String]()) { result, pair in
            if let project = pair.value["projectId"] as? String { result[pair.key] = project }
        }
        return CodexProjectState(selectedProjectID: selected, projects: projects, threadProjects: assignments)
    }

    func projectID(threadID: String, cwd: String) -> String? {
        if let assigned = threadProjects[threadID] { return assigned }
        let path = URL(fileURLWithPath: cwd).standardizedFileURL.path
        return projects.flatMap { project in project.roots.map { (project.id, URL(fileURLWithPath: $0).standardizedFileURL.path) } }
            .filter { path == $0.1 || path.hasPrefix($0.1 + "/") }
            .max { $0.1.count < $1.1.count }?.0
    }
}

actor CodexAttentionMonitor {
    private let home: URL
    private let defaults: UserDefaults
    private var projectSpaces: [String: Int]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, defaults: UserDefaults = .standard) {
        self.home = home; self.defaults = defaults
        self.projectSpaces = defaults.dictionary(forKey: "codexProjectSpaceBindings") as? [String: Int] ?? [:]
    }

    func scan(snapshot: Snapshot, client: YabaiClient, learnMapping: Bool) async -> Set<Int> {
        let stateURL = home.appendingPathComponent(".codex/.codex-global-state.json")
        guard let state = try? CodexProjectState.load(from: stateURL) else { return [] }
        if learnMapping, let window = try? await client.focusedWindow(),
           ["Codex", "ChatGPT"].contains(window.application), window.focused,
           let project = state.selectedProjectID,
           let space = snapshot.spaces.first(where: { $0.index == window.space }) {
            projectSpaces[project] = space.id
            defaults.set(projectSpaces, forKey: "codexProjectSpaceBindings")
        }
        let stateDB = home.appendingPathComponent(".codex/state_5.sqlite").path
        let historyDB = home.appendingPathComponent(".codex/thread_history_1.sqlite").path
        let records = await Task.detached(priority: .utility) { Self.attentionThreads(stateDB: stateDB, historyDB: historyDB) }.value
        let projects = Set(records.compactMap { state.projectID(threadID: $0.threadID, cwd: $0.cwd) })
        let liveSpaces = Set(snapshot.spaces.map(\.id))
        projectSpaces = projectSpaces.filter { liveSpaces.contains($0.value) }
        return Set(projects.compactMap { projectSpaces[$0] })
    }

    struct ThreadRecord: Equatable { let threadID: String; let cwd: String }

    static func attentionThreads(stateDB: String, historyDB: String) -> [ThreadRecord] {
        var result: [String: ThreadRecord] = [:]
        let unreadSQL = """
            SELECT t.id, t.cwd FROM threads t
            JOIN thread_read_receipts r ON r.thread_id = t.id
            WHERE t.archived = 0 AND r.first_unread_turn IS NOT NULL
              AND t.title NOT LIKE 'Guardian review%'
            """
        for row in query(path: stateDB, sql: unreadSQL) { result[row.threadID] = row }
        let pendingSQL = """
            SELECT DISTINCT turns.thread_id, threads.cwd
            FROM thread_turns turns
            JOIN thread_items items ON items.thread_id = turns.thread_id AND items.turn_id = turns.turn_id
            JOIN state.threads threads ON threads.id = turns.thread_id
            WHERE turns.status = 'inProgress' AND json_extract(items.item_json, '$.status') = 'inProgress'
              AND (
                items.item_type = 'fileChange'
                OR (items.item_type = 'commandExecution' AND json_extract(items.item_json, '$.processId') IS NULL)
                OR (items.item_type = 'mcpToolCall' AND (
                  json_extract(items.item_json, '$.tool') LIKE '%request%input%'
                  OR json_extract(items.item_json, '$.tool') LIKE '%request%approval%'
                  OR json_extract(items.item_json, '$.tool') LIKE '%option%picker%'
                ))
              )
            """
        for row in query(path: historyDB, sql: pendingSQL, attachment: stateDB) { result[row.threadID] = row }
        return Array(result.values)
    }

    private static func query(path: String, sql: String, attachment: String? = nil) -> [ThreadRecord] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let database else { return [] }
        defer { sqlite3_close(database) }
        if let attachment {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "ATTACH DATABASE ? AS state", -1, &statement, nil) == SQLITE_OK else { return [] }
            sqlite3_bind_text(statement, 1, attachment, -1, sqliteTransient)
            guard sqlite3_step(statement) == SQLITE_DONE else { sqlite3_finalize(statement); return [] }
            sqlite3_finalize(statement)
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        var rows: [ThreadRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = sqlite3_column_text(statement, 0), let cwd = sqlite3_column_text(statement, 1) else { continue }
            rows.append(ThreadRecord(threadID: String(cString: id), cwd: String(cString: cwd)))
        }
        return rows
    }
}
