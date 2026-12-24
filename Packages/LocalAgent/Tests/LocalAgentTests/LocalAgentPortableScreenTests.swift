import PlatformServices
import XCTest
@testable import LocalAgent

final class LocalAgentPortableScreenTests: LocalAgentTestCase {
    private final class Node: PlatformAccessibilityNode {
        let role: PlatformAccessibilityRole
        let label: String?
        let value: Any?
        let isSecure: Bool
        let children: [Any]?
        let commands: [PlatformAccessibilityCommand] = [.press]
        private weak var container: Node?
        private(set) var presses = 0
        var isElement: Bool { children == nil }
        var parent: Any? { container }

        init(_ role: PlatformAccessibilityRole, _ label: String? = nil, value: Any? = nil, isSecure: Bool = false, children: [Node]? = nil) {
            (self.role, self.label, self.value, self.isSecure, self.children) = (role, label, value, isSecure, children)
            children?.forEach { $0.container = self }
        }

        func perform(_ command: PlatformAccessibilityCommand) -> Bool {
            presses += 1
            return true
        }
    }

    private final class Client: LocalAgentEnvironment {
        let passcodeGate = LocalAgentPasscodeGate(locked: false)
        var roots: LocalAgentUIRoots
        var approves = true
        private(set) var questions = 0

        init(_ nodes: Node..., screen: String = "SettingsUI.NotificationSettingsController") {
            roots = LocalAgentUIRoots(windows: [Node(.group, children: nodes)], screen: [screen], title: "Settings")
        }

        func withUIRoots<T>(_ body: (LocalAgentUIRoots) -> T) -> T? { body(roots) }

        func confirm(_ confirmation: LocalAgentConfirmation) -> LocalAgentPendingConfirmation.Outcome {
            questions += 1
            return approves ? .approved : .declined
        }

        func resolveChat(_ reference: String) -> LocalAgentChat? { nil }
        func recentChats(limit: Int) -> [LocalAgentChat] { [] }
        func messages(in chat: LocalAgentChat, limit: Int) -> [LocalAgentMessage] { [] }
        func unreadCount() -> (messages: Int32, chats: Int32) { (0, 0) }
        func openChat(_ chat: LocalAgentChat) -> Bool { false }
        func draft(_ text: String, in chat: LocalAgentChat) -> Bool { false }
        func send(_ text: String, to chat: LocalAgentChat) -> Bool { false }
    }

    private var previous: PlatformServicing!

    override func setUp() {
        super.setUp()
        previous = Platform.current
        Platform.install(Platform.headless())
        LocalAgentUIControl.limiter.record(success: true)
    }

    override func tearDown() {
        Platform.install(previous)
        super.tearDown()
    }

    private func gap(_ nodes: Node..., screen: String = "SettingsUI.NotificationSettingsController") -> String? {
        LocalAgentUIControl.coverageGap(Node(.group, children: nodes), screen: [screen])
    }

    private func perform(_ action: String, _ params: [String: Any] = [:], in client: Client) -> Result<[String: Any], LocalAgentActionError> {
        let dispatcher = LocalAgentActionDispatcher(environment: client, permissions: { LocalAgentPermissions(fullAccess: true) })
        return dispatcher.perform(action: action, params: params).map { $0 as? [String: Any] ?? [:] }
    }

    private func outline(_ client: Client) throws -> String {
        let snapshot = try perform("ui_snapshot", in: client).get()
        return try XCTUnwrap(snapshot["outline"] as? String)
    }

    private func press(_ label: String, in client: Client, before: () -> Void = {}) throws -> Result<[String: Any], LocalAgentActionError> {
        let lines = try outline(client).split(separator: "\n")
        let line = try XCTUnwrap(lines.first { $0.contains("“\(label)”") })
        before()
        return perform("ui_press", ["id": String(line.drop { $0 != "[" }.dropFirst().prefix { $0 != "]" })], in: client)
    }

    func testTheAgentReadsAndPresses() throws {
        let done = Node(.button, "Done")
        let client = Client(Node(.staticText, "Notifications"), done)
        XCTAssertTrue(try outline(client).contains("text “Notifications”"))
        let result = try press("Done", in: client).get()
        XCTAssertEqual(result["done"] as? String, "pressed")
        XCTAssertEqual((result["screen_after"] as? [String: Any])?["elements"] as? Int, 2)
        XCTAssertEqual(done.presses, 1)
        XCTAssertEqual(client.questions, 0)
    }

    func testMoneyIsRefusedAndDeletingIsAsked() throws {
        let buy = Node(.button, "Buy Stars"), delete = Node(.button, "Delete Chat")
        let client = Client(buy, delete)
        XCTAssertThrowsError(try press("Buy Stars", in: client).get())
        XCTAssertEqual(client.questions, 0)
        client.approves = false
        XCTAssertThrowsError(try press("Delete Chat", in: client).get())
        XCTAssertEqual(client.questions, 1)
        XCTAssertEqual(buy.presses + delete.presses, 0)
        client.approves = true
        XCTAssertNoThrow(try press("Delete Chat", in: client).get())
        XCTAssertEqual(client.questions, 2)
        XCTAssertEqual(delete.presses, 1)
    }

    func testTheAssistantItselfIsNeitherReadNorPressed() throws {
        let allow = Node(.button, "Allow"), panel = Node(.group, children: [allow])
        let client = Client(Node(.button, "Done"), panel)
        XCTAssertThrowsError(try press("Allow", in: client) { client.roots.excluded = [panel] }.get())
        XCTAssertEqual(allow.presses, 0)
        XCTAssertFalse(try outline(client).contains("Allow"))
    }

    func testALockedClientIsNeitherReadNorPressed() throws {
        let done = Node(.button, "Done")
        let client = Client(done)
        XCTAssertThrowsError(try press("Done", in: client) { client.roots.locked = true }.get())
        XCTAssertEqual(done.presses, 0)
        XCTAssertThrowsError(try outline(client))
    }

    func testPasswordsAndProtectedScreensAreNeitherReadNorPressed() throws {
        let password = Node(.staticText, "Password", value: "hunter2", isSecure: true)
        let client = Client(password, Node(.button, "Done"))
        XCTAssertFalse(try outline(client).contains("hunter2"))
        XCTAssertThrowsError(try press("Password", in: client).get())
        XCTAssertEqual(password.presses, 0)
        XCTAssertFalse(try outline(Client(Node(.button, "Send"), screen: "WalletUI.WalletController")).contains("Send"))
    }

    func testLabeledControlsAreFullyAccessible() {
        XCTAssertNil(gap(Node(.staticText, "Notifications"), Node(.button, "Done"), Node(.checkBox, "Show previews")))
        XCTAssertTrue(LocalAgentUIControl.isFullyAccessible(Node(.link, "Help"), screen: []))
    }

    func testAnUnlabeledButtonBreaksCoverage() {
        XCTAssertEqual(gap(Node(.button, "Done"), Node(.button))?.hasPrefix("unlabelled button s"), true)
    }

    func testTextOnlyIsNotADropTarget() {
        XCTAssertEqual(gap(Node(.staticText, "Nothing to press here"), Node(.image, "Logo")), "no labelled controls")
    }

    func testProtectedScreensAndPasswordsAreNotFullyAccessible() {
        XCTAssertEqual(gap(Node(.button, "Send"), screen: "WalletUI.WalletController"), "protected protected")
        XCTAssertEqual(gap(Node(.button, "Done"), Node(.group, "Password", isSecure: true)), "protected secure_field")
    }

    func testOnlyNodesAreOnScreen() {
        XCTAssertEqual(LocalAgentUIControl.coverageGap(NSObject(), screen: []), "not on screen")
    }
}
