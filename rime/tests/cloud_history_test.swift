import Foundation

@main struct CloudHistoryTest {
  static func main() throws {
    let sample = """
    # Rime user dictionary
    #@/db_name\twubi86_cloud_history
    #@/db_type\tuserdb
    wftc \t违法停车\tc=14 d=12.8262 t=73
    im \tIM\tc=-1 d=22.2562 t=92
    """
    let entries = CloudHistorySnapshot.parse(sample)
    precondition(entries.count == 2)
    precondition(entries[0] == .init(text: "违法停车", code: "wftc", commits: 14,
                                     dee: "12.8262", tick: "73"))
    precondition(entries[1].isDeleted && entries[1].text == "IM" && entries[1].code == "im")
    precondition(CloudHistorySnapshot.parse(CloudHistorySnapshot.serialize(entries)) == entries)

    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloud-history-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try "install_time: \"x\"\ninstallation_id: \"test-id\"\nrime_version: 1\n"
      .write(to: root.appendingPathComponent("installation.yaml"), atomically: true,
             encoding: .utf8)

    let store = CloudHistoryStore(rimeDirectory: root)
    try store.load()
    precondition(store.installationID == "test-id" && store.entries.isEmpty)
    precondition(store.snapshotURL?.lastPathComponent == "wubi86_cloud_history.userdb.txt")

    let entry = CloudHistoryEntry(text: "没", code: "im", commits: 5, dee: "1.5", tick: "9")
    try store.save([entry])
    try store.load()
    precondition(store.entries == [entry])
    let raw = try String(contentsOf: store.snapshotURL!, encoding: .utf8)
    precondition(raw.contains("im \t没\tc=5 d=1.5 t=9"))

    // A tombstone parse/serialize roundtrip must keep c negative.
    let deleted = CloudHistoryEntry(text: "旧词", code: "wftc", commits: -1,
                                    dee: "0", tick: "1")
    try store.save([deleted])
    try store.load()
    precondition(store.entries == [deleted] && store.entries[0].isDeleted)

    // Deletion/boost must also reach other installation snapshots; otherwise
    // Rime's merge can revive the positive copy.
    let otherDir = root.appendingPathComponent("sync/other-installation")
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let otherURL = otherDir.appendingPathComponent("wubi86_cloud_history.userdb.txt")
    let other = [
      CloudHistoryEntry(text: "没", code: "im", commits: 20, dee: "1", tick: "1"),
      CloudHistoryEntry(text: "什么", code: "wftc", commits: 3, dee: "1", tick: "1"),
    ]
    try Data(CloudHistorySnapshot.serialize(other).utf8).write(to: otherURL)
    try store.save([CloudHistoryEntry(text: "没", code: "im", commits: -1,
                                      dee: "1", tick: "1")])
    var otherNow = CloudHistorySnapshot.parse(
      try String(contentsOf: otherURL, encoding: .utf8))
    precondition(otherNow.first { $0.text == "没" }?.commits == -1)
    try store.save([CloudHistoryEntry(text: "没", code: "im", commits: 50,
                                      dee: "1", tick: "1")])
    otherNow = CloudHistorySnapshot.parse(try String(contentsOf: otherURL, encoding: .utf8))
    precondition(otherNow.first { $0.text == "没" }?.commits == 50)

    // The blocklist is authoritative for candidate filtering and is written
    // independently of the Rime userdb snapshot merge.
    let uo = CloudHistoryEntry(text: "UO为IE", code: "uowie", commits: 1,
                               dee: "0.5", tick: "9")
    try store.save([uo])
    store.block(["UO为IE"])
    try store.save([uo])
    let activeAfterBlock = try RimeSyncBlocklist.readActive(in: root)
    precondition(activeAfterBlock == ["UO为IE"])
    precondition(store.blocked == ["UO为IE"])
    let codeURL = root.appendingPathComponent("cloud_history_blocklist_codes.txt")
    let codesAfterBlock = try String(contentsOf: codeURL, encoding: .utf8)
    precondition(codesAfterBlock.contains("uowie\tUO为IE"))
    store.unblock(["UO为IE"])
    try store.save([uo])
    let activeAfterUnblock = try RimeSyncBlocklist.readActive(in: root)
    precondition(activeAfterUnblock.isEmpty)
    precondition(store.blocked.isEmpty)
    let codesAfterUnblock = try String(contentsOf: codeURL, encoding: .utf8)
    precondition(codesAfterUnblock.isEmpty)
    print("PASS: cloud history snapshot parsing, roundtrip, install lookup, save, tombstone, fan-out and blocklist")
  }
}
