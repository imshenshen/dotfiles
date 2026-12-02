import AppKit

struct SpaceBindingSelection {
    let sourceID: Int
    let targetID: Int?
}

func makeSpaceBindingMenu(for source: Space, spaces: [Space], bindings: SpaceBindings, target: AnyObject?, action: Selector) -> NSMenu {
    let menu = NSMenu()
    let partners = bindings.partners(of: source.index)
    let paused = !bindings.isActive(for: source.index, spaces: spaces)
    for index in partners {
        let partner = spaces.first { $0.index == index }
        let title = partner.map { "Space \(index) · \($0.name)" } ?? "Space \(index)（当前不可用）"
        let item = NSMenuItem(title: "已绑定：\(title)" + (paused ? " · 已暂停" : ""), action: nil, keyEquivalent: "")
        item.isEnabled = false; menu.addItem(item)
    }
    if !partners.isEmpty { menu.addItem(.separator()) }
    let candidates = spaces.filter { $0.id != source.id && $0.display != source.display && !$0.fullscreen }.sorted { $0.index < $1.index }
    for candidate in candidates {
        let existing = bindings.partners(of: candidate.index).filter { $0 != source.index }
        let suffix = existing.isEmpty ? "" : "（替换已有绑定）"
        let item = NSMenuItem(title: "Space \(candidate.index) · \(candidate.name) — 显示器 \(candidate.display)\(suffix)", action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = SpaceBindingSelection(sourceID: source.id, targetID: candidate.id)
        item.state = partners.contains(candidate.index) ? .on : .off
        item.isEnabled = !source.fullscreen
        menu.addItem(item)
    }
    if candidates.isEmpty {
        let item = NSMenuItem(title: "没有其他显示器上的可绑定 Space", action: nil, keyEquivalent: "")
        item.isEnabled = false; menu.addItem(item)
    }
    if !partners.isEmpty {
        menu.addItem(.separator())
        let item = NSMenuItem(title: "解除绑定", action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = SpaceBindingSelection(sourceID: source.id, targetID: nil)
        menu.addItem(item)
    }
    return menu
}
