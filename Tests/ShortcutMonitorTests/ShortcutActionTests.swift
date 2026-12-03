import XCTest
@testable import VoiceBar

@MainActor
final class ShortcutActionTests: XCTestCase {
    func testPersistEditRejectCollisionAndRemove() throws {
        let suite = "lisan.shortcut-actions.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShortcutActionStore(defaults: defaults)
        let open = ShortcutAction(keyCode: 1, destination: .application(URL(fileURLWithPath: "/Applications/Slack.app")))
        let run = ShortcutAction(keyCode: 10, destination: .workflow("Meet & greet"))
        try store.save(open, replacing: nil)
        try store.save(run, replacing: nil)
        XCTAssertEqual(ShortcutActionStore(defaults: defaults).actions, [open, run])
        XCTAssertThrowsError(try store.save(open, replacing: nil))
        XCTAssertThrowsError(try store.save(run, replacing: open.keyCode))
        let remapped = ShortcutAction(keyCode: 2, destination: open.destination)
        try store.save(remapped, replacing: open.keyCode)
        XCTAssertEqual(store.actions, [remapped, run])
        try store.remove(keyCode: run.keyCode)
        XCTAssertEqual(ShortcutActionStore(defaults: defaults).actions, [remapped])
    }

    func testWorkflowNameIsPassedAsOneParameterWithoutInput() throws {
        let name = "Note & Meeting + ☀️ #1?input=clipboard"
        let url = try XCTUnwrap(ShortcutActionStore.workflowURL(name: name))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "shortcuts")
        XCTAssertEqual(components.host, "run-shortcut")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "name", value: name)])
    }
}
