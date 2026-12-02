import AppKit
import InputMethodKit
import Carbon
import OSLog

private let keyboardSpacingLogger = Logger(subsystem: "im.rime.inputmethod.Squirrel", category: "KeyboardSpacing")

// Opt-in, expiring metadata trace. Never log event characters or document text.
@MainActor enum KeyboardSpacingDiagnostics {
  private static let defaults = UserDefaults(suiteName: "im.rime.inputmethod.Squirrel.Voice")!
  private static var lastDeadline = 0.0
  private static var count = 0
  static func kind(_ character: Character?) -> String {
    guard let character else { return "none" }
    if character.isWhitespace { return "space" }
    if VoiceTextFormatter.han(character) { return "han" }
    if VoiceTextFormatter.latin(character) { return "latin" }
    return "other"
  }
  static func record(_ phase: String, client: IMKTextInput, input: String,
                     eligible: Bool, before: String = "", after: String = "", output: String? = nil, readAttempts: Int = 0) {
    let deadline = defaults.double(forKey: "keyboardSpacingDiagnosticsUntil")
    let now = Date().timeIntervalSince1970
    guard deadline > now, deadline <= now + 600 else { return }
    let clientMatches = client.bundleIdentifier() == "com.googlecode.iterm2"
    let frontMatches = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.googlecode.iterm2"
    guard clientMatches || frontMatches else { return }
    if deadline != lastDeadline { lastDeadline = deadline; count = 0 }
    guard count < 240 else { return }; count += 1
    let selected = client.selectedRange(), marked = client.markedRange()
    let inputKind = kind(input.first), beforeKind = kind(before.last), afterKind = kind(after.first)
    let leading = output?.hasPrefix(" ") == true && !input.hasPrefix(" ")
    keyboardSpacingLogger.notice("Spacing trace: phase=\(phase, privacy: .public), clientIterm=\(clientMatches), frontIterm=\(frontMatches), eligible=\(eligible), setting=\(VoiceSettings.mixedSpacing), secure=\(IsSecureEventInputEnabled()), selected=\(selected.location):\(selected.length), marked=\(marked.location):\(marked.length), inputKind=\(inputKind, privacy: .public), beforeKind=\(beforeKind, privacy: .public), afterKind=\(afterKind, privacy: .public), beforeUTF16=\(before.utf16.count), afterUTF16=\(after.utf16.count), changed=\(output != nil && output != input), addedLeading=\(leading), readAttempts=\(readAttempts)")
  }
}

@MainActor private func keyboardLeadingContext(_ location: Int, client: IMKTextInput) -> String {
  let terminal = client.bundleIdentifier() == "com.googlecode.iterm2"
  var attempts = 0
  let text = KeyboardSpacingContext.before(location, terminal: terminal) { range in
    attempts += 1
    return client.attributedSubstring(from: range)?.string
  }
  if terminal && (attempts > 1 || text.isEmpty && location > 0 && location != NSNotFound) {
    KeyboardSpacingDiagnostics.record("context-read", client:client, input:"", eligible:true, before:text, readAttempts:attempts)
  }
  return text
}

@MainActor final class VoiceDictionaryStore {
  static let shared = VoiceDictionaryStore()
  private let directory: URL
  private(set) var entries: [VoiceDictionaryEntry] = []
  private var original = Data()
  private var originalMetadata = Data()
  private var preserved: [String] = []
  private var suppressed: [VoiceDictionaryEntry] = []
  var excludedDoubaoIDs: Set<String> { Set(suppressed.compactMap(\.doubaoImportID)) }
  private var stamp: Date?
  init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Rime")) { self.directory = directory }
  private var phraseFile: URL { directory.appendingPathComponent("custom_phrase.txt").resolvingSymlinksInPath() }
  private var metadataFile: URL { directory.appendingPathComponent("mixed_user_dictionary.json") }
  func load(force: Bool = false) {
    let date = try? phraseFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    if !force, stamp == date, !entries.isEmpty { return }
    stamp = date; original = (try? Data(contentsOf: phraseFile)) ?? Data()
    originalMetadata = (try? Data(contentsOf: metadataFile)) ?? Data()
    let metadata = (try? JSONDecoder().decode([VoiceDictionaryEntry].self, from: originalMetadata)) ?? []
    var savedByKey: [String: VoiceDictionaryEntry] = [:]
    for entry in metadata where entry.doubaoSuppressed != true {
      let key = entry.code + "\t" + entry.output
      if savedByKey[key] == nil { savedByKey[key] = entry }
    }
    entries = []; preserved = []
    for line in (String(data: original, encoding: .utf8) ?? "").components(separatedBy: .newlines) {
      if line.isEmpty || line.hasPrefix("#") { preserved.append(line); continue }
      var columns = line.components(separatedBy: "\t")
      if columns.count < 2 { columns = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) }
      guard columns.count >= 2 else { preserved.append(line); continue }
      let output = columns[0], code = columns[1]
      let saved = savedByKey[code + "\t" + output]
      entries.append(.init(output: output, code: code, weight: columns.count > 2 ? columns[2] : "", spoken: saved?.spoken ?? "", doubaoHotword: saved?.doubaoHotword, doubaoImportID: saved?.doubaoImportID))
    }
    entries += metadata.filter { $0.code.isEmpty && $0.doubaoSuppressed != true }
    let active = Set(entries.compactMap(\.doubaoImportID))
    suppressed = metadata.filter { $0.doubaoImportID != nil && ($0.doubaoSuppressed == true || !active.contains($0.doubaoImportID!)) }
  }
  func save(_ values: [VoiceDictionaryEntry]) throws {
    guard ((try? Data(contentsOf: phraseFile)) ?? Data()) == original,
          ((try? Data(contentsOf: metadataFile)) ?? Data()) == originalMetadata else { throw Failure.changed }
    guard Set(values.filter { $0.doubaoHotword == true }.map(\.output)).count <= 5000 else { throw Failure.hotwordLimit }
    var seen = Set<String>()
    for entry in values {
      guard !entry.output.isEmpty, !entry.output.contains(where: { "\t\n\r".contains($0) }),
            !entry.spoken.contains(where: { "\t\n\r".contains($0) }),
            entry.code.isEmpty || entry.code.range(of: "^[a-z][a-z0-9']*( [a-z0-9']+)*$", options: .regularExpression) != nil,
            entry.weight.isEmpty || (Int(entry.weight).map { $0 >= 0 } ?? false) else { throw Failure.invalid }
      guard seen.insert(entry.code + "\t" + entry.output).inserted else { throw Failure.duplicate }
    }
    let body = preserved.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n\n" + values.filter { !$0.code.isEmpty }.map {
      $0.output + "\t" + $0.code + ($0.weight.isEmpty ? "" : "\t" + $0.weight)
    }.joined(separator: "\n") + "\n"
    let active = Set(values.compactMap(\.doubaoImportID))
    var exclusions = suppressed
    var excluded = Set(exclusions.compactMap(\.doubaoImportID))
    for var entry in entries where entry.doubaoImportID != nil && !active.contains(entry.doubaoImportID!) {
      if excluded.insert(entry.doubaoImportID!).inserted { entry.doubaoSuppressed = true; exclusions.append(entry) }
    }
    exclusions.removeAll { active.contains($0.doubaoImportID ?? "") }
    // Remember only source hashes for removed imports, not deleted plaintext.
    exclusions = exclusions.compactMap { entry in
      guard let id = entry.doubaoImportID else { return nil }
      return VoiceDictionaryEntry(output: "", code: "", weight: "", spoken: "", doubaoHotword: false, doubaoImportID: id, doubaoSuppressed: true)
    }
    let data = Data(body.utf8), metadata = try JSONEncoder().encode(values + exclusions)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if !original.isEmpty { try original.write(to: phraseFile.appendingPathExtension("backup-\(Int(Date().timeIntervalSince1970))"), options: .atomic) }
    try metadata.write(to: metadataFile, options: .atomic)
    do { try data.write(to: phraseFile, options: .atomic) }
    catch {
      try? originalMetadata.write(to: metadataFile, options: .atomic); throw error
    }
    original = data; originalMetadata = metadata; entries = values; suppressed = exclusions; stamp = nil
  }
  var selectedHotwords: [String] {
    load(force: true); var seen = Set<String>()
    return Array(entries.filter { $0.doubaoHotword == true && !$0.output.isEmpty }
      .map(\.output).filter { seen.insert($0).inserted }.prefix(5000))
  }
  var formatter: VoiceTextFormatter {
    load(); return VoiceTextFormatter(spaces: VoiceSettings.mixedSpacing, entries: entries)
  }
  enum Failure: LocalizedError {
    case changed, invalid, duplicate, hotwordLimit
    var errorDescription: String? {
      switch self {
      case .hotwordLimit: return "最多勾选 5000 个不同的豆包热词，请减少勾选。"
      case .changed: return "词典已被其他程序修改，请关闭页面重新打开后编辑。"
      case .invalid: return "输出不能为空，不能含换行或 Tab；编码使用小写字母、数字和单引号，权重为非负整数。"
      case .duplicate: return "同一输出和编码重复，请合并后保存。"
      }
    }
  }
}

extension RimeVoiceUI {
  @MainActor public static func formatCommittedText(_ text: String, client: IMKTextInput) -> String {
    formatKeyboardCommit(text, client: client).text
  }
}

// Fast typing can leave a new composition's marked range behind the real
// caret. The replacement range is still the marked range, but the surrounding
// text for spacing must be read at the caret, otherwise the previous word can
// be mistaken for the text before the mark and a spurious space is inserted.
@MainActor private func commitContextLocation(marked: NSRange, selected: NSRange, terminal: Bool) -> Int {
    if terminal, marked.location != NSNotFound, marked.length > 0,
       selected.location != NSNotFound, selected.length == 0,
       selected.location > NSMaxRange(marked) {
        return selected.location
    }
    return marked.location != NSNotFound && marked.length > 0 ? marked.location : selected.location
}

@MainActor private func formatKeyboardCommit(_ text: String, client: IMKTextInput,
  formatter: VoiceTextFormatter? = nil, context: ((Int, String) -> String)? = nil) -> (text: String, anchor: Int) {
    let marked = client.markedRange(), selected = client.selectedRange()
    let range = marked.location != NSNotFound && marked.length > 0 ? marked : selected
    let terminal = client.bundleIdentifier() == "com.googlecode.iterm2"
    let staleMarked = terminal && marked.location != NSNotFound && marked.length > 0 &&
      selected.location != NSNotFound && selected.length == 0 && selected.location > NSMaxRange(marked)
    let contextLocation = commitContextLocation(marked: marked, selected: selected, terminal: terminal)
    var before = "", after = ""; var previousAtStart = false
    if contextLocation != NSNotFound {
      if contextLocation > 0 {
        let length = min(32, contextLocation)
        previousAtStart = length == contextLocation
        before = keyboardLeadingContext(contextLocation, client: client)
      }
      let afterLocation = staleMarked ? selected.location : NSMaxRange(range)
      after = client.attributedSubstring(from: NSRange(location: afterLocation, length: 2))?.string ?? ""
    }
    if let context { before = context(contextLocation, before) }
    // iTerm can return stale screen cells to the right of a fast commit. A
    // trailing gap is never safe to infer from that buffer: the next direct
    // key adds its own leading gap only after a real host read.
    let following = terminal ? "" : after
    let output = (formatter ?? VoiceDictionaryStore.shared.formatter).format(text, previous: before, following: following, previousAtStart: previousAtStart)
    KeyboardSpacingDiagnostics.record("commit", client:client, input:text, eligible:true, before:before, after:after, output:output)
    return (output, contextLocation)
}

@MainActor final class VoiceDictionaryPreferences: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
  static let shared = VoiceDictionaryPreferences()
  private var window: NSWindow?
  private let table = NSTableView()
  private let message = NSTextField(labelWithString: "")
  private var rows: [VoiceDictionaryEntry] = []
  var isVisible: Bool { window?.isVisible == true }
  func show() {
    if window == nil { create() }
    NotificationCenter.default.post(name: .init("SquirrelDictionaryEditingChanged"), object: true)
    VoiceDictionaryStore.shared.load(force: true); rows = VoiceDictionaryStore.shared.entries; table.reloadData()
    message.stringValue = "Tab 向右，别名栏继续 Tab 新增下一条。仅勾选的词随下次豆包录音发送；不上传编码、权重和别名。"
    window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
  }
  private func create() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 480), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "用户词典 · 五笔、拼音与语音"; window.isReleasedWhenClosed = false; window.delegate = self
    window.center(); self.window = window
    let root = window.contentView!
    let scroll = NSScrollView(frame: NSRect(x: 20, y: 100, width: 820, height: 350))
    scroll.autoresizingMask = [.width, .height]; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
    for (id, title, width) in [("output", "固定输出（格式原样保留）", 245.0), ("code", "输入编码", 150.0), ("weight", "权重", 60.0), ("spoken", "语音识别别名（可选）", 235.0)] {
      let column = NSTableColumn(identifier: .init(id)); column.title = title; column.width = width; column.isEditable = true; table.addTableColumn(column)
    }
    let hotword = NSTableColumn(identifier: .init("hotword")); hotword.title = "语音热词"; hotword.width = 90
    let checkbox = NSButtonCell(); checkbox.setButtonType(.switch); checkbox.title = ""; hotword.dataCell = checkbox
    hotword.isEditable = true; table.addTableColumn(hotword)
    table.dataSource = self; table.delegate = self; table.rowHeight = 28; table.usesAlternatingRowBackgroundColors = true
    scroll.documentView = table; root.addSubview(scroll)
    message.frame = NSRect(x: 20, y: 53, width: 820, height: 36); message.autoresizingMask = [.width]
    message.font = .systemFont(ofSize: 11); message.maximumNumberOfLines = 2; root.addSubview(message)
    for (title, action, x) in [("添加", #selector(add), 20.0), ("删除所选", #selector(remove), 115.0), ("从豆包合并…", #selector(importDoubao), 255.0), ("推送到豆包…", #selector(pushDoubao), 410.0), ("云历史…", #selector(openCloudHistory), 560.0), ("保存并部署", #selector(save), 700.0)] {
      let button = NSButton(title: title, target: self, action: action); button.bezelStyle = .rounded
      button.frame = NSRect(x: x, y: 14, width: x == 20 ? 90 : x == 115 ? 120 : x == 560 ? 120 : 140, height: 32); if x == 700 { button.autoresizingMask = [.minXMargin] }; root.addSubview(button)
    }
  }
  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
  func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
    switch tableColumn?.identifier.rawValue {
    case "output": return rows[row].output; case "code": return rows[row].code
    case "weight": return rows[row].weight; case "hotword": return rows[row].doubaoHotword == true
    default: return rows[row].spoken
    }
  }
  func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, row: Int) {
    let value = object as? String ?? ""
    switch tableColumn?.identifier.rawValue {
    case "output": rows[row].output = value; case "code": rows[row].code = value
    case "weight": rows[row].weight = value; case "hotword": rows[row].doubaoHotword = (object as? NSNumber)?.boolValue ?? false
    default: rows[row].spoken = value
    }
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    let backward = commandSelector == #selector(NSResponder.insertBacktab(_:))
    guard backward || commandSelector == #selector(NSResponder.insertTab(_:)),
          table.editedRow >= 0, table.editedColumn >= 0 else { return false }
    let row = table.editedRow, column = table.editedColumn
    guard window?.makeFirstResponder(nil) == true else { return true }
    var nextRow = row, nextColumn = column + (backward ? -1 : 1)
    if nextColumn < 0 { nextRow = max(0, row-1); nextColumn = row > 0 ? 3 : 0 }
    if nextColumn > 3 {
      nextRow += 1; nextColumn = 0
      if nextRow == rows.count {
        if rows[row].output.isEmpty { nextRow = row }
        else { rows.append(.init(output: "", code: "", weight: "", spoken: "")); table.reloadData() }
      }
    }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.table.selectRowIndexes(IndexSet(integer: nextRow), byExtendingSelection: false)
      self.table.scrollRowToVisible(nextRow)
      self.table.editColumn(nextColumn, row: nextRow, with: nil, select: true)
    }
    return true
  }
  @objc private func importDoubao() {
    guard let window, window.makeFirstResponder(nil) else { return }
    let active = Set(rows.compactMap(\.doubaoImportID))
    let removed = Set(VoiceDictionaryStore.shared.entries.compactMap(\.doubaoImportID)).subtracting(active)
    DoubaoDictionaryImport.shared.show(parent: window, local: rows, excluded: VoiceDictionaryStore.shared.excludedDoubaoIDs.union(removed)) { [weak self] additions in
      guard let self else { return }
      self.rows += additions; self.table.reloadData()
      self.message.stringValue = "已加入 \(additions.count) 条待保存词；点击“保存并部署”生效。豆包原词库未更改。"
    }
  }
  @objc private func pushDoubao() {
    guard let window, window.makeFirstResponder(nil) else { return }
    guard !DoubaoPushPlan.candidates(from: rows).isEmpty else {
      message.stringValue = "没有可推送的自定义短语（需要包含汉字并填写拼音编码）。"
      return
    }
    DoubaoDictionaryPush.shared.show(parent: window, entries: rows) { [weak self] result in
      self?.message.stringValue = result
    }
  }
  @objc private func openCloudHistory() {
    // Keep this file testable without the cloud-history UI target.
    NotificationCenter.default.post(name: .init("SquirrelOpenCloudHistory"), object: nil)
  }

  @objc private func add() {
    rows.append(.init(output: "", code: "", weight: "", spoken: "")); table.reloadData()
    table.selectRowIndexes(IndexSet(integer: rows.count-1), byExtendingSelection: false); table.editColumn(0, row: rows.count-1, with: nil, select: true)
  }
  @objc private func remove() {
    window?.makeFirstResponder(nil)
    for index in table.selectedRowIndexes.reversed() { rows.remove(at: index) }; table.reloadData()
  }
  @objc private func save() {
    guard window?.makeFirstResponder(nil) == true else { return }
    do {
      try VoiceDictionaryStore.shared.save(rows.filter { !$0.output.isEmpty || !$0.code.isEmpty || !$0.weight.isEmpty || !$0.spoken.isEmpty })
      DistributedNotificationCenter.default().postNotificationName(.init("SquirrelReloadNotification"), object: nil, userInfo: nil, deliverImmediately: true)
      NotificationCenter.default.post(name: .init("SquirrelDictionaryDidChange"), object: nil)
      message.stringValue = "已保存；五笔、拼音重新部署后生效。语音词条在下次录音生效。"
    } catch { message.stringValue = error.localizedDescription }
  }
  func windowWillClose(_ notification: Notification) {
    NotificationCenter.default.post(name: .init("SquirrelDictionaryEditingChanged"), object: false)
  }
}

// One instance per input controller: spacing ownership must not cross clients.
@MainActor public final class RimeDirectTextInput {
  private var spacing = DirectTextSpacing()
  private var terminalContext = TerminalCommittedContext()
  private var pendingCommit: (text: String, projected: Int, selected: Int)?
  private weak var boundClient: AnyObject?
  var formatter: () -> VoiceTextFormatter = { VoiceDictionaryStore.shared.formatter }
  public init() {}
  // Shift/CapsLock uppercase keys are inserted by the client when Rime does
  // not handle them. Treat them as direct text so the same leading-gap rule
  // applies in Chinese mode; Command/Option/Control combinations stay out.
  public nonisolated static func isUppercaseDirect(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown,
          event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.capsLock),
          event.modifierFlags.isSubset(of: [.shift, .capsLock]),
          let text = event.characters, text.count == 1,
          let character = text.first, character.isUppercase,
          VoiceTextFormatter.latin(character) else { return false }
    return true
  }
  public func reset() { spacing.reset(); terminalContext.reset(); pendingCommit = nil; boundClient = nil }
  private func bind(_ client: IMKTextInput) {
    let object = client as AnyObject
    if boundClient !== object { reset(); boundClient = object }
  }
  // Called before Rime handles the event. Space and Return/Enter can commit
  // the current composition; outside composition they end continuity.
  public func beginEvent(_ event: NSEvent, composing: Bool) {
    if event.type == .flagsChanged { return }
    let forbidden = !event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty
    guard event.type == .keyDown, !forbidden, let text = event.characters, text.count == 1,
          let character = text.first,
          VoiceTextFormatter.latin(character) || composing &&
            (character == " " || character == "'" || event.keyCode == 36 || event.keyCode == 76) else { reset(); return }
  }
  private func leading(_ location: Int, host: String, client: IMKTextInput) -> String {
    guard client.bundleIdentifier() == "com.googlecode.iterm2", VoiceSettings.mixedSpacing,
          !IsSecureEventInputEnabled() else { terminalContext.reset(); return host }
    let context = terminalContext.before(location, host: host)
    if context != host { KeyboardSpacingDiagnostics.record("owned-prefix", client:client, input:"", eligible:true, before:context) }
    return context
  }
  public func formatCommittedText(_ text: String, client: IMKTextInput) -> String {
    bind(client)
    // A Return/Enter commit can follow a composing run without any eligible
    // direct key. Reconcile the previous commit at this commit's range before
    // reading the leading context, otherwise iTerm's stale post-insert caret
    // discards the previous tail and the raw English commit loses its space.
    let marked = client.markedRange(), selected = client.selectedRange()
    let terminal = client.bundleIdentifier() == "com.googlecode.iterm2"
    let location = commitContextLocation(marked: marked, selected: selected, terminal: terminal)
    if location != NSNotFound { reconcilePendingCommit(client: client, location: location) }
    let result = formatKeyboardCommit(text, client: client, formatter:formatter()) { [self] location, host in
      leading(location, host:host, client:client)
    }
    if client.bundleIdentifier() == "com.googlecode.iterm2", VoiceSettings.mixedSpacing, !IsSecureEventInputEnabled() {
      terminalContext.sent(result.text, at:result.anchor)
    } else { terminalContext.reset() }
    return result.text
  }
  // Called after the host inserted a Rime commit. The immediate selection may
  // still be the pre-insert caret, and the width projection can be off by a
  // cell. Keep both candidates; the first direct key reconciles against the
  // caret the host reports by then.
  public func didCommit(_ text: String, client: IMKTextInput) {
    bind(client)
    guard client.bundleIdentifier() == "com.googlecode.iterm2", VoiceSettings.mixedSpacing,
          !IsSecureEventInputEnabled() else { terminalContext.reset(); pendingCommit = nil; return }
    let projected = terminalContext.projectedCaret
    let selected = client.selectedRange().location
    terminalContext.committed(text, at: selected)
    if let projected, selected != NSNotFound, !text.isEmpty, terminalContext.projectedCaret != nil {
      pendingCommit = (text, projected, selected)
    } else { pendingCommit = nil }
    KeyboardSpacingDiagnostics.record("commit-caret", client:client, input:"", eligible:true)
  }
  private func reconcilePendingCommit(client: IMKTextInput, location: Int) {
    guard let pending = pendingCommit else { return }
    pendingCommit = nil
    guard client.bundleIdentifier() == "com.googlecode.iterm2", VoiceSettings.mixedSpacing,
          !IsSecureEventInputEnabled() else { terminalContext.reset(); return }
    // The host may still report the pre-insert caret, or the actual caret may
    // round to either side of the width projection. Anything farther away is a
    // real move and must not inherit the committed tail.
    guard location == pending.selected || abs(location - pending.projected) <= 2 else {
      terminalContext.reset()
      return
    }
    terminalContext.committed(pending.text, at: location)
    KeyboardSpacingDiagnostics.record("pending-commit", client:client, input:pending.text, eligible:true)
  }
  public func handle(_ event: NSEvent, client: IMKTextInput, enabled: Bool) -> Bool {
    bind(client)
    // Shift changes alone do not interrupt a word (e.g. camelCase).
    if event.type == .flagsChanged { return false }
    if event.type == .keyDown {
      KeyboardSpacingDiagnostics.record("direct-entry", client:client, input:event.characters ?? "", eligible:enabled)
    }
    guard enabled, VoiceSettings.mixedSpacing, !IsSecureEventInputEnabled(), event.type == .keyDown,
          event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty,
          let text = event.characters,
          client.markedRange().location == NSNotFound || client.markedRange().length == 0 else {
      spacing.reset()
      if !VoiceSettings.mixedSpacing || IsSecureEventInputEnabled() { terminalContext.reset() }
      return false
    }
    let selected = client.selectedRange()
    guard selected.location != NSNotFound, selected.length == 0 else { reset(); return false }
    reconcilePendingCommit(client: client, location: selected.location)
    let rawBefore = keyboardLeadingContext(selected.location, client:client)
    let before = leading(selected.location, host:rawBefore, client:client)
    let after = client.attributedSubstring(from: NSRange(location: selected.location, length: 2))?.string ?? ""
    var insertion = spacing.insertion(text, at: selected, previous: before, following: after,
                                     formatter: formatter())
    // The owned tail can add a prefix to new input, but must never substitute
    // for an actual host read when moving/removing a previously created gap.
    if before != rawBefore, let plan = insertion, plan.range.length > 0 {
      insertion = nil; spacing.reset()
    }
    KeyboardSpacingDiagnostics.record("direct-plan", client:client, input:text, eligible:enabled,
      before:before, after:after, output:insertion?.text)
    if client.bundleIdentifier() == "com.googlecode.iterm2" {
      terminalContext.sent(insertion?.text ?? text, at:insertion?.range.location ?? selected.location)
    }
    guard let insertion else { return false }
    let replacement = insertion.range.length == 0 ? NSRange(location: NSNotFound, length: 0) : insertion.range
    client.insertText(insertion.text, replacementRange: replacement)
    return true
  }
}
