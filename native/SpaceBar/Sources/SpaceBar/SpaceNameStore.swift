import Foundation
import Darwin

struct SpaceNameStore {
    struct State: Codable {
        var version = 1
        var names: [String: String] = [:]
    }
    var url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SpaceBar/space-names.json")

    static func key(for space: Space) -> String {
        if let uuid = space.uuid, !uuid.isEmpty { return "uuid:" + uuid.uppercased() }
        return "id:\(space.id)"
    }

    static func isPlaceholder(_ label: String) -> Bool {
        label.isEmpty || ["🌈 Main", "💬 Chat", "🎸 Media"].contains(label)
            || label.range(of: #"^(?:[0-9]+|🏖 Free[0-9]+)$"#, options: .regularExpression) != nil
    }

    func load() throws -> State {
        guard FileManager.default.fileExists(atPath: url.path) else { return State() }
        let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
        guard state.version == 1 else { throw BarError(message: "不支持的 Space 名称存档版本。") }
        return state
    }

    // Swift UI and the yabai startup helper share a lock only while updating
    // this small file. No yabai command runs under the file lock.
    private func update(_ edit: (inout State) -> Void) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw BarError(message: "无法打开 Space 名称存档锁。") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw BarError(message: "无法锁定 Space 名称存档。") }
        defer { flock(descriptor, LOCK_UN) }
        var state = try load()
        let previous = state.names
        edit(&state)
        guard previous != state.names else { return }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: url, options: .atomic)
    }

    func remember(_ name: String, for space: Space) throws {
        try update { $0.names[Self.key(for: space)] = name }
    }

    func capture(_ spaces: [Space]) throws {
        try update { state in
            for space in spaces where !space.fullscreen {
                let key = Self.key(for: space)
                let legacyKey = "id:\(space.id)"
                if key != legacyKey, let legacy = state.names[legacyKey] {
                    // Upgrade archives written before the UUID field was
                    // decoded. Keep a custom legacy name over a reset default.
                    if state.names[key] == nil || (Self.isPlaceholder(state.names[key]!) && Self.isPlaceholder(space.label) && !Self.isPlaceholder(legacy)) {
                        state.names[key] = legacy
                    }
                    state.names.removeValue(forKey: legacyKey)
                }
                guard !space.label.isEmpty else { continue }
                // Restart-generated defaults must never replace a saved name.
                if state.names[key] == nil || !Self.isPlaceholder(space.label) { state.names[key] = space.label }
            }
        }
    }

    func needsRecovery(_ spaces: [Space]) throws -> Bool {
        let state = try load()
        return spaces.contains { space in
            guard !space.fullscreen, Self.isPlaceholder(space.label), let saved = state.names[Self.key(for: space)] else { return false }
            guard saved != space.label else { return false }
            return spaces.filter { $0.id != space.id && $0.label == saved }.allSatisfy { holder in
                guard !holder.fullscreen, Self.isPlaceholder(holder.label), let other = state.names[Self.key(for: holder)] else { return false }
                return other != holder.label
            }
        }
    }
}
