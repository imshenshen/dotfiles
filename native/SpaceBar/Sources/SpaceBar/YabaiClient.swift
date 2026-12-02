import Foundation
import Darwin

let notificationName = Notification.Name("local.spacebar.yabai.changed")
let eventNames = ["space_changed", "space_created", "space_destroyed", "display_changed", "display_added", "display_removed", "display_moved", "display_resized", "window_focused", "window_moved", "window_created", "window_destroyed", "application_terminated", "dock_did_restart"]

struct YabaiWindow: Decodable {
    let id: Int
    let application: String
    let space: Int
    let focused: Bool
    enum CodingKeys: String, CodingKey {
        case id, space
        case application = "app"
        case focused = "has-focus"
    }
}

struct YabaiClient {
    let executable: String
    static func locate() -> String {
        let override = UserDefaults.standard.string(forKey: "yabaiPath")
        return [override, "/opt/homebrew/bin/yabai", "/usr/local/bin/yabai"].compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/opt/homebrew/bin/yabai"
    }
    func command(_ arguments: [String]) async throws -> Data {
        let mutation = arguments.first != "query" && arguments.first != "signal"
        if mutation { DiagnosticLog.record("command_started", fields: ["source": "SpaceBar", "arguments": arguments]) }
        do {
            let result = try await Task.detached(priority: .utility) { try Self.run(executable, arguments: ["-m"] + arguments) }.value
            if mutation { DiagnosticLog.record("command_finished", fields: ["source": "SpaceBar", "arguments": arguments, "success": true]) }
            return result
        } catch {
            DiagnosticLog.record("command_failed", fields: ["source": "SpaceBar", "arguments": arguments, "error": error.localizedDescription])
            throw error
        }
    }
    static func run(_ path: String, arguments: [String], timeout: Double = 3) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let deadline = DispatchWorkItem {
            if process.isRunning { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        guard process.terminationStatus == 0 else {
            let detail = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw BarError(message: detail.isEmpty ? "yabai 命令失败或超时。" : detail)
        }
        return data
    }
    func spaces(displays suppliedDisplays: [Display]? = nil) async throws -> [Space] {
        let data = try await command(["query", "--spaces"])
        if let spaces = try? JSONDecoder().decode([Space].self, from: data) { return spaces }
        let displays: [Display]
        if let suppliedDisplays { displays = suppliedDisplays }
        else { displays = try await self.displays() }
        var spaces: [Space] = []
        for display in displays {
            let data = try await command(["query", "--spaces", "--display", String(display.index)])
            spaces.append(contentsOf: try JSONDecoder().decode([Space].self, from: data))
        }
        return spaces
    }
    func displays() async throws -> [Display] {
        let data = try await command(["query", "--displays"])
        if let displays = try? JSONDecoder().decode([Display].self, from: data) { return displays }
        var displays: [Display] = []
        for index in 1...16 {
            do {
                let data = try await command(["query", "--displays", "--display", String(index)])
                displays.append(try JSONDecoder().decode(Display.self, from: data))
            } catch {
                if displays.isEmpty { throw error }
                break
            }
        }
        return displays
    }
    func snapshot() async throws -> Snapshot {
        let displays = try await displays()
        let spaces = try await spaces(displays: displays)
        return Snapshot(spaces: spaces, displays: displays)
    }
    func focusedWindow() async throws -> YabaiWindow {
        try JSONDecoder().decode(YabaiWindow.self, from: await command(["query", "--windows", "--window"]))
    }
    func recentSpace() async throws -> Space {
        try JSONDecoder().decode(Space.self, from: await command(["query", "--spaces", "--space", "recent"]))
    }
    // Resolve the live index immediately before acting: indices change after display/Space moves.
    func act(id: Int, name: String? = nil) async throws {
        let current = try await spaces()
        guard let space = current.first(where: { $0.id == id }) else { throw BarError(message: "这个 Space 已不存在，请刷新后重试。") }
        if let name {
            let label = try validatedName(name, id: id, spaces: current)
            _ = try await command(["space", String(space.index), "--label", label])
            try SpaceNameStore().remember(label, for: space)
        } else {
            _ = try await command(["space", "--focus", String(space.index)])
        }
    }
    func setLayout(_ layout: SpaceLayout, for id: Int) async throws {
        let current = try await spaces()
        guard let space = current.first(where: { $0.id == id }) else { throw BarError(message: "这个 Space 已不存在，请刷新后重试。") }
        _ = try await command(["space", String(space.index), "--layout", layout.rawValue])
    }
    func installSignals(helper: String) async throws {
        let lock = try signalLock()
        guard lock >= 0 else { return }
        defer { flock(lock, LOCK_UN); close(lock) }
        let data = try await command(["signal", "--list"])
        let existing = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        for event in eventNames {
            let action = "\(shellQuote(helper)) --notify \(event)"
            let label = "local.spacebar.\(event)"
            if existing.contains(where: { $0["label"] as? String == label && $0["action"] as? String == action }) { continue }
            _ = try? await command(["signal", "--remove", label])
            _ = try await command(["signal", "--add", "event=\(event)", "label=\(label)", "action=\(action)"])
        }
    }
    func removeSignals() async {
        guard let lock = try? signalLock(), lock >= 0 else { return }
        defer { flock(lock, LOCK_UN); close(lock) }
        for event in eventNames { _ = try? await command(["signal", "--remove", "local.spacebar.\(event)"]) }
    }
    private func signalLock() throws -> Int32 {
        let directory = DiagnosticLog.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(directory.appendingPathComponent("signals.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw BarError(message: "无法锁定 SpaceBar 事件订阅。") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); return -1 }
        return descriptor
    }
}
