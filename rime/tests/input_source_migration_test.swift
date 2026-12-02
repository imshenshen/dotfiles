import Foundation

enum SquirrelApp { static let appDir = URL(fileURLWithPath: "/nonexistent/Squirrel.app") }
final class MemoryDefaults: UserDefaults {
  var records: [[String: Any]]
  var writes = 0
  var synchronization = [Bool]()
  init(_ records: [[String: Any]]) { self.records = records; super.init(suiteName: nil)! }
  override func array(forKey defaultName: String) -> [Any]? { records }
  override func set(_ value: Any?, forKey defaultName: String) { records = value as! [[String: Any]]; writes += 1 }
  override func synchronize() -> Bool { synchronization.isEmpty ? true : synchronization.removeFirst() }
}
@main struct InputSourceMigrationTest {
  static func main() throws {
    let id = "im.rime.inputmethod.Squirrel.Hans"
    let legacy = ["Bundle ID":"im.rime.inputmethod.Squirrel", "Input Mode":id, "InputSourceKind":"Input Mode"]
    let abc: [String: Any] = ["InputSourceKind":"Keyboard Layout", "KeyboardLayout Name":"ABC", "KeyboardLayout ID":252]
    let other: [String: Any] = ["Bundle ID":"com.example.other", "Input Mode":"com.example.other.mode", "InputSourceKind":"Input Mode"]
    let original: [[String: Any]] = [abc, legacy, other]
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let backup = directory.appendingPathComponent("private/Legacy.plist")
    for ids in [[], [id], ["im.rime.inputmethod.Squirrel.Hant", id]] {
      let mock = MemoryDefaults(original)
      precondition(!SquirrelInstaller.retireLegacyDuplicate(defaults: mock, enabledModeIDs: ids, backupURL: backup))
      precondition(mock.writes == 0 && !FileManager.default.fileExists(atPath: backup.path))
    }
    let mock = MemoryDefaults(original)
    precondition(SquirrelInstaller.retireLegacyDuplicate(defaults: mock, enabledModeIDs: [id, id], backupURL: backup))
    precondition(mock.records.count == 2 && mock.records[0]["KeyboardLayout ID"] as? Int == 252 && mock.records[1]["Bundle ID"] as? String == "com.example.other")
    let saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: backup), options: [], format: nil) as! [[String: Any]]
    precondition(saved.count == 3 && saved[1]["Input Mode"] as? String == id)
    let attributes = try FileManager.default.attributesOfItem(atPath: backup.path)
    precondition((attributes[.posixPermissions] as! NSNumber).intValue == 0o600)
    precondition(!SquirrelInstaller.retireLegacyDuplicate(defaults: mock, enabledModeIDs: [id,id], backupURL: backup) && mock.writes == 1)
    let ambiguous = MemoryDefaults([legacy, legacy, abc])
    precondition(!SquirrelInstaller.retireLegacyDuplicate(defaults: ambiguous, enabledModeIDs: [id,id], backupURL: backup) && ambiguous.writes == 0)
    var enriched = legacy; enriched["custom"] = "preserve"
    precondition(SquirrelInstaller.sourcesWithoutLegacyDuplicate([enriched], enabledModeIDs: [id,id]) == nil)
    let failed = MemoryDefaults(original); failed.synchronization = [false,true]
    precondition(!SquirrelInstaller.retireLegacyDuplicate(defaults: failed, enabledModeIDs: [id,id], backupURL: backup))
    precondition(failed.records.count == 3 && failed.records[1]["Input Mode"] as? String == id)
    let badDirectory = directory.appendingPathComponent("not-a-directory")
    try Data().write(to: badDirectory)
    let unwritable = MemoryDefaults(original)
    precondition(!SquirrelInstaller.retireLegacyDuplicate(defaults: unwritable, enabledModeIDs: [id,id], backupURL: badDirectory.appendingPathComponent("backup.plist")) && unwritable.writes == 0)
    typealias Owner = SecureInputPolicy.Owner
    precondition(!SecureInputPolicy.applies(secure: false, owner: nil, clientBundleID: "com.apple.TextEdit"))
    // Unknown owners and helper processes (WebContent, XPC) stay conservative.
    precondition(SecureInputPolicy.applies(secure: true, owner: nil, clientBundleID: "com.apple.TextEdit"))
    precondition(SecureInputPolicy.applies(secure: true, owner: Owner(isRegularApp: false, isActive: false, bundleID: "com.apple.WebKit.WebContent"), clientBundleID: "com.apple.Safari"))
    // The active app or the client's own app (1Password Quick Access panel) owns a real password field.
    precondition(SecureInputPolicy.applies(secure: true, owner: Owner(isRegularApp: true, isActive: true, bundleID: "com.google.Chrome"), clientBundleID: "com.google.Chrome"))
    precondition(SecureInputPolicy.applies(secure: true, owner: Owner(isRegularApp: true, isActive: false, bundleID: "com.1password.1password"), clientBundleID: "com.1password.1password"))
    // A background app that leaked Secure Event Input must not force ASCII elsewhere.
    precondition(!SecureInputPolicy.applies(secure: true, owner: Owner(isRegularApp: true, isActive: false, bundleID: "com.googlecode.iterm2"), clientBundleID: "com.apple.TextEdit"))
    precondition(!SecureInputPolicy.applies(secure: true, owner: Owner(isRegularApp: true, isActive: false, bundleID: "com.example.leaky"), clientBundleID: nil))
    print("PASS: secure-input ownership policy")
    let t0 = Date(timeIntervalSince1970: 1000)
    let sq = "im.rime.inputmethod.Squirrel", us = "com.apple.keylayout.US"
    // loginwindow switching to U.S. just before the lock notification is ignored.
    precondition(LockScreenSourcePolicy.sourceBeforeLock(history: [(sq, t0), (us, t0.addingTimeInterval(59.5))], lockedAt: t0.addingTimeInterval(60)) == sq)
    // A user who chose U.S. well before locking is not moved back.
    precondition(LockScreenSourcePolicy.sourceBeforeLock(history: [(sq, t0), (us, t0.addingTimeInterval(30))], lockedAt: t0.addingTimeInterval(60)) == us)
    precondition(LockScreenSourcePolicy.sourceBeforeLock(history: [(us, t0.addingTimeInterval(59.9))], lockedAt: t0.addingTimeInterval(60)) == us)
    precondition(LockScreenSourcePolicy.shouldRestore(preLock: sq, current: us, target: sq))
    precondition(!LockScreenSourcePolicy.shouldRestore(preLock: us, current: us, target: sq))
    precondition(!LockScreenSourcePolicy.shouldRestore(preLock: sq, current: sq, target: sq))
    print("PASS: lock-screen source restoration policy")
    typealias SecureContext = SecureInputSourcePolicy.Context
    let abcID = "com.apple.keylayout.ABC"
    // A password field owned by the frontmost app forced ABC: wait.
    precondition(!SecureInputSourcePolicy.shouldRestore(
      preSecure: sq, current: abcID, target: sq,
      context: SecureContext(secure: true, ownerPID: 42, ownerActive: true, frontmostPID: 42)))
    // The user moved to another app while the owner still leaks secure input.
    precondition(SecureInputSourcePolicy.shouldRestore(
      preSecure: sq, current: abcID, target: sq,
      context: SecureContext(secure: true, ownerPID: 42, ownerActive: false, frontmostPID: 7)))
    // Same owner PID but not reported active: the frontmost PID decides.
    precondition(!SecureInputSourcePolicy.shouldRestore(
      preSecure: sq, current: abcID, target: sq,
      context: SecureContext(secure: true, ownerPID: 42, ownerActive: false, frontmostPID: 42)))
    // Secure input ended normally.
    precondition(SecureInputSourcePolicy.shouldRestore(
      preSecure: sq, current: abcID, target: sq,
      context: SecureContext(secure: false, ownerPID: nil, ownerActive: false, frontmostPID: 7)))
    // Unknown owner: do not wait forever.
    precondition(SecureInputSourcePolicy.shouldRestore(
      preSecure: sq, current: abcID, target: sq,
      context: SecureContext(secure: true, ownerPID: nil, ownerActive: false, frontmostPID: 7)))
    // Only restore when Squirrel was the source before the secure switch.
    precondition(!SecureInputSourcePolicy.shouldRestore(
      preSecure: us, current: abcID, target: sq,
      context: SecureContext(secure: false, ownerPID: nil, ownerActive: false, frontmostPID: 7)))
    // Already back on Squirrel.
    precondition(!SecureInputSourcePolicy.shouldRestore(
      preSecure: sq, current: sq, target: sq,
      context: SecureContext(secure: true, ownerPID: 42, ownerActive: true, frontmostPID: 42)))
    // Only a secure owner that is frontmost starts an episode; background leaks do not.
    precondition(SecureInputSourcePolicy.triggeredBySecureOwner(
      owner: Owner(isRegularApp: true, isActive: false, bundleID: "com.1password.1password", pid: 42), frontmostPID: 42))
    precondition(!SecureInputSourcePolicy.triggeredBySecureOwner(
      owner: Owner(isRegularApp: true, isActive: false, bundleID: "com.1password.1password", pid: 42), frontmostPID: 7))
    precondition(!SecureInputSourcePolicy.triggeredBySecureOwner(
      owner: Owner(isRegularApp: true, isActive: true, bundleID: "com.example"), frontmostPID: 7))
    print("PASS: secure-input source restoration policy")
    print("PASS: duplicate-only legacy migration, private backup, sole-source/other-source preservation, idempotence, ambiguous-state refusal and failure rollback")
  }
}
