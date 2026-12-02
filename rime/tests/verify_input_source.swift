// Read-only acceptance probe for the installed single-source Squirrel.
// It never enables, disables, selects or registers an input source and never
// writes preferences; it only reports what TIS and the preference arrays say.
import Carbon
import Foundation

let bundle = "im.rime.inputmethod.Squirrel"
let legacyModes = [bundle + ".Hans", bundle + ".Hant"]
let app = URL(fileURLWithPath: CommandLine.arguments.count > 1
              ? CommandLine.arguments[1] : "/Library/Input Methods/Squirrel.app")
var failures = 0
func pass(_ text: String) { print("PASS: \(text)") }
func warn(_ text: String) { print("WARN: \(text)") }
func fail(_ text: String) { print("FAIL: \(text)"); failures += 1 }

func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
  guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
  return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
}
func string(_ source: TISInputSource, _ key: CFString) -> String { property(source, key) as? String ?? "" }
func bool(_ source: TISInputSource, _ key: CFString) -> Bool { (property(source, key) as? Bool) ?? false }

// 1. Installed build markers.
let localBuild = app.appendingPathComponent("Contents/Resources/LocalBuild.plist")
if let data = try? Data(contentsOf: localBuild),
   let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
  let version = plist["ReleaseVersion"] as? String ?? "?"
  print("Installed build: \(version) recovery=v\(plist["ParentSourceRecoveryVersion"] ?? "?")")
  for key in ["SingleInputSource", "ASCIIInputSource", "SecureInputOwnerScoped", "LockScreenSourceRestore", "SecureInputSourceRestore"] {
    if plist[key] as? Bool == true { pass("\(key)=true") } else { fail("\(key) missing in LocalBuild.plist") }
  }
} else {
  fail("cannot read \(localBuild.path)")
}

// 2. TIS view of the installed source.
let all = TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource]
let squirrel = all.filter { string($0, kTISPropertyInputSourceID) == bundle }
if squirrel.count != 1 {
  fail("expected one TIS source \(bundle), found \(squirrel.count)")
} else {
  let source = squirrel[0]
  let type = string(source, kTISPropertyInputSourceType)
  let languages = (property(source, kTISPropertyInputSourceLanguages) as? [String]) ?? []
  print("TIS: type=\(type) enabled=\(bool(source, kTISPropertyInputSourceIsEnabled)) " +
        "selectable=\(bool(source, kTISPropertyInputSourceIsSelectCapable)) " +
        "ascii=\(bool(source, kTISPropertyInputSourceIsASCIICapable)) languages=\(languages) " +
        "name=\(string(source, kTISPropertyLocalizedName))")
  type == (kTISTypeKeyboardInputMethodWithoutModes as String)
    ? pass("single mode-less source") : fail("type \(type) is not the v4 single source (stale TIS cache until logout?)")
  bool(source, kTISPropertyInputSourceIsEnabled) ? pass("enabled") : fail("not enabled")
  bool(source, kTISPropertyInputSourceIsSelectCapable) ? pass("selectable") : fail("not selectable")
  bool(source, kTISPropertyInputSourceIsASCIICapable) ? pass("ASCII-capable") : fail("not ASCII-capable")
  if languages.first != "zh-Hans" { warn("primary language is \(languages.first ?? "none"), expected zh-Hans") }
}
let staleModes = all.filter { legacyModes.contains(string($0, kTISPropertyInputSourceID)) }
staleModes.isEmpty ? pass("no legacy Hans/Hant modes in TIS")
  : fail("legacy modes still registered: \(staleModes.map { string($0, kTISPropertyInputSourceID) })")
let asciiList = TISCreateASCIICapableInputSourceList().takeRetainedValue() as! [TISInputSource]
asciiList.contains { string($0, kTISPropertyInputSourceID) == bundle }
  ? pass("listed by TISCreateASCIICapableInputSourceList") : fail("missing from ASCII-capable list")
let current = string(TISCopyCurrentKeyboardInputSource().takeRetainedValue(), kTISPropertyInputSourceID)
print("Current input source: \(current)")

// 3. Preference records (read through cfprefsd, never written).
func prefArray(_ key: String, _ domain: String) -> [[String: Any]] {
  CFPreferencesAppSynchronize(domain as CFString)
  return CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? [[String: Any]] ?? []
}
let thirdParty = prefArray("AppleEnabledThirdPartyInputSources", "com.apple.inputsources")
let ownRecords = thirdParty.filter { $0["Bundle ID"] as? String == bundle }
ownRecords.contains { $0["InputSourceKind"] as? String == "Keyboard Input Method" && $0["Input Mode"] == nil }
  ? pass("enabled list has the parent record") : fail("enabled list lacks the Squirrel parent record")
let modeRecords = ownRecords.filter { $0["Input Mode"] != nil }
modeRecords.isEmpty ? pass("no legacy Input Mode records in enabled list")
  : warn("enabled list still has Input Mode records: \(modeRecords.compactMap { $0["Input Mode"] })")
for key in ["AppleSelectedInputSources", "AppleInputSourceHistory"] {
  let malformed = prefArray(key, "com.apple.HIToolbox").filter {
    $0["Bundle ID"] as? String == bundle && ($0["Input Mode"] as? String).map { $0 == bundle || legacyModes.contains($0) } == true
  }
  malformed.isEmpty ? pass("\(key) has no mode record for the single source")
    : fail("\(key) names a non-existent Squirrel mode: \(malformed)")
}

// 4. Upgrade helper outcome.
let home = FileManager.default.homeDirectoryForCurrentUser
let state = home.appendingPathComponent("Library/Application Support/Squirrel/InstallationRecovery/state.json")
if let data = try? Data(contentsOf: state),
   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
  print("Recovery: version=\(json["version"] ?? "?") phase=\(json["phase"] ?? "?") detail=\(json["detail"] ?? "")")
  if json["phase"] as? String != "completed" { warn("last source recovery did not complete") }
}
let running = Process()
running.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
running.arguments = ["-x", "Squirrel"]
running.standardOutput = FileHandle.nullDevice
try? running.run(); running.waitUntilExit()
running.terminationStatus == 0 ? pass("Squirrel process is running") : warn("Squirrel process is not running")

print(failures == 0 ? "RESULT: PASS (manual desktop checks still required)" : "RESULT: \(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
