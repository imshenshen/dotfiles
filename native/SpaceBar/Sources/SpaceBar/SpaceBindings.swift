import Foundation

// Keep the existing index-based configuration shared with bindSpace.sh.
struct SpaceBindings: Equatable {
    var groups: [[Int]] = []

    func partners(of index: Int) -> [Int] {
        Array(Set(groups.filter { $0.contains(index) }.flatMap { $0 }.filter { $0 != index })).sorted()
    }

    func isActive(for index: Int, spaces: [Space]) -> Bool {
        let matching = groups.filter { $0.contains(index) }
        guard matching.count == 1, let group = matching.first,
              group.allSatisfy({ member in groups.filter { $0.contains(member) }.count == 1 }) else { return false }
        let members = group.compactMap { index in spaces.first { $0.index == index } }
        return members.count == group.count && members.allSatisfy { !$0.fullscreen && $0.display > 0 }
            && Set(members.map(\.display)).count == members.count
    }

    func replacing(_ source: Int, with target: Int?) -> SpaceBindings {
        let removed = Set([source, target].compactMap { $0 })
        var next = groups.map { $0.filter { !removed.contains($0) } }.filter { $0.count >= 2 }
        if let target { next.append([source, target]) }
        return SpaceBindings(groups: next)
    }

    var value: String { groups.map { $0.map(String.init).joined(separator: ",") }.joined(separator: ";") }

    static func parse(_ content: String) throws -> SpaceBindings {
        guard let line = content.components(separatedBy: "\n").last(where: isAssignment) else { return SpaceBindings() }
        let value = String(line.drop(while: { $0 != "=" }).dropFirst())
        let pattern = #"^\s*(?:"([0-9,;\s]*)"|'([0-9,;\s]*)'|([0-9,;]*))\s*(?:#.*)?$"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(value.startIndex..., in: value)
        guard let match = regex.firstMatch(in: value, range: range) else {
            throw BarError(message: "bindSpace.conf 中的 binded_space 格式无效，请使用例如 binded_space=\"1,7;2,6\"。")
        }
        let captured = (1...3).compactMap { Range(match.range(at: $0), in: value).map { String(value[$0]) } }.first ?? ""
        let compact = captured.filter { !$0.isWhitespace }
        if compact.isEmpty { return SpaceBindings() }
        let groups = try compact.components(separatedBy: ";").map { group -> [Int] in
            let parts = group.components(separatedBy: ",")
            let indices = parts.compactMap(Int.init)
            guard indices.count == parts.count, indices.count >= 2, indices.allSatisfy({ $0 > 0 }), Set(indices).count == indices.count else {
                throw BarError(message: "每组绑定需包含至少两个不同的 Space 编号，例如 1,7；多组用分号分隔。")
            }
            return indices
        }
        return SpaceBindings(groups: groups)
    }

    static func isAssignment(_ line: String) -> Bool {
        line.range(of: #"^\s*(?:export\s+)?binded_space\s*="#, options: .regularExpression) != nil
    }
}

struct SpaceBindingStore {
    var url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/yabai/bindSpace.conf")

    private func content() throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func load() throws -> SpaceBindings { try SpaceBindings.parse(content()) }

    // The caller supplies a fresh yabai query, never indices cached by a menu.
    func update(sourceID: Int, targetID: Int?, spaces: [Space]) throws {
        guard let source = spaces.first(where: { $0.id == sourceID }) else {
            throw BarError(message: "这个 Space 已不存在，请刷新后重试。")
        }
        var target: Space?
        if let targetID {
            guard let candidate = spaces.first(where: { $0.id == targetID }) else {
                throw BarError(message: "要绑定的 Space 已不存在，请重新选择。")
            }
            guard candidate.id != source.id, candidate.display > 0, source.display > 0, candidate.display != source.display else {
                throw BarError(message: "只能绑定不同显示器上的两个 Space。")
            }
            guard !source.fullscreen, !candidate.fullscreen else {
                throw BarError(message: "不能绑定原生全屏 Space。")
            }
            target = candidate
        }
        let current = try content()
        let bindings = try SpaceBindings.parse(current).replacing(source.index, with: target?.index)
        var lines = current.components(separatedBy: "\n")
        let assignment = "binded_space=\"\(bindings.value)\""
        if let index = lines.lastIndex(where: SpaceBindings.isAssignment) {
            // Preserve comments, including a comment after the assignment.
            let comment = lines[index].firstIndex(of: "#").map { " " + lines[index][$0...] } ?? ""
            lines[index] = assignment + comment
        } else {
            if lines.last == "" { lines.removeLast() }
            lines.append(assignment)
        }
        let output = lines.joined(separator: "\n") + (lines.last == "" ? "" : "\n")
        // Resolve a file symlink before atomic replacement so dotfiles links survive.
        let destination = url.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try output.write(to: destination, atomically: true, encoding: .utf8)
    }
}
