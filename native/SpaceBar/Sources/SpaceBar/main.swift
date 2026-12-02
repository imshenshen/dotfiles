import AppKit

if CommandLine.arguments.contains("--notify") {
    if let index = CommandLine.arguments.firstIndex(of: "--notify"), CommandLine.arguments.indices.contains(index + 1) {
        let target = CommandLine.arguments.indices.contains(index + 2) ? Int(CommandLine.arguments[index + 2]) : nil
        DiagnosticLog.yabaiEvent(CommandLine.arguments[index + 1], targetIndex: target)
    }
    DistributedNotificationCenter.default().postNotificationName(notificationName, object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}
let focusFlags: [String: FocusCommand.Kind] = ["--focus": .space, "--focus-display": .display, "--move-window": .moveWindow]
if let flag = CommandLine.arguments.dropFirst().first, let kind = focusFlags[flag] {
    do {
        guard CommandLine.arguments.count == 3 else { throw BarError(message: "用法：SpaceBar \(flag) <目标>") }
        let request = FocusRequest(command: try FocusCommand(kind: kind, selector: CommandLine.arguments[2]))
        DiagnosticLog.record("focus_request", fields: request.payload(phase: .began))
        let center = DistributedNotificationCenter.default()
        center.postNotificationName(focusNotificationName, object: nil, userInfo: request.payload(phase: .began), deliverImmediately: true)
        Task {
            do {
                let client = YabaiClient(executable: YabaiClient.locate())
                var arguments = request.command.arguments
                if request.command.kind == .moveWindow {
                    let window = try await client.focusedWindow()
                    DiagnosticLog.record("window_move_intent", fields: ["request_id": request.id, "window": window.id, "target": Int(request.command.selector) ?? 0])
                    arguments.insert(String(window.id), at: 1)
                }
                _ = try await client.command(arguments)
                DiagnosticLog.record("focus_result", fields: request.payload(phase: .completed))
                center.postNotificationName(focusNotificationName, object: nil, userInfo: request.payload(phase: .completed), deliverImmediately: true)
                exit(0)
            } catch {
                DiagnosticLog.record("focus_result", fields: request.payload(phase: .failed, error: error.localizedDescription))
                center.postNotificationName(focusNotificationName, object: nil, userInfo: request.payload(phase: .failed, error: error.localizedDescription), deliverImmediately: true)
                fputs("\(error.localizedDescription)\n", stderr); exit(1)
            }
        }
        dispatchMain()
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(2) }
}
if CommandLine.arguments.contains("--check") {
    Task {
        do {
            let snapshot = try await YabaiClient(executable: YabaiClient.locate()).snapshot()
            print("Connected: \(snapshot.displays.count) displays, \(snapshot.spaces.count) spaces")
            for space in snapshot.spaces { print("\(space.index) [\(space.hint)] \(space.name) visible=\(space.visible) focused=\(space.focused)") }
            exit(0)
        } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }
    dispatchMain()
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
