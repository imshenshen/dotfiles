import Foundation

@main struct Tests {
  static func source(_ id: String, kind: String, enabled: Bool = true, selected: Bool = false,
                     selectable: Bool = true, name: String = "") -> CleanupSnapshot {
    CleanupSnapshot(id: id, bundleID: id, kind: kind, name: name, enabled: enabled,
                    selected: selected, selectable: selectable)
  }
  static func main() throws {
    let squirrelParent = source(CleanupPolicy.squirrelParent, kind: "TISTypeKeyboardInputMethodModeEnabled",
                                selected: false, selectable: false, name: "鼠须管")
    let squirrelHans = source(CleanupPolicy.squirrelBundle + ".Hans", kind: "TISTypeKeyboardInputMode",
                              selected: true, name: "鼠须管")
    let squirrelHant = source(CleanupPolicy.squirrelBundle + ".Hant", kind: "TISTypeKeyboardInputMode",
                              enabled: false, name: "鼠须管")
    let abc = source("com.apple.keylayout.ABC", kind: "TISTypeKeyboardLayout", name: "ABC")
    let us = source("com.apple.keylayout.US", kind: "TISTypeKeyboardLayout", name: "U.S.")
    let scim = source("com.apple.inputmethod.SCIM.ITABC", kind: "TISTypeKeyboardInputMode", name: "简体中文")
    let doubaoMode = source("com.bytedance.inputmethod.doubaoime.pinyin", kind: "TISTypeKeyboardInputMode", name: "豆包")
    let doubaoParent = source("com.bytedance.inputmethod.doubaoime", kind: "TISTypeKeyboardInputMethodModeEnabled",
                              selectable: false, name: "豆包")
    let palette = source("com.apple.CharacterPaletteIM", kind: "TISTypeCharacterPalette", name: "字符检视器")
    let sources = [squirrelParent, squirrelHans, squirrelHant, abc, us, scim, doubaoMode, doubaoParent, palette]

    assert(CleanupPolicy.isKeyboard(abc) && CleanupPolicy.isKeyboard(squirrelHans) && !CleanupPolicy.isKeyboard(palette))
    assert(CleanupPolicy.isSquirrel(squirrelParent) && CleanupPolicy.isSquirrel(squirrelHans))
    let userEnabled = Set(sources.map { $0.id })
    // Default cleanup keeps ABC and removes U.S.; without ABC it removes nothing.
    let usOnly = CleanupPolicy.targets(sources, userEnabled: userEnabled, allNonRime: false)
    assert(usOnly.map { $0.id } == ["com.apple.keylayout.US"])
    assert(CleanupPolicy.targets(sources.filter { $0.id != abc.id }, userEnabled: userEnabled, allNonRime: false).isEmpty)
    let all = CleanupPolicy.targets(sources, userEnabled: userEnabled, allNonRime: true)
    assert(Set(all.map { $0.id }) == Set([
      "com.apple.keylayout.ABC",
      "com.apple.keylayout.US",
      "com.apple.inputmethod.SCIM.ITABC",
      "com.bytedance.inputmethod.doubaoime.pinyin",
      "com.bytedance.inputmethod.doubaoime",
    ]))
    // Ainu/Kotoeri-style sources are TIS-enabled but not in the user's list.
    let hidden = source("com.apple.inputmethod.AinuIM.Ainu", kind: "TISTypeKeyboardInputMode", name: "Ainu")
    assert(CleanupPolicy.targets(sources + [hidden], userEnabled: userEnabled, allNonRime: true)
      .allSatisfy { $0.id != hidden.id })
    // Input modes must be disabled before their parent method.
    let order = CleanupPolicy.removalOrder(all).map { $0.id }
    assert(order.firstIndex(of: "com.bytedance.inputmethod.doubaoime.pinyin")! <
           order.firstIndex(of: "com.bytedance.inputmethod.doubaoime")!)
    assert(CleanupPolicy.preferredSquirrelMode(sources) == CleanupPolicy.squirrelBundle + ".Hans")
    assert(CleanupPolicy.canClean(sources, targets: all))
    // The single-source app exposes the parent itself as the selectable source.
    let singleParent = source(CleanupPolicy.squirrelParent, kind: "TISTypeKeyboardInputMethodWithoutModes",
                              selectable: true, name: "鼠须管")
    assert(CleanupPolicy.isKeyboard(singleParent))
    // The single source must be recorded the way HIToolbox records mode-less
    // input methods, never as a fake "Input Mode" equal to the bundle ID.
    assert(CleanupPolicy.selectionRecord(for: CleanupPolicy.squirrelParent) ==
           ["Bundle ID": CleanupPolicy.squirrelBundle, "InputSourceKind": "Keyboard Input Method"])
    assert(CleanupPolicy.selectionRecord(for: CleanupPolicy.squirrelBundle + ".Hans") ==
           ["Bundle ID": CleanupPolicy.squirrelBundle, "Input Mode": CleanupPolicy.squirrelBundle + ".Hans",
            "InputSourceKind": "Input Mode"])
    let singleSources = [singleParent, abc, scim, doubaoMode, doubaoParent, palette]
    let singleUserEnabled = Set(singleSources.map { $0.id })
    let singleAll = CleanupPolicy.targets(singleSources, userEnabled: singleUserEnabled, allNonRime: true)
    assert(CleanupPolicy.isSquirrel(singleParent))
    assert(CleanupPolicy.preferredSquirrelMode(singleSources) == CleanupPolicy.squirrelParent)
    assert(CleanupPolicy.canClean(singleSources, targets: singleAll))
    assert(singleAll.allSatisfy { $0.id != CleanupPolicy.squirrelParent })
    var singleDisabled = singleSources
    singleDisabled[singleDisabled.firstIndex { $0.id == CleanupPolicy.squirrelParent }!].enabled = false
    assert(!CleanupPolicy.canClean(singleDisabled, targets: singleAll))
    var disabledParent = sources
    disabledParent[disabledParent.firstIndex { $0.id == CleanupPolicy.squirrelParent }!].enabled = false
    assert(!CleanupPolicy.canClean(disabledParent, targets: all))
    let noModes = sources.filter { !CleanupPolicy.squirrelModes.contains($0.id) }
    assert(!CleanupPolicy.canClean(noModes, targets: all))
    // A recorded backup remains decodable.
    let backup = CleanupBackup(createdAt: "now", sources: sources)
    let decoded = try JSONDecoder().decode(CleanupBackup.self, from: JSONEncoder().encode(backup))
    assert(decoded.sources.count == sources.count)
    print("PASS: cleanup targets, ordering, Squirrel safety gate, and backup round-trip")
  }
}
