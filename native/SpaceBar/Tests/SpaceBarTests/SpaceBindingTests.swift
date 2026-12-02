import AppKit
import XCTest
@testable import SpaceBar

final class SpaceBindingTests: XCTestCase {
    private func space(_ id: Int, _ index: Int, _ display: Int, fullscreen: Bool = false) -> Space {
        Space(id: id, index: index, label: "Project \(id)", display: display, focused: false, visible: false, fullscreen: fullscreen)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testLegacyConfigParsingAndLastAssignmentWins() throws {
        for value in [#""1,7;2,6""#, "'1,7;2,6'", "1,7;2,6", #"" 1, 7 ; 2,6 ""#] {
            let config = "# binded_space=\"3,8\"\nbinded_space=\"1,8\"\nexport binded_space = \(value) # comment\n"
            XCTAssertEqual(try SpaceBindings.parse(config).groups, [[1, 7], [2, 6]])
        }
        XCTAssertEqual(try SpaceBindings.parse("binded_space=\"\"\n"), SpaceBindings())
        XCTAssertEqual(try SpaceBindings.parse("# no assignment"), SpaceBindings())
        for value in [#""1,1""#, #""0,7""#, #""1""#, #""1,7;""#, #""$(touch /tmp/never)""#, #""1,7"junk"#] {
            XCTAssertThrowsError(try SpaceBindings.parse("binded_space=\"1,7\"\nbinded_space=\(value)"))
        }
    }

    func testReplacingAndUnbindingPreserveUnrelatedGroups() {
        let bindings = SpaceBindings(groups: [[1, 6], [2, 7], [3, 8, 10], [4, 9]])
        XCTAssertEqual(bindings.replacing(1, with: 7).groups, [[3, 8, 10], [4, 9], [1, 7]])
        XCTAssertEqual(bindings.replacing(3, with: nil).groups, [[1, 6], [2, 7], [8, 10], [4, 9]])
        XCTAssertEqual(bindings.replacing(6, with: nil).partners(of: 1), [])
    }

    func testStoreUsesFreshIDsAndPreservesCommentsAndFileSymlink() throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("actual.conf")
        let link = directory.appendingPathComponent("bindSpace.conf")
        try "# user comment\nother_setting=keep\nbinded_space=\"1,7;2,8\" # pairs\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let store = SpaceBindingStore(url: link)
        // IDs 100 and 200 were at different indices when the menu opened.
        try store.update(sourceID: 100, targetID: 200, spaces: [space(100, 3, 1), space(200, 9, 2)])
        XCTAssertEqual(try store.load().groups, [[1, 7], [2, 8], [3, 9]])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), file.path)
        XCTAssertEqual(try String(contentsOf: file), "# user comment\nother_setting=keep\nbinded_space=\"1,7;2,8;3,9\" # pairs\n")
        try store.update(sourceID: 200, targetID: nil, spaces: [space(200, 9, 1)])
        XCTAssertEqual(try store.load().groups, [[1, 7], [2, 8]])
    }

    func testStoreRejectsChangedMonitorMissingAndFullscreenTargetsWithoutWriting() throws {
        let file = try temporaryDirectory().appendingPathComponent("bindSpace.conf")
        let original = "binded_space=\"1,7\"\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let store = SpaceBindingStore(url: file)
        for spaces in [[space(1, 1, 1), space(7, 7, 1)], [space(1, 1, 1)], [space(1, 1, 1), space(7, 7, 2, fullscreen: true)]] {
            XCTAssertThrowsError(try store.update(sourceID: 1, targetID: 7, spaces: spaces))
            XCTAssertEqual(try String(contentsOf: file), original)
        }
        XCTAssertThrowsError(try store.update(sourceID: 1, targetID: 1, spaces: [space(1, 1, 1)]))
    }

    func testCreatesMissingConfigAndRereadsManualEdits() throws {
        let file = try temporaryDirectory().appendingPathComponent("subdirectory/bindSpace.conf")
        let store = SpaceBindingStore(url: file)
        let spaces = [space(1, 1, 1), space(6, 6, 2), space(2, 2, 1), space(7, 7, 2)]
        try store.update(sourceID: 1, targetID: 6, spaces: spaces)
        XCTAssertEqual(try store.load().groups, [[1, 6]])
        try "binded_space=\"2,7\"".write(to: file, atomically: true, encoding: .utf8)
        try store.update(sourceID: 1, targetID: 6, spaces: spaces)
        XCTAssertEqual(try store.load().groups, [[2, 7], [1, 6]])
    }

    func testMenuFiltersSameMonitorAndAllowsUnbindingPausedPair() throws {
        let source = space(100, 1, 1)
        let spaces = [source, space(200, 2, 1), space(600, 6, 2), space(700, 7, 2), space(800, 8, 2, fullscreen: true)]
        let bindings = SpaceBindings(groups: [[1, 2], [3, 7]])
        let menu = makeSpaceBindingMenu(for: source, spaces: spaces, bindings: bindings, target: nil, action: #selector(NSObject.description))
        let selections = menu.items.compactMap { $0.representedObject as? SpaceBindingSelection }
        XCTAssertEqual(selections.compactMap(\.targetID), [600, 700])
        XCTAssertEqual(selections.last?.sourceID, 100)
        XCTAssertNil(selections.last?.targetID)
        XCTAssertTrue(menu.items.first?.title.contains("已暂停") == true)
        XCTAssertTrue(menu.items.contains { $0.title.contains("替换已有绑定") })
        let button = SpaceButton(space: source, pick: { _, _ in }, setLayout: { _, _ in }, settings: {})
        button.bindingMenu = { _ in menu }
        XCTAssertTrue(button.makeContextMenu().items.contains { $0.submenu === menu })
    }

    func testBindingsPauseAfterUnplugAndConflictingManualGroups() {
        let bindings = SpaceBindings(groups: [[1, 7]])
        XCTAssertTrue(bindings.isActive(for: 1, spaces: [space(1, 1, 1), space(7, 7, 2)]))
        XCTAssertFalse(bindings.isActive(for: 1, spaces: [space(1, 1, 1), space(7, 7, 1)]))
        XCTAssertFalse(bindings.isActive(for: 1, spaces: [space(1, 1, 1)]))
        XCTAssertFalse(SpaceBindings(groups: [[1, 7], [2, 7]]).isActive(for: 1, spaces: [space(1, 1, 1), space(2, 2, 1), space(7, 7, 2)]))
    }
}
