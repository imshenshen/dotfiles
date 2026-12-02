import Foundation

let focusNotificationName = Notification.Name("local.spacebar.focus.request")

struct FocusCommand: Equatable {
    enum Kind: String { case space, display, moveWindow }
    let kind: Kind
    let selector: String

    init(kind: Kind, selector: String) throws {
        let number = Int(selector).map { $0 > 0 } == true
        let valid = switch kind {
        case .space: number || selector == "recent"
        case .display: selector == "prev" || selector == "next"
        case .moveWindow: number
        }
        guard valid else { throw BarError(message: "无效的 Space / 显示器选择器。") }
        self.kind = kind; self.selector = selector
    }

    var arguments: [String] {
        switch kind {
        case .space: ["space", "--focus", selector]
        case .display: ["display", "--focus", selector]
        case .moveWindow: ["window", "--space", selector, "--focus"]
        }
    }

    func target(in snapshot: Snapshot, recentID: Int?) -> Space? {
        switch kind {
        case .space where selector == "recent":
            return snapshot.spaces.first { $0.id == recentID }
        case .space, .moveWindow:
            return snapshot.spaces.first { $0.index == Int(selector) }
        case .display:
            // prev/next do not wrap in yabai. Preview only a known destination.
            if let focused = snapshot.spaces.first(where: \.focused),
               let index = snapshot.displays.sorted(by: { $0.index < $1.index }).firstIndex(where: { $0.index == focused.display }) {
                let displays = snapshot.displays.sorted { $0.index < $1.index }
                let next = index + (selector == "next" ? 1 : -1)
                if displays.indices.contains(next) {
                    return snapshot.spaces.first { $0.display == displays[next].index && $0.visible }
                }
            }
            return nil
        }
    }
}

struct FocusRequest: Equatable {
    enum Phase: String { case began, completed, failed }
    let id: String
    let issuedAt: Double
    let command: FocusCommand

    init(id: String = UUID().uuidString, issuedAt: Double = ProcessInfo.processInfo.systemUptime, command: FocusCommand) {
        self.id = id; self.issuedAt = issuedAt; self.command = command
    }

    func payload(phase: Phase, error: String? = nil) -> [String: Any] {
        var value: [String: Any] = ["id": id, "issuedAt": issuedAt, "kind": command.kind.rawValue, "selector": command.selector, "phase": phase.rawValue]
        value["error"] = error
        return value
    }

    static func decode(_ value: [AnyHashable: Any]) -> (FocusRequest, Phase)? {
        guard let id = value["id"] as? String, UUID(uuidString: id) != nil,
              let issuedAt = value["issuedAt"] as? Double, issuedAt.isFinite,
              let kind = (value["kind"] as? String).flatMap(FocusCommand.Kind.init),
              let selector = value["selector"] as? String,
              let phase = (value["phase"] as? String).flatMap(Phase.init),
              let command = try? FocusCommand(kind: kind, selector: selector) else { return nil }
        return (FocusRequest(id: id, issuedAt: issuedAt, command: command), phase)
    }
}

// The real snapshot is never edited to pretend a switch has succeeded. Only
// selection rendering uses this temporary target; checks never issue focus.
struct FocusFeedback {
    struct Topology: Equatable {
        let spaces: [[Int]]
        let displays: [[Int]]
        init(_ snapshot: Snapshot) {
            spaces = snapshot.spaces.sorted { $0.id < $1.id }.map { [$0.id, $0.index, $0.display, $0.fullscreen ? 1 : 0] }
            displays = snapshot.displays.sorted { $0.id < $1.id }.map { [Int($0.id), $0.index] }
        }
    }
    struct Pending {
        let request: FocusRequest
        let targetID: Int?
        let topology: Topology
    }
    private(set) var pending: Pending?
    private(set) var latestID: String?
    private var latestTime = -Double.infinity
    private(set) var recentID: Int?
    private var observedID: Int?

    func selectedID(in snapshot: Snapshot) -> Int? { pending?.targetID ?? snapshot.spaces.first(where: \.focused)?.id }

    @discardableResult
    mutating func begin(_ request: FocusRequest, snapshot: Snapshot, targetID: Int? = nil) -> Bool {
        guard request.id != latestID, request.issuedAt >= latestTime else { return false }
        let previous = selectedID(in: snapshot)
        let target: Space?
        if let targetID { target = snapshot.spaces.first { $0.id == targetID } }
        else { target = request.command.target(in: snapshot, recentID: recentID) }
        if let previous, let target, previous != target.id { recentID = previous }
        pending = Pending(request: request, targetID: target?.id, topology: Topology(snapshot))
        latestID = request.id; latestTime = request.issuedAt
        return true
    }

    mutating func observe(_ snapshot: Snapshot, queryStartedAt: Double, finalCheckID: String? = nil) {
        let actual = snapshot.spaces.first(where: \.focused)?.id
        if let pending {
            // A query already in flight when input arrived cannot cancel it.
            if queryStartedAt >= pending.request.issuedAt,
               Topology(snapshot) != pending.topology || finalCheckID == pending.request.id {
                self.pending = nil
            }
        } else if let observedID, let actual, observedID != actual { recentID = observedID }
        observedID = actual
    }

    @discardableResult
    mutating func fail(_ id: String) -> Bool {
        guard pending?.request.id == id else { return false }
        pending = nil
        return true
    }

    mutating func disconnect() { pending = nil }

    mutating func seedRecent(_ id: Int) {
        // The startup query may finish after input; never overwrite newer history.
        if latestID == nil, recentID == nil { recentID = id }
    }
}
