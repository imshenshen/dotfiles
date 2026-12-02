import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let client = YabaiClient(executable: YabaiClient.locate())
    private var status: NSStatusItem!
    private var panels: [UInt32: BarWindow] = [:]
    private var panelCheck: Task<Void, Never>?
    private var lastPanelReplacement: [UInt32: TimeInterval] = [:]
    private var snapshot: Snapshot?
    private var refreshTask: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var pending = false
    private var pendingFinalCheck: String?
    private var timer: Timer?
    private var attentionTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var signalObserver: NSObjectProtocol?
    private var focusObserver: NSObjectProtocol?
    private var verificationTask: Task<Void, Never>?
    private var focusFeedback = FocusFeedback()
    private var recentSeedAttempted = false
    private var lastSignalCheck = Date.distantPast
    private var connected = false
    private var busy = false
    private var quitting = false
    private let appearance = AppearanceStore()
    private var settingsWindow: SettingsWindow?
    private var queuedFocus: (space: Space, request: FocusRequest)?
    private let bindings = SpaceBindingStore()
    private let codexAttention = CodexAttentionMonitor()
    private var attentionTask: Task<Void, Never>?
    private var attentionSpaceIDs: Set<Int> = []
    private let spaceNames = SpaceNameStore()
    private var nameRecoveryTask: Task<Void, Never>?
    private var lastNameRecovery = Date.distantPast
    private var screensSleeping = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        DiagnosticLog.record("bar_started", fields: ["build": Bundle.main.object(forInfoDictionaryKey: "SpaceBarBuildSHA") as? String ?? "development"])
        NSApp.setActivationPolicy(.accessory)
        appearance.onChange = { [weak self] in
            guard let self else { return }
            self.status?.isVisible = self.appearance.value.showMenuBarIcon
            self.render()
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.isVisible = appearance.value.showMenuBarIcon
        status.button?.image = NSImage(systemSymbolName: "rectangle.split.3x1", accessibilityDescription: "SpaceBar")
        updateMenu(message: "正在连接 yabai…")
        signalObserver = DistributedNotificationCenter.default().addObserver(forName: notificationName, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        focusObserver = DistributedNotificationCenter.default().addObserver(forName: focusNotificationName, object: nil, queue: .main) { [weak self] notification in
            guard let payload = notification.userInfo, let (request, phase) = FocusRequest.decode(payload) else { return }
            let error = payload["error"] as? String
            Task { @MainActor in self?.receiveFocus(request, phase: phase, error: error) }
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.render(); self?.scheduleRefresh() }
        })
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleRefresh() }
            })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screensSleeping = true }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.screensSleeping = false
                self?.lastNameRecovery = .distantPast
                self?.scheduleRefresh()
            }
        })
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 5
        attentionTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshCodexAttention(learnMapping: false) }
        }
        attentionTimer?.tolerance = 0.5
        refresh()
    }
    private func scheduleRefresh() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
    @objc private func refreshNow() { refresh() }
    private func refresh(finalCheckID: String? = nil) {
        guard !quitting else { return }
        if refreshTask != nil {
            pending = true
            if let finalCheckID { pendingFinalCheck = finalCheckID }
            return
        }
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.refreshTask = nil
                if self.pending {
                    self.pending = false
                    let final = self.pendingFinalCheck; self.pendingFinalCheck = nil
                    if let final { self.refresh(finalCheckID: final) } else { self.scheduleRefresh() }
                }
            }
            do {
                let queryStartedAt = ProcessInfo.processInfo.systemUptime
                let next = try await self.client.snapshot()
                if self.snapshot != next {
                    DiagnosticLog.record("bar_snapshot", fields: ["spaces": next.spaces.map { ["id": $0.id, "uuid": $0.uuid ?? "", "index": $0.index, "label": $0.label, "display": $0.display, "focused": $0.focused, "fullscreen": $0.fullscreen] as [String: Any] }, "displays": next.displays.map { ["id": Int($0.id), "index": $0.index] }])
                }
                guard !self.quitting else { return }
                let changed = self.snapshot != next || !self.connected
                let previousSelection = self.snapshot.map { self.focusFeedback.selectedID(in: $0) }
                self.focusFeedback.observe(next, queryStartedAt: queryStartedAt, finalCheckID: finalCheckID)
                self.snapshot = next; self.connected = true
                let nameError = self.rememberSpaceNames(next.spaces)
                if changed { self.render() }
                else if previousSelection != self.focusFeedback.selectedID(in: next) { self.updateSelection() }
                self.schedulePanelCheck()
                if !self.recentSeedAttempted {
                    self.recentSeedAttempted = true
                    Task { [weak self] in
                        guard let self, let recent = try? await self.client.recentSpace() else { return }
                        self.focusFeedback.seedRecent(recent.id)
                    }
                }
                self.refreshCodexAttention(learnMapping: true)
                self.updateMenu(message: nameError == nil ? "已连接 · \(next.spaces.count) 个 Space" : "Space 名称存档未完成", detail: nameError)
                if Date().timeIntervalSince(self.lastSignalCheck) > 60 {
                    do {
                        try await self.client.installSignals(helper: Bundle.main.executablePath ?? CommandLine.arguments[0])
                        self.lastSignalCheck = Date()
                    } catch {
                        self.updateMenu(message: "事件订阅失败（30 秒校准仍可用）", detail: error.localizedDescription)
                    }
                }
            } catch {
                self.focusFeedback.disconnect(); self.verificationTask?.cancel()
                self.recentSeedAttempted = false
                self.connected = false; self.lastSignalCheck = .distantPast
                self.panels.values.forEach { $0.panel.orderOut(nil) }
                self.updateMenu(message: "yabai 未连接 · 点此菜单重试", detail: error.localizedDescription)
            }
        }
    }
    private func render() {
        guard let snapshot, connected else { return }
        let live = Set(NSScreen.screens.compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value })
        for id in Array(panels.keys) where !live.contains(id) {
            panels.removeValue(forKey: id)?.close()
            lastPanelReplacement.removeValue(forKey: id)
        }
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { continue }
            let bar = panels[id] ?? BarWindow(screen: screen)
            panels[id] = bar
            render(bar, on: screen, spaces: snapshot.spaces(on: id), snapshot: snapshot)
        }
    }
    private func render(_ bar: BarWindow, on screen: NSScreen, spaces: [Space], snapshot: Snapshot) {
        bar.render(spaces: spaces, selectedSpaceID: focusFeedback.selectedID(in: snapshot), attentionSpaceIDs: attentionSpaceIDs, screen: screen, appearance: appearance.value, settings: { [weak self] in self?.openSettings() }, pick: { [weak self] space, rename in
            if rename { self?.rename(space) } else { self?.act(space) }
        }, setLayout: { [weak self] space, layout in self?.setLayout(layout, for: space) }, bindingMenu: { [weak self] space in
            self?.bindingMenu(for: space) ?? NSMenu()
        })
    }
    private func schedulePanelCheck() {
        guard panelCheck == nil, !screensSleeping, !quitting else { return }
        panelCheck = Task { [weak self] in
            // Wait for WindowServer's Space transition to settle before checking.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self else { return }
            defer { self.panelCheck = nil }
            guard !Task.isCancelled else { return }
            self.verifyPanels()
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { self.verifyPanels() }
        }
    }
    private func verifyPanels() {
        guard !quitting, !screensSleeping, connected, let snapshot,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]],
              !windows.isEmpty else { return }
        let onscreen = Set(windows.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue })
        let now = ProcessInfo.processInfo.systemUptime
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  let old = panels[id] else { continue }
            let spaces = snapshot.spaces(on: id)
            guard let active = spaces.first(where: \.visible), BarWindow.shouldShow(spaces: spaces),
                  !onscreen.contains(old.panel.windowNumber),
                  now - (lastPanelReplacement[id] ?? -.infinity) >= 5 else { continue }
            lastPanelReplacement[id] = now
            let oldID = old.panel.windowNumber
            let wasVisible = old.panel.isVisible
            let wasOnActiveSpace = old.panel.isOnActiveSpace
            old.close()
            let replacement = BarWindow(screen: screen)
            panels[id] = replacement
            render(replacement, on: screen, spaces: spaces, snapshot: snapshot)
            DiagnosticLog.record("bar_panel_recreated", fields: [
                "display_id": Int(id), "space_id": active.id, "space_index": active.index,
                "previous_window_id": oldID, "window_id": replacement.panel.windowNumber,
                "appkit_visible": wasVisible, "appkit_on_active_space": wasOnActiveSpace
            ])
        }
    }
    private func updateSelection() {
        guard connected, let snapshot else { return }
        let id = focusFeedback.selectedID(in: snapshot)
        panels.values.forEach { $0.updateSelection(spaceID: id) }
    }
    private func rememberSpaceNames(_ spaces: [Space]) -> String? {
        guard !screensSleeping, !quitting else { return nil }
        do {
            try spaceNames.capture(spaces)
            guard try spaceNames.needsRecovery(spaces), nameRecoveryTask == nil, Date().timeIntervalSince(lastNameRecovery) > 3 else { return nil }
            let helper = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/yabai/arrangeSpace.sh").path
            guard FileManager.default.isExecutableFile(atPath: helper),
                  (try? String(contentsOfFile: helper, encoding: .utf8).contains("SPACEBAR_RECOVERY_PROTOCOL=1")) == true else { return nil }
            lastNameRecovery = Date()
            nameRecoveryTask = Task { [weak self] in
                guard let self else { return }
                defer { self.nameRecoveryTask = nil }
                do {
                    _ = try await Task.detached(priority: .utility) { try YabaiClient.run("/bin/bash", arguments: [helper], timeout: 25) }.value
                    guard !self.quitting else { return }
                    self.scheduleRefresh()
                } catch { self.updateMenu(message: "Space 名称恢复未完成", detail: error.localizedDescription) }
            }
            return nil
        } catch { return error.localizedDescription }
    }
    @discardableResult
    private func beginFocus(_ request: FocusRequest, targetID: Int? = nil) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard connected, !quitting, let snapshot, request.issuedAt <= now + 1, now - request.issuedAt < 5,
              focusFeedback.begin(request, snapshot: snapshot, targetID: targetID) else { return false }
        if let queuedFocus, queuedFocus.request.issuedAt < request.issuedAt { self.queuedFocus = nil }
        verificationTask?.cancel()
        // Also recover if a CLI helper exits without delivering completion.
        verificationTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self, self.focusFeedback.pending?.request.id == request.id else { return }
            self.refresh(finalCheckID: request.id)
        }
        updateSelection()
        return true
    }
    private func verifyFocus(_ request: FocusRequest) {
        guard focusFeedback.pending?.request.id == request.id else { return }
        verificationTask?.cancel()
        verificationTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self, self.focusFeedback.pending?.request.id == request.id else { return }
            self.refresh()
            try? await Task.sleep(nanoseconds: 530_000_000)
            guard !Task.isCancelled, self.focusFeedback.pending?.request.id == request.id else { return }
            self.refresh(finalCheckID: request.id)
        }
    }
    private func focusFailed(_ request: FocusRequest, message: String) {
        guard focusFeedback.fail(request.id) else { return }
        verificationTask?.cancel(); updateSelection(); refresh()
        updateMenu(message: "Space 切换失败", detail: message)
    }
    private func receiveFocus(_ request: FocusRequest, phase: FocusRequest.Phase, error: String?) {
        if phase == .began { beginFocus(request); return }
        // Completion can arrive first; never resurrect an expired/failed request.
        if focusFeedback.latestID != request.id { beginFocus(request) }
        if phase == .completed { verifyFocus(request) }
        else { focusFailed(request, message: error ?? "yabai 切换命令失败。") }
    }
    private func refreshCodexAttention(learnMapping: Bool) {
        guard attentionTask == nil, let snapshot, connected, !quitting else { return }
        attentionTask = Task { [weak self] in
            guard let self else { return }
            let next = await codexAttention.scan(snapshot: snapshot, client: client, learnMapping: learnMapping)
            guard !Task.isCancelled, !quitting else { attentionTask = nil; return }
            if next != attentionSpaceIDs { attentionSpaceIDs = next; render() }
            attentionTask = nil
        }
    }
    private func act(_ space: Space, name: String? = nil) {
        guard connected, !quitting else { return }
        if name == nil {
            guard let command = try? FocusCommand(kind: .space, selector: String(space.index)) else { return }
            let request = FocusRequest(command: command)
            guard beginFocus(request, targetID: space.id) else { return }
            if busy { queuedFocus = (space, request) }
            else { executeFocus(space, request: request) }
            return
        }
        guard !busy else { return }
        busy = true
        Task {
            defer { finishAction() }
            do { try await client.act(id: space.id, name: name) }
            catch { showError(error.localizedDescription) }
        }
    }
    private func executeFocus(_ space: Space, request: FocusRequest) {
        guard focusFeedback.pending?.request.id == request.id, connected, !quitting else { return }
        busy = true
        Task {
            defer { finishAction() }
            do {
                let current = try await client.spaces()
                // Coalesce fast clicks before sending a command, as well as
                // rejecting stale completions after a newer keyboard request.
                guard focusFeedback.pending?.request.id == request.id else { return }
                guard let live = current.first(where: { $0.id == space.id }) else { throw BarError(message: "这个 Space 已不存在。") }
                _ = try await client.command(["space", "--focus", String(live.index)])
                verifyFocus(request)
            } catch { focusFailed(request, message: error.localizedDescription) }
        }
    }
    private func finishAction() {
        busy = false; refresh()
        if let next = queuedFocus { queuedFocus = nil; executeFocus(next.space, request: next.request) }
    }
    private func rename(_ space: Space) {
        guard !busy, connected else { return }
        let alert = NSAlert()
        alert.messageText = "重命名 Space \(space.index)"
        alert.informativeText = "名称会保存并同步到 yabai，重启后自动恢复。按 Esc 取消。"
        let input = NSTextField(string: space.name)
        input.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = input
        alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = input
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        act(space, name: input.stringValue)
    }
    private func setLayout(_ layout: SpaceLayout, for space: Space) {
        guard !busy, connected, !quitting else { return }
        busy = true
        Task {
            defer { finishAction() }
            do { try await client.setLayout(layout, for: space.id) }
            catch { showError(error.localizedDescription) }
        }
    }
    private func bindingMenu(for space: Space) -> NSMenu {
        do {
            return makeSpaceBindingMenu(for: space, spaces: snapshot?.spaces ?? [], bindings: try bindings.load(), target: self, action: #selector(changeBinding(_:)))
        } catch {
            let menu = NSMenu()
            let item = NSMenuItem(title: "无法读取绑定配置…", action: #selector(bindingError(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = error.localizedDescription; menu.addItem(item)
            return menu
        }
    }
    @objc private func bindingError(_ sender: NSMenuItem) {
        showError(sender.representedObject as? String ?? "无法读取 bindSpace.conf。")
    }
    @objc private func changeBinding(_ sender: NSMenuItem) {
        guard !busy, connected, !quitting, let selection = sender.representedObject as? SpaceBindingSelection else { return }
        busy = true
        Task {
            defer { finishAction() }
            do {
                let current = try await client.spaces()
                try bindings.update(sourceID: selection.sourceID, targetID: selection.targetID, spaces: current)
            } catch { showError(error.localizedDescription) }
        }
    }
    private func showError(_ message: String) {
        let alert = NSAlert(); alert.messageText = "操作未完成"; alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true); alert.runModal()
    }
    private func updateMenu(message: String, detail: String? = nil) {
        status.button?.toolTip = detail ?? message
        let menu = NSMenu()
        let info = NSMenuItem(title: message, action: nil, keyEquivalent: ""); info.isEnabled = false; menu.addItem(info)
        menu.addItem(.separator())
        func add(_ title: String, _ action: Selector, key: String = "") {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; menu.addItem(item)
        }
        add("设置…", #selector(openSettings), key: ",")
        add("立即刷新", #selector(refreshNow))
        add("下移 4 pt", #selector(moveDown)); add("上移 4 pt", #selector(moveUp))
        add("恢复默认位置", #selector(resetOffset))
        menu.addItem(.separator()); add("退出 SpaceBar", #selector(quit), key: "q")
        status.menu = menu
    }
    @objc private func openSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindow(store: appearance) }
        settingsWindow?.present()
    }
    @objc private func moveDown() { appearance.value.topOffset = min(160, appearance.value.topOffset + 4); settingsWindow?.sync() }
    @objc private func moveUp() { appearance.value.topOffset = max(0, appearance.value.topOffset - 4); settingsWindow?.sync() }
    @objc private func resetOffset() { appearance.value.topOffset = 8; settingsWindow?.sync() }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true; timer?.invalidate(); attentionTimer?.invalidate(); debounce?.cancel(); attentionTask?.cancel(); verificationTask?.cancel(); panelCheck?.cancel()
        Task {
            // Wait for registration in flight before removing our own signals.
            await refreshTask?.value
            await client.removeSignals()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
