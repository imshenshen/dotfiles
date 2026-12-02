import XCTest
@testable import SpaceBar

final class FocusFeedbackTests: XCTestCase {
    private func snapshot(focused: Int = 101, moved: Bool = false) -> Snapshot {
        Snapshot(spaces: [
            Space(id: 101, index: 1, label: "A", display: 1, focused: focused == 101, visible: focused != 102, fullscreen: false),
            Space(id: 102, index: 2, label: "B", display: 1, focused: focused == 102, visible: focused == 102, fullscreen: false),
            Space(id: 201, index: 3, label: "C", display: moved ? 1 : 2, focused: focused == 201, visible: true, fullscreen: false)
        ], displays: [Display(id: 1, index: 1), Display(id: 2, index: 2)])
    }
    private func request(_ selector: String, at time: Double = 1) throws -> FocusRequest {
        FocusRequest(issuedAt: time, command: try FocusCommand(kind: .space, selector: selector))
    }

    func testInputSelectsImmediatelyWithoutChangingRealSnapshot() throws {
        var feedback = FocusFeedback()
        let real = snapshot()
        let input = try request("2")
        XCTAssertTrue(feedback.begin(input, snapshot: real))
        XCTAssertEqual(feedback.selectedID(in: real), 102)
        XCTAssertEqual(real.spaces.first(where: \.focused)?.id, 101)
        // Old event state and the first check must not pull the animation back.
        feedback.observe(real, queryStartedAt: 1.1)
        XCTAssertEqual(feedback.selectedID(in: real), 102)
        // A successful first check can be followed by a temporary bound-space
        // focus on another display; retain the input target until final check.
        feedback.observe(snapshot(focused: 102), queryStartedAt: 1.2)
        feedback.observe(snapshot(focused: 201), queryStartedAt: 1.3)
        XCTAssertEqual(feedback.selectedID(in: real), 102)
        feedback.observe(snapshot(focused: 102), queryStartedAt: 1.7, finalCheckID: input.id)
        XCTAssertNil(feedback.pending)
        XCTAssertEqual(feedback.selectedID(in: snapshot(focused: 102)), 102)
    }

    func testNoEffectOrMissingCompletionFallsBackToActualFocus() throws {
        var feedback = FocusFeedback()
        let input = try request("2")
        feedback.begin(input, snapshot: snapshot())
        feedback.observe(snapshot(), queryStartedAt: 2, finalCheckID: input.id)
        XCTAssertNil(feedback.pending)
        XCTAssertEqual(feedback.selectedID(in: snapshot()), 101)
    }

    func testRapidInputsRejectStaleFailuresFinalChecksAndReorderedNotifications() throws {
        var feedback = FocusFeedback()
        let old = try request("2"), latest = try request("3", at: 1.01)
        feedback.begin(old, snapshot: snapshot())
        feedback.begin(latest, snapshot: snapshot())
        XCTAssertFalse(feedback.fail(old.id))
        feedback.observe(snapshot(focused: 102), queryStartedAt: 1.2, finalCheckID: old.id)
        XCTAssertEqual(feedback.selectedID(in: snapshot()), 201)
        XCTAssertFalse(feedback.begin(old, snapshot: snapshot()))
        XCTAssertFalse(feedback.begin(latest, snapshot: snapshot()))
        feedback.observe(snapshot(focused: 201), queryStartedAt: 1.8, finalCheckID: latest.id)
        XCTAssertNil(feedback.pending)
    }

    func testQueryAlreadyInFlightCannotCancelNewTarget() throws {
        var feedback = FocusFeedback()
        let input = try request("2")
        feedback.begin(input, snapshot: snapshot())
        feedback.observe(snapshot(moved: true), queryStartedAt: 0.99, finalCheckID: input.id)
        XCTAssertNotNil(feedback.pending)
        feedback.observe(snapshot(moved: true), queryStartedAt: 1.1)
        XCTAssertNil(feedback.pending)
    }

    func testLatestFailureAndDisconnectRemovePreview() throws {
        var feedback = FocusFeedback()
        let input = try request("2")
        feedback.begin(input, snapshot: snapshot())
        XCTAssertTrue(feedback.fail(input.id))
        XCTAssertEqual(feedback.selectedID(in: snapshot()), 101)
        // A late completion must not be allowed to begin this request again.
        XCTAssertFalse(feedback.begin(input, snapshot: snapshot()))
        feedback.begin(try request("3", at: 2), snapshot: snapshot())
        feedback.disconnect()
        XCTAssertNil(feedback.pending)
    }

    func testRecentAndDisplayTargetsUseCachedState() throws {
        var feedback = FocusFeedback()
        feedback.begin(try request("2"), snapshot: snapshot())
        feedback.begin(try request("recent", at: 2), snapshot: snapshot())
        XCTAssertEqual(feedback.selectedID(in: snapshot()), 101)
        XCTAssertEqual(try FocusCommand(kind: .display, selector: "next").target(in: snapshot(), recentID: nil)?.id, 201)
        XCTAssertNil(try FocusCommand(kind: .display, selector: "prev").target(in: snapshot(), recentID: nil))
        XCTAssertEqual(try FocusCommand(kind: .moveWindow, selector: "2").target(in: snapshot(), recentID: nil)?.id, 102)
        feedback.seedRecent(201)
        XCTAssertEqual(feedback.recentID, 102)
        var startup = FocusFeedback()
        startup.seedRecent(102)
        startup.begin(try request("recent"), snapshot: snapshot())
        XCTAssertEqual(startup.selectedID(in: snapshot()), 102)
    }

    func testClickIdentitySurvivesIndexChangesAndMissingSpaceNeverUsesAnotherIndex() throws {
        var feedback = FocusFeedback()
        feedback.begin(try request("1"), snapshot: snapshot(), targetID: 102)
        XCTAssertEqual(feedback.selectedID(in: snapshot()), 102)
        feedback.begin(try request("1", at: 2), snapshot: snapshot(), targetID: 999)
        XCTAssertEqual(feedback.selectedID(in: snapshot()), 101)
    }

    func testNotificationPayloadRoundTripsAndCommandsPreserveHotkeyActions() throws {
        for (kind, selector, arguments) in [
            (FocusCommand.Kind.space, "2", ["space", "--focus", "2"]),
            (.space, "recent", ["space", "--focus", "recent"]),
            (.display, "next", ["display", "--focus", "next"]),
            (.moveWindow, "9", ["window", "--space", "9", "--focus"])
        ] {
            let command = try FocusCommand(kind: kind, selector: selector)
            XCTAssertEqual(command.arguments, arguments)
            let request = FocusRequest(issuedAt: 42.5, command: command)
            for phase in [FocusRequest.Phase.began, .completed, .failed] {
                let data = try PropertyListSerialization.data(fromPropertyList: request.payload(phase: phase), format: .binary, options: 0)
                let payload = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [AnyHashable: Any])
                XCTAssertEqual(FocusRequest.decode(payload)?.0, request)
                XCTAssertEqual(FocusRequest.decode(payload)?.1, phase)
            }
        }
        for selector in ["0", "-1", "1;touch /tmp/no", "$(echo 2)", ""] {
            XCTAssertThrowsError(try FocusCommand(kind: .space, selector: selector))
        }
        XCTAssertNil(FocusRequest.decode(["id": "not a uuid"]))
    }
}
