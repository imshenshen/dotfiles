import Foundation
import Carbon
import Darwin

struct CleanupSnapshot: Codable {
  var id: String
  var bundleID: String
  var kind: String
  var name: String
  var enabled: Bool
  var selected: Bool
  var selectable: Bool
}

struct CleanupBackup: Codable {
  var createdAt: String
  var sources: [CleanupSnapshot]
  // IDs that were in AppleEnabledInputSources/AppleEnabledThirdPartyInputSources
  // when the backup was taken. Restore must not re-enable built-in sources that
  // merely reported IsEnabled but were never in the user's list.
  var userEnabled: [String]? = nil
}

protocol CleanupBackend {
  func snapshot() throws -> [CleanupSnapshot]
  func enable(_ id: String) throws
  func disable(_ id: String) throws
  func select(_ id: String) throws
}

enum CleanupPolicy {
  static let squirrelBundle = "im.rime.inputmethod.Squirrel"
  static let squirrelParent = squirrelBundle
  // The single-source app exposes the parent itself; keep the old mode IDs so
  // cleanup can still protect/migrate records left by 1.x.
  static let squirrelModes: Set<String> = [squirrelBundle, squirrelBundle + ".Hans", squirrelBundle + ".Hant"]
  // ABC is the Latin layout kept next to Squirrel (lock screen, upgrade
  // session refresh). The default cleanup removes U.S. only while ABC stays.
  static let keptLatinID = "com.apple.keylayout.ABC"
  static let defaultTargetIDs: Set<String> = ["com.apple.keylayout.US"]
  static func isKeyboard(_ source: CleanupSnapshot) -> Bool {
    source.kind == "TISTypeKeyboardLayout" ||
      source.kind == "TISTypeKeyboardInputMode" ||
      source.kind == "TISTypeKeyboardInputMethodModeEnabled" ||
      source.kind == "TISTypeKeyboardInputMethodWithoutModes"
  }
  // HIToolbox records a mode-less input method as a bundle record. Writing the
  // single-source parent as an "Input Mode" whose mode ID equals the bundle ID
  // names a source that does not exist, so the next login falls back to U.S./ABC.
  static func selectionRecord(for id: String) -> [String: String] {
    if id == squirrelParent {
      return ["Bundle ID": squirrelBundle, "InputSourceKind": "Keyboard Input Method"]
    }
    return ["Bundle ID": squirrelBundle, "Input Mode": id, "InputSourceKind": "Input Mode"]
  }
  static func isSquirrel(_ source: CleanupSnapshot) -> Bool {
    source.id == squirrelParent || squirrelModes.contains(source.id)
  }
  // TIS reports some built-in sources (Ainu, Kotoeri kana, ...) as enabled even
  // when they are not in the user's input-source list. Only the two preference
  // arrays define what the user actually has, so never remove beyond that set.
  static func targets(_ sources: [CleanupSnapshot], userEnabled: Set<String>,
                      allNonRime: Bool) -> [CleanupSnapshot] {
    let abcKept = sources.contains { $0.id == keptLatinID && $0.enabled && userEnabled.contains($0.id) }
    return sources.filter { source in
      guard source.enabled, userEnabled.contains(source.id),
            isKeyboard(source), !isSquirrel(source) else { return false }
      if allNonRime { return true }
      return abcKept && defaultTargetIDs.contains(source.id)
    }
  }
  static func enabledSquirrelModes(_ sources: [CleanupSnapshot]) -> [String] {
    sources.filter { squirrelModes.contains($0.id) && $0.enabled && $0.selectable }
      .map { $0.id }.sorted()
  }
  static func preferredSquirrelMode(_ sources: [CleanupSnapshot]) -> String? {
    let modes = enabledSquirrelModes(sources)
    if modes.contains(squirrelParent) { return squirrelParent }
    return modes.contains(squirrelBundle + ".Hans") ? squirrelBundle + ".Hans" : modes.first
  }
  // Refuse to remove everything when the Squirrel parent is disabled or no
  // enabled, selectable Squirrel mode would remain.
  static func canClean(_ sources: [CleanupSnapshot], targets: [CleanupSnapshot]) -> Bool {
    guard sources.contains(where: { $0.id == squirrelParent && $0.enabled }) else { return false }
    let removed = Set(targets.map { $0.id })
    return sources.contains {
      squirrelModes.contains($0.id) && $0.enabled && $0.selectable && !removed.contains($0.id)
    }
  }
  // Disable modes before their parent method so removing the parent cannot
  // race the mode record.
  static func removalOrder(_ targets: [CleanupSnapshot]) -> [CleanupSnapshot] {
    targets.sorted { left, right in
      let leftParent = left.kind == "TISTypeKeyboardInputMethodModeEnabled"
      let rightParent = right.kind == "TISTypeKeyboardInputMethodModeEnabled"
      if leftParent != rightParent { return !leftParent }
      return left.id < right.id
    }
  }
}

#if !INPUT_SOURCE_CLEANUP_TEST
struct CleanupFailure: Error, CustomStringConvertible {
  let description: String
  init(_ text: String) { description = text }
}

final class NativeCleanupBackend: CleanupBackend {
  private func sources() -> [TISInputSource] {
    TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource]
  }
  private func string(_ source: TISInputSource, _ key: CFString) -> String {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return "" }
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
  }
  private func bool(_ source: TISInputSource, _ key: CFString) -> Bool {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return false }
    return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
  }
  private func find(_ id: String) -> TISInputSource? {
    sources().first { string($0, kTISPropertyInputSourceID) == id }
  }
  private func snapshot(_ source: TISInputSource) -> CleanupSnapshot {
    CleanupSnapshot(
      id: string(source, kTISPropertyInputSourceID),
      bundleID: string(source, kTISPropertyBundleID),
      kind: string(source, kTISPropertyInputSourceType),
      name: string(source, kTISPropertyLocalizedName),
      enabled: bool(source, kTISPropertyInputSourceIsEnabled),
      selected: bool(source, kTISPropertyInputSourceIsSelected),
      selectable: bool(source, kTISPropertyInputSourceIsSelectCapable))
  }
  func snapshot() throws -> [CleanupSnapshot] {
    sources().map(snapshot).filter { !$0.id.isEmpty }
  }
  func enable(_ id: String) throws {
    guard let source = find(id) else { throw CleanupFailure("Missing source: \(id)") }
    if bool(source, kTISPropertyInputSourceIsEnabled) { return }
    let status = TISEnableInputSource(source)
    guard status == noErr else { throw CleanupFailure("enable \(id): \(status)") }
    try verify(id, enabled: true, action: "enable")
  }
  func disable(_ id: String) throws {
    guard let source = find(id) else { return }
    if !bool(source, kTISPropertyInputSourceIsEnabled) { return }
    let status = TISDisableInputSource(source)
    guard status == noErr else { throw CleanupFailure("disable \(id): \(status)") }
    try verify(id, enabled: false, action: "disable")
  }
  func select(_ id: String) throws {
    guard let source = find(id) else { throw CleanupFailure("Missing source: \(id)") }
    guard bool(source, kTISPropertyInputSourceIsEnabled) else {
      throw CleanupFailure("Mode is disabled: \(id)")
    }
    guard bool(source, kTISPropertyInputSourceIsSelectCapable) else {
      throw CleanupFailure("Mode is not selectable: \(id)")
    }
    if bool(source, kTISPropertyInputSourceIsSelected) { return }
    let status = TISSelectInputSource(source)
    guard status == noErr else { throw CleanupFailure("select \(id): \(status)") }
    for _ in 0..<10 {
      if let refreshed = find(id), bool(refreshed, kTISPropertyInputSourceIsSelected) { return }
      usleep(100_000)
    }
    throw CleanupFailure("TIS reported success but \(id) was not selected")
  }
  private func verify(_ id: String, enabled wanted: Bool, action: String) throws {
    for _ in 0..<10 {
      if let refreshed = find(id), bool(refreshed, kTISPropertyInputSourceIsEnabled) == wanted { return }
      usleep(100_000)
    }
    throw CleanupFailure("TIS reported success but \(action) of \(id) did not take effect")
  }
}

enum Cleanup {
  static let home = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
  static let directory = home.appendingPathComponent("Library/Application Support/Squirrel/InputSourceBackups")
  // HIToolbox entries contain KeyboardLayout ID as a number, so this must be
  // [[String: Any]]; casting the whole array to [[String: String]] fails.
  static func prefEntries(_ domain: String, _ key: String) -> [[String: Any]] {
    let d = domain as CFString
    _ = CFPreferencesAppSynchronize(d)
    return CFPreferencesCopyAppValue(key as CFString, d) as? [[String: Any]] ?? []
  }
  static func userEnabledIDs(_ sources: [CleanupSnapshot]) -> Set<String> {
    var ids = Set<String>()
    for (domain, key) in [("com.apple.HIToolbox", "AppleEnabledInputSources"),
                          ("com.apple.inputsources", "AppleEnabledThirdPartyInputSources")] {
      for entry in prefEntries(domain, key) {
        if let mode = entry["Input Mode"] as? String { ids.insert(mode) }
        if (entry["InputSourceKind"] as? String) == "Keyboard Input Method",
           let bundle = entry["Bundle ID"] as? String {
          ids.insert(bundle)
        }
        if let name = entry["KeyboardLayout Name"] as? String,
           let source = sources.first(where: { $0.kind == "TISTypeKeyboardLayout" && $0.name == name }) {
          ids.insert(source.id)
        }
      }
    }
    return ids
  }
  static func matches(_ entry: [String: Any], _ target: CleanupSnapshot) -> Bool {
    if target.kind == "TISTypeKeyboardLayout" {
      return (entry["KeyboardLayout Name"] as? String) == target.name
    }
    return (entry["Input Mode"] as? String) == target.id ||
      ((entry["Bundle ID"] as? String) == target.id &&
       (entry["InputSourceKind"] as? String) == "Keyboard Input Method")
  }
  static func residualPrefs(_ targets: [CleanupSnapshot]) -> [String] {
    let hitoolbox = prefEntries("com.apple.HIToolbox", "AppleEnabledInputSources")
    let thirdParty = prefEntries("com.apple.inputsources", "AppleEnabledThirdPartyInputSources")
    return targets.compactMap { target in
      let present = hitoolbox.contains { matches($0, target) } ||
        thirdParty.contains { matches($0, target) }
      return present ? target.id : nil
    }
  }
  @discardableResult
  static func writeArray(_ domain: String, _ key: String, _ value: [[String: Any]]) -> Bool {
    let d = domain as CFString
    CFPreferencesSetAppValue(key as CFString, value as CFArray, d)
    return CFPreferencesAppSynchronize(d)
  }
  @discardableResult
  static func writeDictionary(_ domain: String, _ key: String, _ value: [String: Any]) -> Bool {
    let d = domain as CFString
    CFPreferencesSetAppValue(key as CFString, value as CFDictionary, d)
    return CFPreferencesAppSynchronize(d)
  }
  @discardableResult
  static func writeString(_ domain: String, _ key: String, _ value: String) -> Bool {
    let d = domain as CFString
    CFPreferencesSetAppValue(key as CFString, value as CFString, d)
    return CFPreferencesAppSynchronize(d)
  }
  static func readPlist(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
  }
  @discardableResult
  static func removeKey(_ domain: String, _ key: String) -> Bool {
    let d = domain as CFString
    CFPreferencesSetAppValue(key as CFString, nil, d)
    return CFPreferencesAppSynchronize(d)
  }
  // On current macOS, TISDisableInputSource returns noErr for built-in layouts
  // and input modes but does not apply the change. The supported System
  // Settings path ultimately edits these same preference records, so use that
  // as a verified, backed-up fallback. Parent input methods still use TIS.
  static func removeFromPrefs(_ targets: [CleanupSnapshot], squirrelMode: String) -> [String] {
    var failures: [String] = []
    let hitoolbox = "com.apple.HIToolbox"
    let thirdPartyDomain = "com.apple.inputsources"
    let squirrelEntry: [String: Any] = CleanupPolicy.selectionRecord(for: squirrelMode)
    let enabled = prefEntries(hitoolbox, "AppleEnabledInputSources")
    let filteredEnabled = enabled.filter { entry in !targets.contains { matches(entry, $0) } }
    if filteredEnabled.count != enabled.count,
       !writeArray(hitoolbox, "AppleEnabledInputSources", filteredEnabled) {
      failures.append("AppleEnabledInputSources synchronize failed")
    }
    let selected = prefEntries(hitoolbox, "AppleSelectedInputSources")
    if selected.contains(where: { entry in targets.contains { matches(entry, $0) } }),
       !writeArray(hitoolbox, "AppleSelectedInputSources", [squirrelEntry]) {
      failures.append("AppleSelectedInputSources synchronize failed")
    }
    let history = prefEntries(hitoolbox, "AppleInputSourceHistory")
    let filteredHistory = history.filter { entry in !targets.contains { matches(entry, $0) } }
    if filteredHistory.count != history.count,
       !writeArray(hitoolbox, "AppleInputSourceHistory", filteredHistory) {
      failures.append("AppleInputSourceHistory synchronize failed")
    }
    let layoutKey = "AppleCurrentKeyboardLayoutInputSourceID"
    if let layout = CFPreferencesCopyAppValue(layoutKey as CFString, hitoolbox as CFString) as? String,
       targets.contains(where: { $0.kind == "TISTypeKeyboardLayout" && $0.id == layout }),
       !removeKey(hitoolbox, layoutKey) {
      failures.append("\(layoutKey) synchronize failed")
    }
    let savedKey = "AppleSavedCurrentInputSource"
    if let saved = CFPreferencesCopyAppValue(savedKey as CFString, hitoolbox as CFString) as? [String: Any],
       targets.contains(where: { matches(saved, $0) }),
       !writeDictionary(hitoolbox, savedKey, squirrelEntry) {
      failures.append("\(savedKey) synchronize failed")
    }
    let thirdParty = prefEntries(thirdPartyDomain, "AppleEnabledThirdPartyInputSources")
    let filteredThirdParty = thirdParty.filter { entry in !targets.contains { matches(entry, $0) } }
    if filteredThirdParty.count != thirdParty.count,
       !writeArray(thirdPartyDomain, "AppleEnabledThirdPartyInputSources", filteredThirdParty) {
      failures.append("AppleEnabledThirdPartyInputSources synchronize failed")
    }
    return failures
  }
  static func backup(_ sources: [CleanupSnapshot], userEnabled: Set<String>) throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
    let folder = directory.appendingPathComponent(stamp)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let data = try JSONEncoder.pretty.encode(CleanupBackup(createdAt: stamp, sources: sources,
                                                           userEnabled: userEnabled.sorted()))
    let snapshotURL = folder.appendingPathComponent("snapshot.json")
    try data.write(to: snapshotURL, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshotURL.path)
    for name in ["com.apple.HIToolbox.plist", "com.apple.inputsources.plist"] {
      let source = home.appendingPathComponent("Library/Preferences/\(name)")
      if FileManager.default.fileExists(atPath: source.path) {
        let destination = folder.appendingPathComponent(name)
        try? FileManager.default.copyItem(at: source, to: destination)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
      }
    }
    try stamp.write(to: directory.appendingPathComponent("latest.txt"), atomically: true, encoding: .utf8)
    return folder
  }
  static func restore(_ folder: URL) throws {
    // Preference records are the authoritative input-source list; restore them
    // directly so the rollback does not depend on TIS enable (which may no-op).
    var restored = false
    if let plist = readPlist(folder.appendingPathComponent("com.apple.HIToolbox.plist")) {
      if let enabled = plist["AppleEnabledInputSources"] as? [[String: Any]] {
        restored = writeArray("com.apple.HIToolbox", "AppleEnabledInputSources", enabled) || restored
      }
      if let selected = plist["AppleSelectedInputSources"] as? [[String: Any]] {
        restored = writeArray("com.apple.HIToolbox", "AppleSelectedInputSources", selected) || restored
      }
      if let layout = plist["AppleCurrentKeyboardLayoutInputSourceID"] as? String {
        restored = writeString("com.apple.HIToolbox", "AppleCurrentKeyboardLayoutInputSourceID", layout) || restored
      }
    }
    if let plist = readPlist(folder.appendingPathComponent("com.apple.inputsources.plist")),
       let enabled = plist["AppleEnabledThirdPartyInputSources"] as? [[String: Any]] {
      restored = writeArray("com.apple.inputsources", "AppleEnabledThirdPartyInputSources", enabled) || restored
    }
    guard restored else {
      print("No preference snapshots in \(folder.path); use System Settings")
      return
    }
    print("Restored input-source preferences from \(folder.path)")
    // Best-effort nudge in case the selected source needs a TIS update.
    let data = try Data(contentsOf: folder.appendingPathComponent("snapshot.json"))
    let backup = try JSONDecoder().decode(CleanupBackup.self, from: data)
    if let selected = backup.sources.first(where: { $0.selected }) {
      do { try NativeCleanupBackend().select(selected.id); print("Selected \(selected.id)") }
      catch { print("Preference restore wrote \(selected.id) as selected; TIS selection failed: \(error)") }
    }
  }
  static func run(apply: Bool, allNonRime: Bool) throws {
    let backend = NativeCleanupBackend()
    let before = try backend.snapshot()
    let userEnabled = userEnabledIDs(before)
    let targets = CleanupPolicy.targets(before, userEnabled: userEnabled, allNonRime: allNonRime)
    print("Current user-enabled keyboard sources:")
    for source in before.filter({ userEnabled.contains($0.id) && CleanupPolicy.isKeyboard($0) && $0.enabled }) {
      let flags = [source.selected ? "selected" : nil, source.selectable ? nil : "not-selectable"]
        .compactMap { $0 }.joined(separator: ", ")
      print("  \(source.id) [\(source.kind)\(flags.isEmpty ? "" : ", \(flags)")]")
    }
    guard !targets.isEmpty else { print("Nothing to remove."); return }
    print("Targets:")
    for target in CleanupPolicy.removalOrder(targets) { print("  \(target.id)") }
    guard CleanupPolicy.canClean(before, targets: targets) else {
      throw CleanupFailure("Refusing: the Squirrel parent and at least one enabled Squirrel mode must remain")
    }
    if !apply {
      print("Dry run only; re-run with --apply to remove these sources.")
      return
    }
    let folder = try backup(before, userEnabled: userEnabled)
    print("Backup: \(folder.path)")
    if let mode = CleanupPolicy.preferredSquirrelMode(before),
       !(before.first(where: { $0.id == mode })?.selected ?? false) {
      try backend.select(mode)
      print("Selected \(mode) before removal")
    }
    var tisNotes: [String] = []
    for target in CleanupPolicy.removalOrder(targets) {
      do { try backend.disable(target.id); print("Disabled \(target.id)") }
      catch { tisNotes.append("\(target.id): \(error)") }
    }
    let squirrelMode = CleanupPolicy.preferredSquirrelMode(before)
      ?? CleanupPolicy.squirrelBundle + ".Hans"
    let prefsFailures = removeFromPrefs(targets, squirrelMode: squirrelMode)
    // TIS and cfprefsd update asynchronously; the preference records are what
    // the input menu and System Settings display.
    var residuals = residualPrefs(targets)
    for _ in 0..<20 where !residuals.isEmpty {
      usleep(250_000)
      residuals = residualPrefs(targets)
    }
    let after = try backend.snapshot()
    if let mode = CleanupPolicy.preferredSquirrelMode(after),
       !(after.first(where: { $0.id == mode })?.selected ?? false) {
      do { try backend.select(mode); print("Selected \(mode) after removal") }
      catch { tisNotes.append("select \(mode): \(error)") }
    }
    let final = try backend.snapshot()
    let selectedMode = final.first { $0.selected && CleanupPolicy.squirrelModes.contains($0.id) }?.id
    let parentEnabled = final.contains { $0.id == CleanupPolicy.squirrelParent && $0.enabled }
    let tisStillEnabled = targets.filter { target in
      final.contains { $0.id == target.id && $0.enabled }
    }
    for note in tisNotes { print("TIS note: \(note)") }
    for failure in prefsFailures { print("FAILED: \(failure)") }
    if !residuals.isEmpty { print("Preference records still list: \(residuals.joined(separator: ", "))") }
    if !tisStillEnabled.isEmpty {
      print("TIS view still reports enabled (may lag; preference records are authoritative): \(tisStillEnabled.map { $0.id }.joined(separator: ", "))")
    }
    if prefsFailures.isEmpty && residuals.isEmpty && parentEnabled, let selectedMode {
      print("PASS: only the requested Squirrel input sources remain; selected \(selectedMode)")
    } else {
      print("PARTIAL: macOS did not apply every removal; use System Settings > Keyboard > Input Sources to finish")
      exit(2)
    }
  }
}

extension JSONEncoder {
  static var pretty: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return encoder
  }
}

@main struct InputSourceCleanupMain {
  static func main() {
    do {
      var apply = false
      var allNonRime = false
      var restore: String?
      var args = Array(CommandLine.arguments.dropFirst())
      while !args.isEmpty {
        switch args.removeFirst() {
        case "--apply": apply = true
        case "--dry-run": apply = false
        case "--all-non-rime": allNonRime = true
        case "--restore":
          guard !args.isEmpty else { throw CleanupFailure("--restore needs a backup directory") }
          restore = args.removeFirst()
        default: throw CleanupFailure("Usage: InputSourceCleanup [--dry-run|--apply] [--all-non-rime] [--restore DIR]")
        }
      }
      if let restore {
        let folder = restore == "latest"
          ? try String(contentsOf: Cleanup.directory.appendingPathComponent("latest.txt"), encoding: .utf8)
              .trimmingCharacters(in: .whitespacesAndNewlines)
          : restore
        try Cleanup.restore(URL(fileURLWithPath: folder))
      } else {
        try Cleanup.run(apply: apply, allNonRime: allNonRime)
      }
    } catch {
      fputs("Input source cleanup: \(error)\n", stderr)
      exit(1)
    }
  }
}
#endif
