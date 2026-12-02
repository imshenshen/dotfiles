import XCTest
@testable import SpaceBar

final class SpaceNameTests: XCTestCase {
    private func space(_ id: Int, index: Int = 1, uuid: String? = "stable-desktop", label: String = "项目 A", fullscreen: Bool = false) -> Space {
        Space(uuid: uuid, id: id, index: index, label: label, display: 1, focused: false, visible: true, fullscreen: fullscreen)
    }
    private func store() throws -> SpaceNameStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return SpaceNameStore(url: directory.appendingPathComponent("space-names.json"))
    }
    func testNamesFollowUUIDAcrossIndexAndIDChanges() throws {
        let names = try store()
        try names.capture([space(10, index: 2)])
        let restarted = space(99, index: 7, label: "")
        XCTAssertTrue(try names.needsRecovery([restarted]))
        XCTAssertEqual(try names.load().names[SpaceNameStore.key(for: restarted)], "项目 A")
    }
    func testRestartDefaultsAndEmptyLabelsNeverReplaceSavedNames() throws {
        let names = try store()
        try names.capture([space(10)])
        for label in ["", "🏖 Free1", "🌈 Main", "💬 Chat", "🎸 Media", "2"] {
            try names.capture([space(10, label: label)])
            XCTAssertEqual(try names.load().names["uuid:STABLE-DESKTOP"], "项目 A")
            XCTAssertTrue(try names.needsRecovery([space(10, label: label)]))
        }
    }
    func testExplicitRenameUpdatesEvenDefaultLookingNameAndMergesOtherNames() throws {
        let names = try store()
        try names.capture([space(10), space(20, uuid: "other", label: "项目 B")])
        try names.remember("🎸 Media", for: space(10))
        XCTAssertEqual(try names.load().names, ["uuid:STABLE-DESKTOP": "🎸 Media", "uuid:OTHER": "项目 B"])
        XCTAssertFalse(try names.needsRecovery([space(10, label: "🎸 Media")]))
    }
    func testExternalRenameWinsAndFullscreenIsIgnored() throws {
        let names = try store()
        try names.capture([space(10)])
        try names.capture([space(10, label: "新项目"), space(11, uuid: "fullscreen", label: "Movie", fullscreen: true)])
        XCTAssertEqual(try names.load().names["uuid:STABLE-DESKTOP"], "新项目")
        XCTAssertNil(try names.load().names["uuid:FULLSCREEN"])
        XCTAssertFalse(try names.needsRecovery([space(11, label: "", fullscreen: true)]))
    }
    func testEmptyUUIDUsesIDAndUnknownSpacesDoNotInheritIndexName() throws {
        let names = try store()
        try names.capture([space(1, uuid: ""), space(2, index: 2, uuid: nil, label: "Other")])
        XCTAssertEqual(try names.load().names["id:1"], "项目 A")
        XCTAssertEqual(try names.load().names["id:2"], "Other")
        XCTAssertFalse(try names.needsRecovery([space(100, uuid: "new-uuid", label: "")]))
    }
    func testPythonCompatibleArchiveAndBadVersionIsNeverOverwritten() throws {
        let names = try store()
        try #"{"version":1,"names":{"uuid:STABLE-DESKTOP":"旧名字"}}"#.write(to: names.url, atomically: true, encoding: .utf8)
        XCTAssertTrue(try names.needsRecovery([space(10, label: "")]))
        try #"{"version":9,"names":{}}"#.write(to: names.url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try names.capture([space(10)]))
        XCTAssertTrue(try String(contentsOf: names.url).contains("9"))
    }
    func testBlockedNameCollisionsDoNotContinuouslyScheduleRecovery() throws {
        let names = try store()
        try names.capture([space(10, label: "Alpha"), space(20, uuid: "other", label: "Alpha")])
        XCTAssertFalse(try names.needsRecovery([space(10, label: ""), space(20, uuid: "other", label: "Alpha")]))
        try names.remember("🎸 Media", for: space(10))
        try names.remember("🏖 Free8", for: space(20, uuid: "other"))
        XCTAssertTrue(try names.needsRecovery([space(10, label: "🏖 Free8"), space(20, uuid: "other", label: "🎸 Media")]))
    }
    func testRealYabaiJSONDecodesUUIDForPersistenceKey() throws {
        let json = #"{"id":10,"uuid":"ab-cd","index":2,"label":"Project","display":1,"has-focus":false,"is-visible":true,"is-native-fullscreen":false}"#
        let decoded = try JSONDecoder().decode(Space.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.uuid, "ab-cd")
        XCTAssertEqual(SpaceNameStore.key(for: decoded), "uuid:AB-CD")
    }
    func testLegacyIDArchiveMigratesWithoutLosingCustomName() throws {
        let names = try store()
        try #"{"version":1,"names":{"id:10":"旧项目","uuid:STABLE-DESKTOP":"🏖 Free1"}}"#.write(to: names.url, atomically: true, encoding: .utf8)
        try names.capture([space(10, label: "")])
        XCTAssertEqual(try names.load().names["uuid:STABLE-DESKTOP"], "旧项目")
        XCTAssertNil(try names.load().names["id:10"])
        XCTAssertTrue(try names.needsRecovery([space(10, label: "🏖 Free1")]))
    }
}
