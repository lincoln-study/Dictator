import PlatformServices
import XCTest
@testable import AgentAccessibility

final class AXAgentPortableScreenTests: XCTestCase {
    private class Node: PlatformAccessibilityNode {
        var role: PlatformAccessibilityRole
        var label: String?
        var value: Any?
        var isElement = true
        var isSecure = false
        var isEnabled = true
        var isSelected = false
        var isFocused = false
        var screenFrame = CGRect.zero
        weak var container: AnyObject?
        var parent: Any? { container }
        var children: [Any]?
        var actions: [PlatformAccessibilityAction]?
        var commands: [PlatformAccessibilityCommand] = [.press]
        private(set) var presses = 0
        private(set) var focuses = 0

        init(_ role: PlatformAccessibilityRole = .group, _ label: String? = nil, value: Any? = nil, _ children: [Node] = []) {
            (self.role, self.label, self.value, self.children) = (role, label, value, children)
            children.forEach { $0.container = self }
        }

        func perform(_ command: PlatformAccessibilityCommand) -> Bool {
            presses += command == .press ? 1 : 0
            return true
        }

        func focusChanged(_ focused: Bool) { focuses += focused ? 1 : 0 }
    }

    private final class PasscodeNode: Node {}

    private var previous: PlatformServicing!
    private let engine = AXAgentEngine()

    override class func setUp() {
        super.setUp()
        EnglishCatalog.install()
    }

    override func setUp() {
        super.setUp()
        previous = Platform.current
        Platform.install(Platform.headless())
    }

    override func tearDown() {
        Platform.install(previous)
        super.tearDown()
    }

    private func screen(_ children: Node...) -> Node {
        let root = Node(.group, nil, children)
        root.isElement = false
        return root
    }

    private func outline(_ root: Node, screen: [String] = [], options: AXAgentOptions = AXAgentOptions()) -> [String] {
        engine.snapshot([AXAgentRoot(root, screen: screen)], options: options).nodes.map(\.line)
    }

    private func target(_ index: Int) throws -> AXAgentTarget { try engine.target("s\(engine.generation)e\(index)").get() }

    func testOutlineHasRolesStatesValuesAndIds() {
        let previews = Node(.checkBox, "Show previews", value: NSNumber(value: 1)), chosen = Node(.radioButton, "Never", value: NSNumber(value: 0))
        (chosen.isSelected, previews.isFocused) = (true, true)
        let send = Node(.button, "Mute")
        send.isEnabled = false
        let root = screen(Node(.staticText, value: "Notifications"), previews, chosen, send, Node(.slider, "Volume", value: 0.5), Node(.link, "Help"))
        XCTAssertEqual(outline(root), [
            "[s1e1] text “Notifications”",
            "[s1e2] checkbox “Show previews” (on, focused) {press, set_value}",
            "[s1e3] radio “Never” (off, selected) {press}",
            "[s1e4] button “Mute” (disabled)",
            "[s1e5] slider “Volume” = 0.5 {set_value}",
            "[s1e6] link “Help” {press}"
        ])
    }

    func testUnlabeledContainersCollapseAndRepeatedTextIsSkipped() {
        let chat = Node(.button, "Alice, online", [Node(.staticText, value: "Alice"), Node(.button, "Call")])
        XCTAssertEqual(outline(screen(Node(.group, nil, [Node(.group, nil, [chat])]), Node(.image))), ["[s1e1] button “Alice, online” {press}", "  [s1e2] button “Call” {press}"])
    }

    func testBudgetCapsNodesAndCharacters() {
        let root = Node(.group, nil, (0 ..< 500).map { Node(.button, "Button \($0)") })
        let capped = engine.snapshot([AXAgentRoot(root)], options: AXAgentOptions(maxNodes: 50))
        XCTAssertEqual(capped.nodes.count, 50)
        XCTAssertTrue(capped.truncated)
        let small = engine.snapshot([AXAgentRoot(root)], options: AXAgentOptions(maxNodes: 500, maxChars: 400))
        XCTAssertLessThanOrEqual(small.outline.count, 400)
        XCTAssertTrue(small.truncated)
    }

    func testAnEndlessTreeIsCutByDepthAndVisits() {
        let endless = Node(.group, "Again")
        endless.container = endless
        endless.children = [endless]
        let deep = engine.snapshot([AXAgentRoot(endless)])
        XCTAssertTrue(deep.truncated)
        XCTAssertEqual(deep.visited, 62)
        endless.children = [endless, endless]
        let wide = engine.snapshot([AXAgentRoot(endless)], options: AXAgentOptions(maxNodes: 10_000, maxChars: 10_000_000, maxVisits: 300))
        XCTAssertTrue(wide.truncated)
        XCTAssertLessThanOrEqual(wide.nodes.count, 300)
        XCTAssertNoThrow(try target(1))
    }

    func testStaleIdsAreRefused() throws {
        var button: Node? = Node(.button, "Mute")
        let root = screen()
        root.children = button.map { [$0] }
        _ = outline(root)
        XCTAssertNoThrow(try target(1))
        button?.role = .staticText
        guard case .failure(.stale) = engine.target("s1e1") else { return XCTFail("an element that became another one must be stale") }
        button?.role = .button
        _ = outline(root)
        guard case .failure(.stale) = engine.target("s1e1") else { return XCTFail("an id from an older snapshot must be stale") }
        root.children = nil
        button = nil
        guard case .failure(.stale) = engine.target("s2e1") else { return XCTFail("an element that is gone must be stale") }
    }

    func testPressActionsAndCheckBoxes() throws {
        let mute = Node(.button, "Mute"), previews = Node(.checkBox, "Previews", value: false), sealed = Node(.button, "Pin")
        var pinned = 0
        mute.actions = [PlatformAccessibilityAction("Pin") { pinned += 1; return true }, PlatformAccessibilityAction("Archive") { false }]
        sealed.commands = []
        XCTAssertEqual(outline(screen(mute, previews, sealed)).first, "[s1e1] button “Mute” {press, action: Pin, action: Archive}")
        let first = try target(1), second = try target(2)
        XCTAssertEqual(try engine.perform(.press, on: first).get(), "pressed")
        XCTAssertEqual(mute.presses, 1)
        XCTAssertEqual(try engine.perform(.action, on: first, name: "pin").get(), "performed Pin")
        XCTAssertEqual(pinned, 1)
        XCTAssertThrowsError(try engine.perform(.action, on: first, name: "Archive").get())
        XCTAssertThrowsError(try engine.perform(.action, on: first, name: "Delete").get())
        XCTAssertEqual(try engine.perform(.setValue, on: second, value: "off").get(), "already off")
        XCTAssertEqual(try engine.perform(.setValue, on: second, value: "on").get(), "turned on")
        XCTAssertEqual(previews.presses, 1)
        XCTAssertEqual(try engine.perform(.focus, on: second).get(), "focused")
        XCTAssertEqual(previews.focuses, 1)
        XCTAssertThrowsError(try engine.perform(.press, on: target(3)).get())
        XCTAssertEqual(sealed.presses, 0)
    }

    func testWhatANodeCannotDoIsRefused() throws {
        let volume = Node(.slider, "Volume", value: 0.5)
        _ = outline(screen(volume))
        let slider = try target(1)
        let results: [Result<String, AXAgentError>] = [engine.perform(.setValue, on: slider, value: "1"), engine.perform(.scroll, on: slider), engine.perform(.press, on: slider)]
        for result in results {
            guard case .failure(.unsupported) = result else { return XCTFail("a slider without a way to set it must refuse") }
        }
        XCTAssertEqual(volume.value as? Double, 0.5)
        XCTAssertEqual(volume.presses, 0)
    }

    func testProtectedScreensAndPasswordsAreNotRead() {
        let balance = screen(Node(.staticText, value: "Balance 120 TON"), Node(.button, "Send"))
        let wallet = engine.snapshot([AXAgentRoot(balance, screen: ["WalletUI.WalletController"])])
        XCTAssertEqual(wallet.nodes.map(\.role), ["protected"])
        XCTAssertFalse(wallet.outline.contains("120"))

        let lock = PasscodeNode(.group, "Enter it", [Node(.staticText, value: "hunter2")])
        let locked = engine.snapshot([AXAgentRoot(screen(lock))])
        XCTAssertEqual(locked.nodes.map(\.role), ["protected"])
        XCTAssertFalse(locked.outline.contains("hunter2"))

        let password = Node(.group, "Password", value: "hunter2")
        password.isSecure = true
        let form = engine.snapshot([AXAgentRoot(screen(password))])
        XCTAssertEqual(form.nodes.map(\.role), ["secure_field"])
        XCTAssertNotNil(form.nodes.first?.blocked)
        XCTAssertFalse(form.outline.contains("hunter2"))
    }

    func testDeniedControlsAreMarkedBlockedAndNamesAboveThemCount() throws {
        let nodes = engine.snapshot([AXAgentRoot(screen(Node(.button, "Buy Stars"), Node(.button, "Mute"), Node(.button, "Delete Chat")))]).nodes
        XCTAssertEqual(nodes.map { $0.blocked != nil }, [true, false, false])

        let button = Node(.button, "Mute")
        let lock = PasscodeNode(.group, nil, [button])
        _ = outline(button)
        XCTAssertEqual(AXAgentSafety.classify(try target(1).info, action: .press).level, .deny)
        XCTAssertTrue(try target(1).isInside(lock))
        XCTAssertFalse(try target(1).isInside(Node()))
    }

    func testExcludedNodesAreLeftOut() {
        let own = Node(.group, "Assistant", [Node(.button, "Stop")])
        XCTAssertEqual(outline(screen(own, Node(.button, "Mute")), options: AXAgentOptions(excluded: [own])), ["[s1e1] button “Mute” {press}"])
    }

    func testOnlyNodesAreOnScreen() {
        XCTAssertTrue(AXAgentEngine.isOnScreen(Node()))
        XCTAssertFalse(AXAgentEngine.isOnScreen(NSObject()))
        XCTAssertTrue(engine.snapshot([AXAgentRoot(NSObject())]).nodes.isEmpty)
    }
}
