import Foundation
import Carbon
import Darwin

struct SourceRecoveryState: Codable {
  var token: String
  var generation: String
  var version: String
  var modes: [String]
  // The input source that was current before the package replaced the app.
  // Optional for compatibility with state files written by older helpers.
  var currentSource: String?
  var phase: String
  var detail: String
}

enum SourceRecoveryPolicy {
  static let bundle = "im.rime.inputmethod.Squirrel"
  static let legacyModes: Set<String> = [bundle + ".Hans", bundle + ".Hant"]
  static let allowed = legacyModes.union([bundle])
  // An explicitly enabled parent is required. The current app exposes one
  // selectable source; older builds exposed Hans/Hant modes.
  static func modes(_ entries: [[String: String]]) -> [String]? {
    let own = entries.filter { $0["Bundle ID"] == bundle }
    guard own.contains(where: { $0["InputSourceKind"] == "Keyboard Input Method" }) else { return nil }
    let modes = own.compactMap { $0["Input Mode"] }.sorted()
    if modes.isEmpty { return [bundle] }
    guard Set(modes).count == modes.count, Set(modes).isSubset(of: legacyModes) else { return nil }
    return modes
  }
  static func ready(installerRunning: Bool, receipt: String?, state: SourceRecoveryState,
                    generation: String, modes: [String]?) -> Bool {
    !installerRunning && receipt == state.version && generation == state.generation && modes == state.modes
  }
  static func canonicalSource(_ id: String?) -> String? {
    guard let id else { return nil }
    return id == bundle || legacyModes.contains(id) ? bundle : nil
  }
  // Restore only a source that was Squirrel before the install. A Hans/Hant
  // selection from an older build maps to the single source.
  static func restorableSource(current: String?, modes: [String]) -> String? {
    guard let canonical = canonicalSource(current), modes.contains(canonical) else { return nil }
    return canonical
  }
  // TIS can expose a system fallback layout even when the user removed it.
  static func cycleLayout(_ layouts: [(id: String, name: String)], enabledEntries: [[String: Any]]) -> String? {
    let enabledNames = Set(enabledEntries.compactMap { entry -> String? in
      guard entry["InputSourceKind"] as? String == "Keyboard Layout" else { return nil }
      return entry["KeyboardLayout Name"] as? String
    })
    let enabledIDs = layouts.filter { enabledNames.contains($0.name) }.map(\.id)
    for preferred in ["com.apple.keylayout.ABC", "com.apple.keylayout.US"] where enabledIDs.contains(preferred) {
      return preferred
    }
    return enabledIDs.sorted().first
  }
  // TISRegisterInputSource is needed only for a missing source or when TIS
  // still describes the 1.x mode layout of a single-source app. Re-registering
  // an already registered source breaks the session's input menu.
  static func needsRegistration(registeredIDs: Set<String>, appIsSingleSource: Bool) -> Bool {
    guard registeredIDs.contains(bundle) else { return true }
    return appIsSingleSource && !registeredIDs.isDisjoint(with: legacyModes)
  }
  // Remove the stale Hans/Hant records left by 1.x and keep one parent record.
  static func migrateSingleSource(_ entries: [[String: String]]) -> [[String: String]]? {
    let legacy = entries.filter { $0["Bundle ID"] == bundle && $0["Input Mode"] != nil }
    guard !legacy.isEmpty else { return nil }
    var result = entries.filter { entry in
      guard entry["Bundle ID"] == bundle else { return true }
      return entry["InputSourceKind"] == "Keyboard Input Method"
    }
    if !result.contains(where: { $0["Bundle ID"] == bundle && $0["InputSourceKind"] == "Keyboard Input Method" }) {
      result.append(["Bundle ID": bundle, "InputSourceKind": "Keyboard Input Method"])
    }
    return result
  }
}

protocol SourceRecoveryBackend {
  func validate(modes: [String]) throws
  func ensureParentEnabled() throws
  func restoreModes(_ modes: [String]) throws
  func select(_ id: String) throws
}

@discardableResult
func restoreSourceParent(_ backend: SourceRecoveryBackend, modes: [String],
                         currentSource: String?) throws -> Bool {
  try backend.validate(modes: modes)
  // Never disable the parent. Disabling the only active source makes macOS
  // fall back to a built-in keyboard layout (usually ABC) and leaves the user
  // there after the upgrade. Idempotently enabling the parent refreshes the
  // registration without creating a selectable-source gap.
  do { try backend.ensureParentEnabled() }
  catch {
    try? backend.ensureParentEnabled()
    try? backend.restoreModes(modes)
    throw error
  }
  do { try backend.restoreModes(modes) }
  catch {
    try? backend.ensureParentEnabled()
    try? backend.restoreModes(modes)
    throw error
  }
  guard let source = SourceRecoveryPolicy.restorableSource(current: currentSource, modes: modes) else {
    return false
  }
  // Selection failure must not roll back or fail the source-record repair; it
  // is reported separately so a locked-down TIS can still leave a usable IME.
  do { try backend.select(source); return true }
  catch { return false }
}

#if !SOURCE_RECOVERY_TEST
struct RecoveryFailure: Error, CustomStringConvertible {
  let description: String
  init(_ text: String) { description = text }
}

final class NativeSourceBackend: SourceRecoveryBackend {
  private var parent: TISInputSource?
  private func sources() -> [TISInputSource] { TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource] }
  private func id(_ source: TISInputSource) -> String {
    guard let p = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
    return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
  }
  private func bool(_ source: TISInputSource, _ key: CFString) -> Bool {
    guard let p = TISGetInputSourceProperty(source, key) else { return false }
    return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(p).takeUnretainedValue())
  }
  private func enabled(_ source: TISInputSource) -> Bool { bool(source, kTISPropertyInputSourceIsEnabled) }
  private func selected(_ source: TISInputSource) -> Bool { bool(source, kTISPropertyInputSourceIsSelected) }
  private func selectable(_ source: TISInputSource) -> Bool { bool(source, kTISPropertyInputSourceIsSelectCapable) }
  private func modeSource(_ wanted: String) -> TISInputSource? { sources().first { id($0) == wanted } }
  private func checked(_ status: OSStatus, _ action: String) throws {
    guard status == noErr else { throw RecoveryFailure("\(action): \(status)") }
  }
  func validate(modes: [String]) throws {
    let all = sources()
    let roots = all.filter { id($0) == SourceRecoveryPolicy.bundle }
    guard roots.count == 1 else { throw RecoveryFailure("Ambiguous or missing parent source") }
    for mode in modes {
      guard all.filter({ id($0) == mode }).count == 1 else { throw RecoveryFailure("Ambiguous or missing mode") }
    }
    parent = roots[0]
  }
  func ensureParentEnabled() throws {
    guard let parent else { throw RecoveryFailure("No validated parent") }
    if !enabled(parent) {
      try checked(TISEnableInputSource(parent), "enable parent")
    }
    guard enabled(parent) else { throw RecoveryFailure("Parent remained disabled after enable") }
  }
  func restoreModes(_ modes: [String]) throws {
    // For the single-source app the parent is the entire choice. Its legacy
    // records were migrated in preferences; let TIS refresh any cached modes.
    guard !modes.contains(SourceRecoveryPolicy.bundle) else { return }
    for source in sources() where SourceRecoveryPolicy.legacyModes.contains(id(source)) {
      let wanted = modes.contains(id(source))
      if enabled(source) != wanted {
        try checked(wanted ? TISEnableInputSource(source) : TISDisableInputSource(source), "restore mode")
      }
    }
  }
  func select(_ wanted: String) throws {
    guard let source = modeSource(wanted) else { throw RecoveryFailure("Missing mode source: \(wanted)") }
    guard enabled(source) else { throw RecoveryFailure("Mode is disabled: \(wanted)") }
    guard selectable(source) else { throw RecoveryFailure("Mode is not selectable: \(wanted)") }
    if selected(source) { return }
    try checked(TISSelectInputSource(source), "select mode")
    guard let refreshed = modeSource(wanted), selected(refreshed) else {
      throw RecoveryFailure("Selection did not take effect: \(wanted)")
    }
  }
}

enum SourceRecovery {
  static let app = URL(fileURLWithPath: "/Library/Input Methods/Squirrel.app")
  static let label = "im.rime.inputmethod.Squirrel.SourceRecovery"
  static let home = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
  static let directory = home.appendingPathComponent("Library/Application Support/Squirrel/InstallationRecovery")
  static let stateURL = directory.appendingPathComponent("state.json")
  static let jobURL = directory.appendingPathComponent("task.plist")
  static let firstLabel = "im.rime.inputmethod.Squirrel.FirstInstall"
  static let firstStateURL = directory.appendingPathComponent("first-install.json")
  static let firstJobURL = directory.appendingPathComponent("first-install.plist")
  static let currentSourceURL = directory.appendingPathComponent("current-source.txt")
  static var executable: String { app.appendingPathComponent("Contents/Helpers/SourceRecovery").path }

  static func command(_ executable: String, _ args: [String]) throws -> (Int32, Data) {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: executable); p.arguments = args
    p.standardOutput = out; p.standardError = FileHandle.nullDevice
    try p.run(); let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, data)
  }
  static func info() throws -> (String, String) {
    guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
          let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          info["CFBundleIdentifier"] as? String == SourceRecoveryPolicy.bundle,
          let version = info["CFBundleVersion"] as? String,
          let inode = try FileManager.default.attributesOfItem(atPath: app.path)[.systemFileNumber] as? NSNumber else {
      throw RecoveryFailure("Missing canonical installed app")
    }
    return (version, version + ":" + inode.stringValue)
  }
  static func entries() -> [[String: String]] {
    let domain = "com.apple.inputsources" as CFString
    _ = CFPreferencesAppSynchronize(domain)
    // Query cfprefsd, not its asynchronously flushed on-disk plist.
    return CFPreferencesCopyAppValue("AppleEnabledThirdPartyInputSources" as CFString, domain) as? [[String: String]] ?? []
  }
  static func currentInputSourceID() -> String? {
    let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
  }
  static func isSingleSourceApp() -> Bool {
    guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
          let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
      return false
    }
    return info["ComponentInputModeDict"] == nil
  }
  // 1.x stored Hans/Hant as separate enabled third-party modes. The single
  // source keeps one parent record; remove the stale mode records but never
  // touch other input methods.
  static func migrateSingleSourceIfNeeded() {
    guard isSingleSourceApp() else { return }
    let domain = "com.apple.inputsources" as CFString
    _ = CFPreferencesAppSynchronize(domain)
    guard let raw = CFPreferencesCopyAppValue("AppleEnabledThirdPartyInputSources" as CFString, domain) as? [[String: String]],
          let migrated = SourceRecoveryPolicy.migrateSingleSource(raw) else { return }
    do {
      try privateDirectory()
      let backup = directory.appendingPathComponent("InputSources-before-single-source.plist")
      let data = try PropertyListSerialization.data(fromPropertyList: raw, format: .xml, options: 0)
      try data.write(to: backup, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
      CFPreferencesSetAppValue("AppleEnabledThirdPartyInputSources" as CFString, migrated as CFArray, domain)
      guard CFPreferencesAppSynchronize(domain) else {
        throw RecoveryFailure("synchronize failed")
      }
      print("Migrated legacy Squirrel modes to the single input source")
    } catch {
      print("Single-source migration skipped: \(error)")
    }
  }
  // preinstall runs this before quitting Squirrel. The file lets the post-install
  // helper restore only the source the user was actually on.
  static func recordCurrent() throws {
    try privateDirectory()
    let value = currentInputSourceID() ?? ""
    try Data(value.utf8).write(to: currentSourceURL, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: currentSourceURL.path)
    print("Recorded pre-install input source: \(value.isEmpty ? "(none)" : value)")
  }
  static func hasCurrentSourceRecord() -> Bool {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: currentSourceURL.path),
          let modified = attributes[.modificationDate] as? Date else { return false }
    return Date().timeIntervalSince(modified) < 600
  }
  static func recordedCurrent() -> String? {
    guard hasCurrentSourceRecord(),
          let data = try? Data(contentsOf: currentSourceURL),
          let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !text.isEmpty else { return nil }
    return text
  }
  static func receipt() -> String? {
    guard let (status, data) = try? command("/usr/sbin/pkgutil", ["--pkg-info-plist", SourceRecoveryPolicy.bundle]), status == 0,
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
    return plist["pkg-version"] as? String
  }
  static func installerRunning() throws -> Bool {
    for name in ["Installer", "installer"] {
      let (status, _) = try command("/usr/bin/pgrep", ["-x", name])
      guard status == 0 || status == 1 else { throw RecoveryFailure("Cannot query installer lifecycle") }
      if status == 0 { return true }
    }
    return false
  }
  static func privateDirectory() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
  }
  static func save(_ state: SourceRecoveryState) throws {
    try privateDirectory()
    try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
  }
  static func load() throws -> SourceRecoveryState { try JSONDecoder().decode(SourceRecoveryState.self, from: Data(contentsOf: stateURL)) }
  static func saveFirst(_ state: SourceRecoveryState) throws {
    try privateDirectory()
    try JSONEncoder().encode(state).write(to: firstStateURL, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: firstStateURL.path)
  }
  static func loadFirst() throws -> SourceRecoveryState { try JSONDecoder().decode(SourceRecoveryState.self, from: Data(contentsOf: firstStateURL)) }
  static func pause(_ seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { _ = CFRunLoopRunInMode(.defaultMode, min(0.1, end.timeIntervalSinceNow), false) }
  }
  static func withLock<T>(_ body: () throws -> T) throws -> T {
    try privateDirectory()
    let fd = open(directory.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw RecoveryFailure("Cannot open recovery lock") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw RecoveryFailure("Cannot lock recovery") }
    defer { flock(fd, LOCK_UN) }
    return try body()
  }
  static func prepare() throws {
    let (version, generation) = try info()
    migrateSingleSourceIfNeeded()
    guard let modes = SourceRecoveryPolicy.modes(entries()) else {
      print("Source recovery skipped: no explicitly enabled Squirrel parent and modes"); return
    }
    // preinstall always writes the file, even when the user was not on
    // Squirrel. Only fall back to the live TIS source when no record exists
    // (for example, an upgrade performed with --no-scripts).
    let currentSource = hasCurrentSourceRecord() ? recordedCurrent() : currentInputSourceID()
    let token: String? = try withLock {
      if let old = try? load(), old.generation == generation, old.phase == "completed" { return nil }
      let token = UUID().uuidString
      try save(SourceRecoveryState(token: token, generation: generation, version: version, modes: modes,
                                   currentSource: currentSource, phase: "pending",
                                   detail: "Waiting for Installer to exit and receipt to match"))
      return token
    }
    guard let token else { print("Source recovery already completed for this installation"); return }
    let uid = String(getuid())
    _ = try? command("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
    let log = directory.appendingPathComponent("recovery.log")
    if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: Data(), attributes: [.posixPermissions: 0o600]) }
    let job: [String: Any] = ["Label": label, "ProgramArguments": [executable, "--run", token], "RunAtLoad": true,
      "ProcessType": "Background", "StandardOutPath": log.path, "StandardErrorPath": log.path]
    try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: jobURL, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: jobURL.path)
    let (status, _) = try command("/bin/launchctl", ["bootstrap", "gui/\(uid)", jobURL.path])
    guard status == 0 else { throw RecoveryFailure("Cannot schedule recovery: \(status)") }
    print("Source recovery scheduled; it runs only after Installer exits")
  }
  // First install has no enabled parent yet. Schedule a job that waits for the
  // Installer to exit, registers/enables/selects the native source, then opens
  // the app so its one-time guide can offer the settings shortcuts. macOS may
  // still require a logout before a brand-new input method appears in System
  // Settings; the guide states that explicitly.
  static func prepareFirst() throws {
    let (version, generation) = try info()
    let token: String? = try withLock {
      if let old = try? loadFirst(), old.generation == generation, old.phase == "completed-first" { return nil }
      let token = UUID().uuidString
      try saveFirst(SourceRecoveryState(token: token, generation: generation, version: version, modes: [],
        currentSource: nil, phase: "pending-first", detail: "Waiting for Installer to exit"))
      return token
    }
    guard let token else { print("First-install source setup already completed for this installation"); return }
    let uid = String(getuid())
    _ = try? command("/bin/launchctl", ["bootout", "gui/\(uid)/\(firstLabel)"])
    let log = directory.appendingPathComponent("first-install.log")
    if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: Data(), attributes: [.posixPermissions: 0o600]) }
    let job: [String: Any] = ["Label": firstLabel, "ProgramArguments": [executable, "--run-first", token], "RunAtLoad": true,
      "ProcessType": "Background", "StandardOutPath": log.path, "StandardErrorPath": log.path]
    try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: firstJobURL, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: firstJobURL.path)
    let (status, _) = try command("/bin/launchctl", ["bootstrap", "gui/\(uid)", firstJobURL.path])
    guard status == 0 else { throw RecoveryFailure("Cannot schedule first-install source setup: \(status)") }
    print("First-install source setup scheduled; it runs only after Installer exits")
  }
  static func registeredSquirrelIDs() -> Set<String> {
    let sources = TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource]
    return Set(sources.compactMap { source -> String? in
      guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
      let id = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
      return SourceRecoveryPolicy.allowed.contains(id) ? id : nil
    })
  }
  static func serverPIDs() -> Set<String> {
    guard let (status, data) = try? command("/usr/bin/pgrep", ["-x", "-u", String(getuid()), "Squirrel"]),
          status == 0 else { return [] }
    return Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init))
  }
  static func stopRunningServers() {
    // IMK relaunches Squirrel at once while it is the current source, so wait
    // for the old PIDs to disappear rather than for no Squirrel at all.
    let old = serverPIDs()
    guard !old.isEmpty else { return }
    _ = try? command("/usr/bin/killall", ["-u", String(cString: getpwuid(getuid())!.pointee.pw_name), "Squirrel"])
    for _ in 0..<20 where !serverPIDs().isDisjoint(with: old) { pause(0.25) }
    print(serverPIDs().isDisjoint(with: old) ? "Stopped the old Squirrel server; IMK relaunches it on demand"
                                             : "Old Squirrel server did not exit")
  }
  static func configuredRefreshLayout() -> (id: String, source: TISInputSource)? {
    func string(_ source: TISInputSource, _ key: CFString) -> String? {
      guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
      return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }
    func bool(_ source: TISInputSource, _ key: CFString) -> Bool {
      guard let pointer = TISGetInputSourceProperty(source, key) else { return false }
      return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
    }
    let domain = "com.apple.HIToolbox" as CFString
    _ = CFPreferencesAppSynchronize(domain)
    let entries = CFPreferencesCopyAppValue("AppleEnabledInputSources" as CFString, domain) as? [[String: Any]] ?? []
    let sources = TISCreateInputSourceList(nil, false).takeRetainedValue() as! [TISInputSource]
    let layouts = sources.filter {
      string($0, kTISPropertyInputSourceType) == (kTISTypeKeyboardLayout as String) &&
        bool($0, kTISPropertyInputSourceIsSelectCapable) && bool($0, kTISPropertyInputSourceIsASCIICapable)
    }
    let candidates = layouts.compactMap { source -> (id: String, name: String)? in
      guard let id = string(source, kTISPropertyInputSourceID),
            let name = string(source, kTISPropertyLocalizedName) else { return nil }
      return (id, name)
    }
    guard let id = SourceRecoveryPolicy.cycleLayout(candidates, enabledEntries: entries),
          let source = layouts.first(where: { string($0, kTISPropertyInputSourceID) == id }) else { return nil }
    return (id, source)
  }
  static func cycleSelection(through layoutID: String) -> Bool {
    guard let layout = configuredRefreshLayout(), layout.id == layoutID,
          TISSelectInputSource(layout.source) == noErr else {
      return currentInputSourceID() == SourceRecoveryPolicy.bundle
    }
    pause(0.4)
    let backend = NativeSourceBackend()
    for _ in 0..<3 {
      do {
        try backend.select(SourceRecoveryPolicy.bundle)
        print("Re-selected Squirrel through a Latin layout to rebuild client input sessions")
        return true
      } catch { pause(0.4) }
    }
    return false
  }
  static func run(_ token: String) throws {
    let deadline = Date().addingTimeInterval(300)
    var readySince: Date?
    var launched = false
    while Date() < deadline {
      var state = try load()
      guard state.token == token, state.phase == "pending" else { return }
      let (_, generation) = try info()
      guard generation == state.generation else { return }
      let current = SourceRecoveryPolicy.modes(entries())
      let installing = try installerRunning()
      guard installing || current == state.modes else {
        // During package replacement an unrelated preference flush may lag.
        // Do not re-enable a source that is no longer explicitly enabled.
        state.phase = "skipped"; state.detail = "Enabled source choice changed before recovery"
        try save(state); return
      }
      if SourceRecoveryPolicy.ready(installerRunning: installing, receipt: receipt(), state: state, generation: generation, modes: current) {
        if !launched {
          // Match upstream Squirrel's postinstall: re-register only when TIS
          // lacks the source (or still has the old 1.x mode layout), and never
          // launch the IMK server ourselves. Re-registering an already
          // registered source and `open -g` both left jdmbp14 with a server
          // that looked selected but could not type, and an empty input menu.
          if SourceRecoveryPolicy.needsRegistration(registeredIDs: registeredSquirrelIDs(),
                                                    appIsSingleSource: isSingleSourceApp()) {
            _ = TISRegisterInputSource(app as CFURL)
            print("Registered input source from \(app.path)")
          }
          launched = true
        }
        if readySince == nil { readySince = Date() }
        if Date().timeIntervalSince(readySince!) >= 2 { break }
      } else { readySince = nil }
      pause(0.25)
    }
    guard readySince != nil, Date() < deadline else {
      try withLock {
        var state = try load(); guard state.token == token else { return }
        state.phase = "deferred"; state.detail = "Installer still active or receipt not ready; no source changes made"
        try save(state)
      }; return
    }
    try withLock {
      var state = try load()
      guard state.token == token, state.phase == "pending" else { return }
      let (_, generation) = try info()
      guard SourceRecoveryPolicy.ready(installerRunning: try installerRunning(), receipt: receipt(), state: state, generation: generation, modes: SourceRecoveryPolicy.modes(entries())) else { return }
      state.phase = "running"; state.detail = "Restoring the enabled Squirrel parent and modes without disabling the parent"; try save(state)
      do {
        let shouldSelect = SourceRecoveryPolicy.restorableSource(
          current: state.currentSource, modes: state.modes) != nil
        let refreshLayout = configuredRefreshLayout()
        // Stopping the only keyboard input method can leave the existing
        // client sessions unusable and let macOS fall back to a built-in
        // layout. Leave the server alive if no configured layout can refresh
        // those sessions. IMK will use the new app on the next launch.
        let restartDeferred = refreshLayout == nil && !serverPIDs().isEmpty
        if refreshLayout != nil { stopRunningServers() }
        var selected = try restoreSourceParent(NativeSourceBackend(), modes: state.modes,
                                               currentSource: state.currentSource)
        if selected, let refreshLayout { selected = cycleSelection(through: refreshLayout.id) }
        var stable = 0
        let end = Date().addingTimeInterval(30)
        while Date() < end {
          if SourceRecoveryPolicy.modes(entries()) == state.modes { stable += 1 } else { stable = 0 }
          if stable >= 4 {
            state.phase = "completed"
            if !shouldSelect {
              state.detail = "Squirrel records restored; the user was not on Squirrel before the upgrade"
            } else if selected {
              state.detail = "Squirrel records restored and the pre-upgrade input source was selected"
            } else {
              state.detail = "Squirrel records restored; the pre-upgrade source could not be selected"
            }
            if restartDeferred {
              state.detail += "; the existing server was left running and the update takes effect when Squirrel next launches"
              print("No configured refresh layout; the running Squirrel server was left in place")
            }
            try save(state)
            try? FileManager.default.removeItem(at: jobURL)
            try? FileManager.default.removeItem(at: currentSourceURL)
            print("Source recovery completed for \(state.version)"); return
          }
          pause(0.25)
        }
        throw RecoveryFailure("Source records did not stabilize after refresh")
      } catch {
        state.phase = "failed"; state.detail = String(describing: error); try save(state); throw error
      }
    }
  }
  static func runFirst(_ token: String) throws {
    let deadline = Date().addingTimeInterval(300)
    var readySince: Date?
    while Date() < deadline {
      let state = try loadFirst()
      guard state.token == token, state.phase == "pending-first" else { return }
      let (_, generation) = try info()
      guard generation == state.generation else { return }
      let installing = try installerRunning()
      let receiptReady = receipt() == state.version
      if !installing && receiptReady {
        if readySince == nil { readySince = Date() }
        if Date().timeIntervalSince(readySince!) >= 2 { break }
      } else { readySince = nil }
      pause(0.25)
    }
    guard readySince != nil, Date() < deadline else {
      try withLock {
        var state = try loadFirst(); guard state.token == token else { return }
        state.phase = "deferred-first"; state.detail = "Installer still active or receipt not ready; no source changes made"
        try saveFirst(state)
      }
      return
    }
    try withLock {
      var state = try loadFirst()
      guard state.token == token, state.phase == "pending-first" else { return }
      state.phase = "running-first"; state.detail = "Registering and enabling the native input source"; try saveFirst(state)
      let exe = app.appendingPathComponent("Contents/MacOS/Squirrel").path
      for _ in 0..<5 {
        _ = try? command(exe, ["--register-input-source"])
        _ = try? command(exe, ["--enable-input-source"])
        pause(0.5)
      }
      // Opening the normal app shows the first-run guide even if macOS still
      // requires a logout before the input source appears in System Settings.
      _ = try? command("/usr/bin/open", ["-g", app.path])
      state.phase = "completed-first"; state.detail = "Input source registered and enabled; app opened for first-run guide"; try saveFirst(state)
      try? FileManager.default.removeItem(at: firstJobURL)
      print("First-install source setup completed for \(state.version)")
    }
  }
}

@main struct SourceRecoveryMain {
  static func main() {
    do {
      let args = CommandLine.arguments
      if args.count == 2 && args[1] == "--record-current" { try SourceRecovery.recordCurrent() }
      else if args.count == 2 && args[1] == "--prepare" { try SourceRecovery.prepare() }
      else if args.count == 3 && args[1] == "--run" { try SourceRecovery.run(args[2]) }
      else if args.count == 2 && args[1] == "--prepare-first" { try SourceRecovery.prepareFirst() }
      else if args.count == 3 && args[1] == "--run-first" { try SourceRecovery.runFirst(args[2]) }
      else { throw RecoveryFailure("Expected --record-current, --prepare, --run, --prepare-first or --run-first") }
    } catch { fputs("Source recovery: \(error)\n", stderr); exit(1) }
  }
}
#endif
