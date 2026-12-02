import AppKit

@MainActor
final class CloudHistoryWindowController: NSObject, NSTableViewDataSource,
                                         NSTableViewDelegate, NSWindowDelegate {
  static let shared = CloudHistoryWindowController()

  private let store = CloudHistoryStore()
  private let table = NSTableView()
  private let message = NSTextField(wrappingLabelWithString: "")
  private var window: NSWindow?
  private var rows: [CloudHistoryEntry] = []
  private var dirty = false

  func show() {
    if window == nil { create() }
    do {
      try store.load()
      rows = store.entries
      dirty = false
      table.reloadData()
      message.stringValue = store.snapshotURL?.path ?? ""
    } catch {
      message.stringValue = error.localizedDescription
    }
    NotificationCenter.default.post(name: .init("SquirrelDictionaryEditingChanged"), object: true)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func create() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 500),
                          styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
    window.title = "云历史 · 自动学习词"
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.center()
    self.window = window

    let root = window.contentView!
    let scroll = NSScrollView(frame: NSRect(x: 20, y: 110, width: 800, height: 360))
    scroll.autoresizingMask = [.width, .height]
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    for (id, title, width) in [("text", "词", 300.0), ("code", "编码", 220.0),
                               ("commits", "学习次数", 100.0), ("state", "状态", 80.0)] {
      let column = NSTableColumn(identifier: .init(id))
      column.title = title
      column.width = width
      column.isEditable = id == "commits"
      table.addTableColumn(column)
    }
    table.dataSource = self
    table.delegate = self
    table.rowHeight = 26
    table.allowsMultipleSelection = true
    table.usesAlternatingRowBackgroundColors = true
    scroll.documentView = table
    root.addSubview(scroll)

    message.frame = NSRect(x: 20, y: 62, width: 800, height: 36)
    message.autoresizingMask = [.width]
    message.font = .systemFont(ofSize: 11)
    message.maximumNumberOfLines = 2
    root.addSubview(message)

    let note = NSTextField(wrappingLabelWithString:
      "可按住 Command/Shift 多选，或点“全选”；按钮作用于所有选中行。编辑“学习次数”后点“保存并应用”；删除写 c=-1。输入时选中候选按 Control+Shift+Up 也可直接加权。")
    note.frame = NSRect(x: 20, y: 36, width: 800, height: 20)
    note.font = .systemFont(ofSize: 11)
    note.textColor = .secondaryLabelColor
    root.addSubview(note)

    let buttons: [(String, Selector, CGFloat, CGFloat)] = [
      ("权重 +10", #selector(boost), 20, 100),
      ("批量设置…", #selector(setCommits), 130, 110),
      ("删除", #selector(remove), 250, 70),
      ("恢复", #selector(restore), 330, 70),
      ("全选", #selector(selectAllRows), 410, 70),
      ("保存并应用", #selector(saveAndApply), 490, 110),
      ("同步到其他 Mac", #selector(syncNow), 610, 130),
      ("刷新", #selector(refresh), 750, 70),
    ]
    for (title, action, x, width) in buttons {
      let button = NSButton(title: title, target: self, action: action)
      button.bezelStyle = .rounded
      button.frame = NSRect(x: x, y: 14, width: width, height: 32)
      if x >= 610 { button.autoresizingMask = [.minXMargin] }
      root.addSubview(button)
    }
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?,
                 row: Int) -> Any? {
    guard row < rows.count else { return nil }
    switch tableColumn?.identifier.rawValue {
    case "text": return rows[row].text
    case "code": return rows[row].code
    case "commits": return String(rows[row].commits)
    case "state":
      if store.blocked.contains(rows[row].text) { return "已屏蔽" }
      return rows[row].isDeleted ? "已删除" : "正常"
    default: return nil
    }
  }

  func tableView(_ tableView: NSTableView, setObjectValue object: Any?,
                 for tableColumn: NSTableColumn?, row: Int) {
    guard row < rows.count, tableColumn?.identifier.rawValue == "commits" else { return }
    let value = (object as? String).flatMap(Int.init) ?? (object as? NSNumber)?.intValue
    guard let value else { return }
    rows[row].commits = value
    dirty = true
    message.stringValue = "有未保存的修改；点“保存并应用”。"
    table.reloadData()
  }

  private var selectedRows: [Int] {
    Array(table.selectedRowIndexes).filter { $0 >= 0 && $0 < rows.count }
  }

  @discardableResult
  private func updateSelected(_ change: (inout CloudHistoryEntry) -> Void) -> Int {
    let selected = selectedRows
    guard !selected.isEmpty else {
      message.stringValue = "请先选择一行或多行（按住 Command/Shift 多选）。"
      return 0
    }
    for row in selected { change(&rows[row]) }
    dirty = true
    table.reloadData()
    table.selectRowIndexes(IndexSet(selected), byExtendingSelection: false)
    return selected.count
  }

  @objc private func boost() {
    let count = updateSelected { $0.commits = max(0, $0.commits) + 10 }
    guard count > 0 else { return }
    message.stringValue = "已提高 \(count) 条云历史各 10 次；点“保存并应用”。"
  }

  @objc private func remove() {
    let texts = selectedRows.map { rows[$0].text }
    let count = updateSelected { $0.commits = -1 }
    guard count > 0 else { return }
    store.block(texts)
    table.reloadData()
    message.stringValue = "已屏蔽 \(count) 条云历史；点“保存并应用”。"
  }

  @objc private func restore() {
    let texts = selectedRows.map { rows[$0].text }
    let count = updateSelected { $0.commits = max(1, abs($0.commits)) }
    guard count > 0 else { return }
    store.unblock(texts)
    table.reloadData()
    message.stringValue = "已取消屏蔽 \(count) 条云历史；点“保存并应用”。"
  }

  @objc private func selectAllRows() {
    table.selectAll(nil)
    message.stringValue = "已全选 \(selectedRows.count) 条云历史。"
  }

  @objc private func setCommits() {
    let selected = selectedRows
    guard !selected.isEmpty else {
      message.stringValue = "请先选择一行或多行（按住 Command/Shift 多选）。"
      return
    }
    let alert = NSAlert()
    alert.messageText = "批量设置学习次数"
    alert.informativeText = "把选中的 \(selected.count) 条云历史设为："
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    field.stringValue = String(rows[selected[0]].commits)
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.addButton(withTitle: "确定")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn, let value = Int(field.stringValue) else {
      return
    }
    for row in selected { rows[row].commits = value }
    let texts = selected.map { rows[$0].text }
    if value < 0 {
      store.block(texts)
    } else {
      store.unblock(texts.filter { store.blocked.contains($0) })
    }
    dirty = true
    table.reloadData()
    table.selectRowIndexes(IndexSet(selected), byExtendingSelection: false)
    message.stringValue = "已把 \(selected.count) 条设为 \(value) 次；点“保存并应用”。"
  }

  @objc private func saveAndApply() {
    guard window?.makeFirstResponder(nil) == true else { return }
    do {
      try store.save(rows)
      dirty = false
      message.stringValue = "屏蔽表已写入；正在应用学习库…"
      Task { @MainActor [weak self] in
        guard let self else { return }
        let ok = await RimeSyncService.shared.applyUserDBSnapshotsNow()
        if ok {
          if let error = self.reloadAfterApply() {
            self.message.stringValue = "屏蔽已生效，但刷新失败：\(error)"
          } else {
            self.message.stringValue = "屏蔽表已生效；需要跨机时点“同步到其他 Mac”。"
          }
        } else {
          _ = self.reloadAfterApply()
          self.message.stringValue = "屏蔽表已生效；学习库同步失败，稍后会自动重试。"
        }
        NotificationCenter.default.post(name: .init("SquirrelDictionaryDidChange"), object: nil)
        RimeSyncService.shared.schedule(after: 2)
      }
    } catch {
      message.stringValue = error.localizedDescription
    }
  }

  private func confirmDiscard() -> Bool {
    guard dirty else { return true }
    let alert = NSAlert()
    alert.messageText = "有未保存的云历史修改"
    alert.informativeText = "继续会丢弃这些修改。"
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "放弃并继续")
    return alert.runModal() == .alertSecondButtonReturn
  }

  @objc private func refresh() {
    guard confirmDiscard() else { return }
    message.stringValue = "正在从 Rime 刷新…"
    Task { @MainActor [weak self] in
      guard let self else { return }
      _ = await RimeSyncService.shared.applyUserDBSnapshotsNow()
      if let error = self.reloadAfterApply() {
        self.message.stringValue = "刷新失败：\(error)"
      } else {
        self.message.stringValue = "已刷新 \(self.rows.count) 条云历史。"
      }
    }
  }

  @objc private func syncNow() {
    guard confirmDiscard() else { return }
    // The window keeps dictionaryEditing=true so auto-sync cannot race edits;
    // a manual sync is explicit, so allow it for this one run.
    RimeSyncService.shared.setDictionaryEditing(false)
    RimeSyncService.shared.syncNow { [weak self] result in
      Task { @MainActor in
        RimeSyncService.shared.setDictionaryEditing(true)
        guard let self else { return }
        switch result {
        case .success:
          if let error = self.reloadAfterApply() {
            self.message.stringValue = "同步完成，但刷新失败：\(error)"
          } else {
            self.message.stringValue = "已同步 \(self.rows.count) 条云历史。"
          }
        case .failure(let error):
          self.message.stringValue = error.localizedDescription
        }
      }
    }
  }

  private func reloadAfterApply() -> String? {
    do {
      try store.load()
      rows = store.entries
      dirty = false
      table.reloadData()
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard dirty else { return true }
    let alert = NSAlert()
    alert.messageText = "有未保存的云历史修改"
    alert.informativeText = "关闭窗口会丢弃这些修改。"
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "放弃修改并关闭")
    return alert.runModal() == .alertSecondButtonReturn
  }

  func windowWillClose(_ notification: Notification) {
    NotificationCenter.default.post(name: .init("SquirrelDictionaryEditingChanged"), object: false)
    dirty = false
  }
}

public enum RimeCloudHistoryUI {
  private static var observer: NSObjectProtocol?

  @MainActor public static func start() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: .init("SquirrelOpenCloudHistory"), object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated { CloudHistoryWindowController.shared.show() }
    }
  }

  public static func open() {
    MainActor.assumeIsolated { CloudHistoryWindowController.shared.show() }
  }
}
