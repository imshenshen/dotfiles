import Foundation
import Darwin

enum DiagnosticLog {
    static var directory: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SpaceBar") }

    static func record(_ event: String, fields: [String: Any] = [:], directory: URL = directory) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let lock = open(directory.appendingPathComponent("events.lock").path, O_CREAT | O_RDWR, 0o600)
            guard lock >= 0 else { return }
            defer { close(lock) }
            guard flock(lock, LOCK_EX) == 0 else { return }
            defer { flock(lock, LOCK_UN) }
            let file = directory.appendingPathComponent("events.jsonl")
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
            if size >= 4 * 1024 * 1024 {
                for index in stride(from: 3, through: 1, by: -1) {
                    let from = directory.appendingPathComponent("events.jsonl.\(index)")
                    let to = directory.appendingPathComponent("events.jsonl.\(index + 1)")
                    try? FileManager.default.removeItem(at: to)
                    if FileManager.default.fileExists(atPath: from.path) { try FileManager.default.moveItem(at: from, to: to) }
                }
                try FileManager.default.moveItem(at: file, to: directory.appendingPathComponent("events.jsonl.1"))
            }
            var value = fields
            value["event"] = event
            value["time"] = ISO8601DateFormatter().string(from: Date())
            value["uptime"] = ProcessInfo.processInfo.systemUptime
            value["pid"] = ProcessInfo.processInfo.processIdentifier
            value["parent_pid"] = getppid()
            var data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
            data.append(0x0a)
            let descriptor = open(file.path, O_CREAT | O_WRONLY | O_APPEND, 0o600)
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }
            data.withUnsafeBytes { bytes in
                if let pointer = bytes.baseAddress { _ = write(descriptor, pointer, bytes.count) }
            }
        } catch {
            // Diagnostics must not interrupt or delay a user's focus request.
        }
    }

    static func yabaiEvent(_ event: String, targetIndex: Int? = nil) {
        let keys = ["YABAI_SPACE_ID", "YABAI_RECENT_SPACE_ID", "YABAI_WINDOW_ID", "YABAI_DISPLAY_ID", "YABAI_RECENT_DISPLAY_ID", "YABAI_PROCESS_ID"]
        let environment = ProcessInfo.processInfo.environment
        let ids = Dictionary(uniqueKeysWithValues: keys.compactMap { key in environment[key].flatMap(Int.init).map { (key, $0) } })
        var fields: [String: Any] = ["source": event == "binding_focus" ? "binding" : "yabai", "ids": ids]
        fields["target_index"] = targetIndex
        record(event, fields: fields)
    }
}
