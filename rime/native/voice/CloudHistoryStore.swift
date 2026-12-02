import Foundation

struct CloudHistoryEntry: Equatable {
  var text: String
  var code: String
  var commits: Int
  var dee: String
  var tick: String

  var isDeleted: Bool { commits < 0 }
}

// The cloud-history userdb travels as the same text snapshot that OSS sync
// uploads. Editing this file and running sync_user_data applies the change
// through Rime's normal userdb importer, without touching LevelDB directly.
enum CloudHistorySnapshot {
  static let header = [
    "# Rime user dictionary",
    "#@/db_name\twubi86_cloud_history",
    "#@/db_type\tuserdb",
  ]

  static func parse(_ text: String) -> [CloudHistoryEntry] {
    var entries: [CloudHistoryEntry] = []
    for line in text.components(separatedBy: .newlines) {
      guard !line.isEmpty, !line.hasPrefix("#") else { continue }
      let columns = line.components(separatedBy: "\t")
      guard columns.count >= 2 else { continue }
      let code = columns[0].trimmingCharacters(in: .whitespaces)
      let word = columns[1]
      guard !code.isEmpty, !word.isEmpty else { continue }
      var commits = 0, dee = "0", tick = "0"
      if columns.count >= 3 {
        for field in columns[2].split(separator: " ") {
          let pair = field.split(separator: "=", maxSplits: 1)
          guard pair.count == 2 else { continue }
          switch pair[0] {
          case "c": commits = Int(pair[1]) ?? 0
          case "d": dee = String(pair[1])
          case "t": tick = String(pair[1])
          default: break
          }
        }
      }
      entries.append(.init(text: word, code: code, commits: commits, dee: dee, tick: tick))
    }
    return entries
  }

  static func serialize(_ entries: [CloudHistoryEntry]) -> String {
    (header + entries.map {
      "\($0.code) \t\($0.text)\tc=\($0.commits) d=\($0.dee) t=\($0.tick)"
    }).joined(separator: "\n") + "\n"
  }
}

final class CloudHistoryStore {
  let rimeDirectory: URL
  private(set) var installationID: String?
  private(set) var entries: [CloudHistoryEntry] = []
  private(set) var blocked: Set<String> = []
  private var blockRecords: [String: RimeSyncBlock] = [:]
  private var blockEdits: [String: Bool] = [:]

  init(rimeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Rime")) {
    self.rimeDirectory = rimeDirectory
  }

  var snapshotURL: URL? {
    guard let installationID else { return nil }
    return rimeDirectory.appendingPathComponent("sync")
      .appendingPathComponent(installationID)
      .appendingPathComponent("wubi86_cloud_history.userdb.txt")
  }

  func load() throws {
    installationID = try readInstallationID()
    let records = try RimeSyncBlocklist.readRecords(in: rimeDirectory)
    blockRecords = Dictionary(records.map { ($0.text, $0) }, uniquingKeysWith: { _, last in last })
    blocked = Set(records.filter(\.blocked).map(\.text))
    blockEdits.removeAll()
    guard let snapshotURL else { throw Failure.noInstallation }
    if FileManager.default.fileExists(atPath: snapshotURL.path) {
      entries = CloudHistorySnapshot.parse(try String(contentsOf: snapshotURL, encoding: .utf8))
    } else {
      entries = []
    }
    sort()
    try? writeCodeBlocklist()
  }

  // The plugin's global filter drops (input code, text) pairs. Derive them
  // from the current snapshot so a sentence built by another translator cannot
  // resurface a deleted cloud-history word.
  private func writeCodeBlocklist() throws {
    var lines = Set<String>()
    for entry in entries where blocked.contains(entry.text) {
      lines.insert(entry.code + "\t" + entry.text)
    }
    let text = lines.isEmpty ? "" : lines.sorted().joined(separator: "\n") + "\n"
    let url = rimeDirectory.appendingPathComponent("cloud_history_blocklist_codes.txt")
    try Data(text.utf8).write(to: url, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  func block(_ texts: [String]) {
    let now = Date().timeIntervalSince1970
    for text in texts {
      blocked.insert(text)
      blockRecords[text] = RimeSyncBlock(text: text, blocked: true, updatedAt: now)
      blockEdits[text] = true
    }
  }

  func unblock(_ texts: [String]) {
    let now = Date().timeIntervalSince1970
    for text in texts {
      blocked.remove(text)
      blockRecords[text] = RimeSyncBlock(text: text, blocked: false, updatedAt: now)
      blockEdits[text] = false
    }
  }

  func save(_ values: [CloudHistoryEntry]) throws {
    guard let snapshotURL else { throw Failure.noInstallation }
    try write(values, to: snapshotURL)
    // Rime merges every installation snapshot. A tombstone in only the
    // current one can be revived by a positive entry from another machine,
    // so apply the same edit to every local snapshot before sync_user_data.
    var edits: [String: CloudHistoryEntry] = [:]
    for entry in values { edits["\(entry.code)\t\(entry.text)"] = entry }
    for url in allSnapshotURLs() where url != snapshotURL {
      try apply(edits, to: url)
    }
    if !blockEdits.isEmpty {
      try RimeSyncBlocklist.write(Array(blockRecords.values), in: rimeDirectory)
      blockEdits.removeAll()
    }
    entries = values
    sort()
    try writeCodeBlocklist()
  }

  private func allSnapshotURLs() -> [URL] {
    let sync = rimeDirectory.appendingPathComponent("sync")
    guard let directories = try? FileManager.default.contentsOfDirectory(
      at: sync, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
    ) else { return [] }
    return directories.compactMap { directory in
      guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
        return nil
      }
      let url = directory.appendingPathComponent("wubi86_cloud_history.userdb.txt")
      return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
  }

  private func apply(_ edits: [String: CloudHistoryEntry], to url: URL) throws {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
    var values = CloudHistorySnapshot.parse(text)
    guard !values.isEmpty else { return }
    var changed = false
    for index in values.indices {
      guard let edit = edits["\(values[index].code)\t\(values[index].text)"] else { continue }
      if edit.commits < 0, values[index].commits >= 0 {
        values[index].commits = -1
        changed = true
      } else if edit.commits > values[index].commits {
        values[index].commits = edit.commits
        changed = true
      }
    }
    if changed { try write(values, to: url) }
  }

  private func write(_ values: [CloudHistoryEntry], to url: URL) throws {
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    try Data(CloudHistorySnapshot.serialize(values).utf8).write(to: url, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                           ofItemAtPath: url.path)
  }

  private func sort() {
    entries.sort { ($0.commits, $0.text) > ($1.commits, $1.text) }
  }

  private func readInstallationID() throws -> String {
    let yaml = try String(contentsOf: rimeDirectory.appendingPathComponent("installation.yaml"),
                          encoding: .utf8)
    for line in yaml.components(separatedBy: .newlines) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard trimmed.hasPrefix("installation_id:") else { continue }
      let value = trimmed.dropFirst("installation_id:".count)
        .trimmingCharacters(in: .whitespaces)
        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
      if !value.isEmpty { return value }
    }
    throw Failure.noInstallation
  }

  enum Failure: LocalizedError {
    case noInstallation
    var errorDescription: String? {
      switch self {
      case .noInstallation:
        return "找不到 installation.yaml 里的 installation_id，无法定位云历史快照。"
      }
    }
  }
}
