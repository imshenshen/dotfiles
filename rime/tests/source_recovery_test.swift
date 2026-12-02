import Foundation

enum ExpectedFailure: Error { case injected }
final class Backend: SourceRecoveryBackend {
  var calls: [String] = []
  var enabled = true
  var modes: [String]
  var current: String?
  var fail: String?
  init(_ modes: [String], fail: String? = nil) { self.modes = modes; self.fail = fail }
  func step(_ action: String) throws {
    calls.append(action)
    if fail == action { fail = nil; throw ExpectedFailure.injected }
  }
  func validate(modes: [String]) throws { try step("validate") }
  func ensureParentEnabled() throws { try step("enable"); enabled = true }
  func restoreModes(_ modes: [String]) throws { try step("restore"); self.modes = modes }
  func select(_ id: String) throws { try step("select"); current = id }
}
@main struct Tests {
  static func main() throws {
    let bundle = SourceRecoveryPolicy.bundle
    let hans = bundle + ".Hans", hant = bundle + ".Hant"
    let abc = "com.apple.keylayout.ABC"
    let parent = ["Bundle ID": bundle, "InputSourceKind": "Keyboard Input Method"]
    let mode = ["Bundle ID": bundle, "Input Mode": hans, "InputSourceKind": "Input Mode"]
    assert(SourceRecoveryPolicy.modes([mode]) == nil)
    // A parent-only entry is the new single-source app.
    assert(SourceRecoveryPolicy.modes([parent]) == [bundle])
    assert(SourceRecoveryPolicy.modes([parent, mode, mode]) == nil)
    assert(SourceRecoveryPolicy.modes([parent, mode]) == [hans])
    assert(SourceRecoveryPolicy.canonicalSource(hans) == bundle)
    // Re-register only a missing source or a stale 1.x mode layout; never an
    // already registered single source (that breaks the session input menu).
    assert(!SourceRecoveryPolicy.needsRegistration(registeredIDs: [bundle], appIsSingleSource: true))
    let layouts = [(id: "com.apple.keylayout.US", name: "U.S."),
                   (id: abc, name: "ABC"),
                   (id: "com.apple.keylayout.Dvorak", name: "Dvorak")]
    func layoutEntry(_ name: String, id: Int) -> [String: Any] {
      ["InputSourceKind": "Keyboard Layout", "KeyboardLayout Name": name, "KeyboardLayout ID": id]
    }
    let abcEntry = layoutEntry("ABC", id: 252)
    let usEntry = layoutEntry("U.S.", id: 0)
    let dvorakEntry = layoutEntry("Dvorak", id: 16300)
    let palette = ["InputSourceKind": "Non Keyboard Input Method", "Bundle ID": "com.apple.CharacterPaletteIM"]
    assert(SourceRecoveryPolicy.cycleLayout(layouts, enabledEntries: [palette]) == nil)
    assert(SourceRecoveryPolicy.cycleLayout(layouts, enabledEntries: []) == nil)
    assert(SourceRecoveryPolicy.cycleLayout(layouts, enabledEntries: [usEntry, abcEntry, dvorakEntry]) == abc)
    assert(SourceRecoveryPolicy.cycleLayout(layouts, enabledEntries: [usEntry, dvorakEntry]) == layouts[0].id)
    assert(SourceRecoveryPolicy.cycleLayout(layouts, enabledEntries: [dvorakEntry]) == layouts[2].id)
    assert(SourceRecoveryPolicy.cycleLayout([layouts[0]], enabledEntries: [abcEntry]) == nil)
    assert(SourceRecoveryPolicy.needsRegistration(registeredIDs: [], appIsSingleSource: true))
    assert(SourceRecoveryPolicy.needsRegistration(registeredIDs: [bundle, hans], appIsSingleSource: true))
    assert(!SourceRecoveryPolicy.needsRegistration(registeredIDs: [bundle, hans, hant], appIsSingleSource: false))
    assert(SourceRecoveryPolicy.canonicalSource(hant) == bundle)
    assert(SourceRecoveryPolicy.canonicalSource(bundle) == bundle)
    assert(SourceRecoveryPolicy.canonicalSource(abc) == nil)
    assert(SourceRecoveryPolicy.canonicalSource(nil) == nil)
    let state = SourceRecoveryState(token: "test", generation: "2:123", version: "2", modes: [bundle],
                                     currentSource: bundle, phase: "pending", detail: "")
    assert(SourceRecoveryPolicy.ready(installerRunning: false, receipt: "2", state: state, generation: "2:123", modes: [bundle]))
    for (running, receipt, generation, modes) in [(true,"2","2:123",[bundle]), (false,"1","2:123",[bundle]), (false,"2","2:456",[bundle]), (false,"2","2:123",[hans])] {
      assert(!SourceRecoveryPolicy.ready(installerRunning: running, receipt: receipt, state: state, generation: generation, modes: modes))
    }
    // A legacy Hans/Hant selection maps to the single source; other apps never
    // move to Squirrel.
    assert(SourceRecoveryPolicy.restorableSource(current: bundle, modes: [bundle]) == bundle)
    assert(SourceRecoveryPolicy.restorableSource(current: hans, modes: [bundle]) == bundle)
    assert(SourceRecoveryPolicy.restorableSource(current: hant, modes: [bundle]) == bundle)
    assert(SourceRecoveryPolicy.restorableSource(current: abc, modes: [bundle]) == nil)
    assert(SourceRecoveryPolicy.restorableSource(current: nil, modes: [bundle]) == nil)
    // Old state files written by the previous helper have no currentSource.
    let legacy = #"{"token":"t","generation":"g","version":"v","modes":[],"phase":"completed","detail":""}"#
    let legacyState = try JSONDecoder().decode(SourceRecoveryState.self, from: Data(legacy.utf8))
    assert(legacyState.currentSource == nil)
    // Legacy mode records are removed; the parent and unrelated apps remain.
    let migrated = SourceRecoveryPolicy.migrateSingleSource([
      parent,
      mode,
      ["Bundle ID": "com.bytedance.inputmethod.doubaoime", "InputSourceKind": "Keyboard Input Method"],
    ])
    assert(migrated?.count == 2)
    assert(migrated?.contains { $0["Bundle ID"] == bundle && $0["InputSourceKind"] == "Keyboard Input Method" } == true)
    assert(migrated?.contains { $0["Input Mode"] == hans } == false)
    assert(SourceRecoveryPolicy.migrateSingleSource([parent]) == nil)
    for wanted in [[bundle], [hans], [hant], [hans, hant]] {
      let backend = Backend(wanted)
      let selected = try restoreSourceParent(backend, modes: wanted, currentSource: wanted[0])
      if wanted == [bundle] {
        assert(selected)
        assert(backend.enabled && backend.modes == wanted && backend.current == bundle)
        assert(backend.calls == ["validate","enable","restore","select"])
      } else {
        // Canonicalizing a legacy mode only restores when the parent is part of
        // the enabled set; otherwise source records are still restored.
        assert(!selected)
        assert(backend.enabled && backend.modes == wanted && backend.current == nil)
        assert(backend.calls == ["validate","enable","restore"])
      }
      assert(!backend.calls.contains("disable"))
      for source in [abc, nil] as [String?] {
        let other = Backend(wanted)
        let otherSelected = try restoreSourceParent(other, modes: wanted, currentSource: source)
        assert(!otherSelected)
        assert(other.enabled && other.modes == wanted && other.current == nil)
        assert(other.calls == ["validate","enable","restore"])
      }
      for failure in ["enable","restore"] {
        let broken = Backend(wanted, fail: failure)
        do { _ = try restoreSourceParent(broken, modes: wanted, currentSource: wanted[0]); assertionFailure("expected error") } catch ExpectedFailure.injected { }
        assert(broken.enabled && broken.modes == wanted, "rollback must preserve the enabled parent and mode choice")
      }
      let selectFailure = Backend(wanted, fail: "select")
      let selectFailureRestored = try restoreSourceParent(selectFailure, modes: wanted, currentSource: wanted[0])
      assert(!selectFailureRestored)
      assert(selectFailure.enabled && selectFailure.modes == wanted)
      let invalid = Backend(wanted, fail: "validate")
      do { _ = try restoreSourceParent(invalid, modes: wanted, currentSource: wanted[0]); assertionFailure("expected error") } catch ExpectedFailure.injected { }
      assert(invalid.calls == ["validate"] && invalid.enabled && invalid.modes == wanted)
    }
    print("PASS: single-source migration, configured-only layout refresh, and same-source restoration")
  }
}
