import XCTest
@testable import LocalAgent

final class LocalAgentClientTests: LocalAgentTestCase {
    func testParsesReply() throws {
        let raw = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 17\r\nConnection: close\r\n\r\n{\"reply\":\"hello\"}".utf8)
        let (status, object) = try LocalAgentClient.parse(raw).get()
        XCTAssertEqual(status, 200)
        XCTAssertEqual(object["reply"] as? String, "hello")
    }

    func testMalformedResponse() {
        XCTAssertEqual(LocalAgentClient.parse(Data("garbage".utf8)).map { $0.0 }, .failure(.transport("malformed response")))
    }

    func testMissingSocketIsUnavailable() {
        let client = LocalAgentClient(socketPath: NSTemporaryDirectory() + "missing-\(UUID().uuidString).sock")
        XCTAssertFalse(client.isAvailable)
        XCTAssertEqual(client.send(chat: 1, text: "hi").map { _ in "" }, .failure(.unavailable))
        XCTAssertEqual(client.telegramBot(), .bot(nil))
    }

    func testTelegramBotOverUnixSocket() {
        let path = NSTemporaryDirectory() + "la-tgbot-\(getpid()).sock"
        let (server, done) = serveOnce(path, body: "{\"username\":\"@dictator_bot\",\"user_id\":77,\"inline\":true,\"paired\":true}")
        defer {
            close(server)
            unlink(path)
        }
        XCTAssertEqual(LocalAgentClient(socketPath: path).telegramBot(), .bot(LocalAgentTelegramBot(username: "dictator_bot", userId: 77, inline: true, paired: true)))
        wait(for: [done], timeout: 5)
    }

    func testRoundTripOverUnixSocket() throws {
        let path = NSTemporaryDirectory() + "la-\(getpid()).sock"
        let server = TestSocket.listening(at: path, backlog: 1)
        defer {
            close(server)
            unlink(path)
        }
        var received = ""
        let done = expectation(description: "served")
        DispatchQueue.global().async {
            let fd = accept(server, nil, nil)
            received = readMockHTTPRequest(from: fd)
            let body = "{\"reply\":\"pong\"}"
            TestSocket.answer("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)", on: fd)
            close(fd)
            done.fulfill()
        }
        let client = LocalAgentClient(socketPath: path)
        XCTAssertTrue(client.isAvailable)
        XCTAssertEqual(client.send(chat: 42, text: "ping").map { $0 }, .success("pong"))
        wait(for: [done], timeout: 5)
        XCTAssertTrue(received.hasPrefix("POST /v1/message HTTP/1.1"))
        XCTAssertTrue(received.contains("\"chat\":\"42\""))
        XCTAssertTrue(received.contains("\"text\":\"ping\""))
        XCTAssertFalse(received.contains("\"agent\""))
    }

    func testTextToAgentKeepsTheAccountAndQuestion() throws {
        let server = ScriptedAgentServer("ask")
        defer { server.stop() }
        server.serve([.answer(200, #"{"reply":"pong"}"#)])
        let client = LocalAgentClient(socketPath: server.path)
        XCTAssertEqual(client.send(chat: 42, text: "ping", agent: 7), .success("pong"))

        XCTAssertEqual(server.requests.count, 1)
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertTrue(request.hasPrefix("POST /v1/message HTTP/1.1"))
        let separator = try XCTUnwrap(request.range(of: "\r\n\r\n"))
        let data = Data(request[separator.upperBound...].utf8)
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(message["chat"] as? String, "42")
        XCTAssertEqual(message["agent"] as? Int, 7)
        XCTAssertEqual(message["text"] as? String, "ping")
    }

    func testMissingAgentDoesNotRetryWithTheDefaultAssistant() {
        let server = ScriptedAgentServer("gone")
        defer { server.stop() }
        server.serve([.answer(404, #"{"error":"This agent was removed."}"#)])
        let client = LocalAgentClient(socketPath: server.path)
        XCTAssertEqual(client.send(chat: 42, text: "ping", agent: 99), .failure(.agent("This agent was removed.")))
        XCTAssertEqual(server.requests.count, 1)
    }

    private func serveOnce(_ path: String, body: String, contentType: String = "application/json") -> (Int32, XCTestExpectation) {
        let server = TestSocket.listening(at: path, backlog: 1)
        let done = expectation(description: "served")
        DispatchQueue.global().async {
            let fd = accept(server, nil, nil)
            guard !readMockHTTPRequest(from: fd).isEmpty else {
                close(fd)
                done.fulfill()
                return
            }
            TestSocket.answer("HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)", on: fd)
            close(fd)
            done.fulfill()
        }
        return (server, done)
    }

    func testStreamDeliversTranscriptAndDeltas() {
        let path = NSTemporaryDirectory() + "la-stream-\(getpid()).sock"
        let lines = "{\"transcript\":\"hello there\"}\n{\"delta\":\"Hi\"}\n{\"delta\":\", you\"}\n{\"reply\":\"Hi, you\"}\n"
        let (server, done) = serveOnce(path, body: lines, contentType: "application/x-ndjson")
        defer {
            close(server)
            unlink(path)
        }
        var deltas: [String] = []
        var transcript: String?
        let result = LocalAgentClient(socketPath: path).stream(chat: 1, text: "", voice: Data([1, 2]), onTranscript: { transcript = $0 }, onDelta: { deltas.append($0) })
        wait(for: [done], timeout: 5)
        XCTAssertEqual(result, .success("Hi, you"))
        XCTAssertEqual(deltas, ["Hi", ", you"])
        XCTAssertEqual(transcript, "hello there")
    }

    func testStreamReportsAnErrorAfterPartialText() {
        let path = NSTemporaryDirectory() + "la-stream-err-\(getpid()).sock"
        let (server, done) = serveOnce(path, body: "{\"delta\":\"Par\"}\n{\"error\":\"connection to Hermes failed\"}\n", contentType: "application/x-ndjson")
        defer {
            close(server)
            unlink(path)
        }
        var deltas: [String] = []
        let result = LocalAgentClient(socketPath: path).stream(chat: 1, text: "x", onDelta: { deltas.append($0) })
        wait(for: [done], timeout: 5)
        XCTAssertEqual(deltas, ["Par"])
        XCTAssertEqual(result, .failure(.agent("connection to Hermes failed")))
    }

    func testStreamFallsBackToAPlainReply() {
        let path = NSTemporaryDirectory() + "la-stream-plain-\(getpid()).sock"
        let (server, done) = serveOnce(path, body: "{\"reply\":\"pong\"}")
        defer {
            close(server)
            unlink(path)
        }
        var deltas: [String] = []
        let result = LocalAgentClient(socketPath: path).stream(chat: 1, text: "ping", onDelta: { deltas.append($0) })
        wait(for: [done], timeout: 5)
        XCTAssertEqual(result, .success("pong"))
        XCTAssertTrue(deltas.isEmpty)
    }

    func testCommandsAreAnsweredOrPassedToTheModel() throws {
        for (body, expected) in [("{\"handled\":true,\"reply\":\"Model: x\"}", "Model: x"), ("{\"handled\":false}", nil)] as [(String, String?)] {
            let path = NSTemporaryDirectory() + "la-command-\(getpid()).sock"
            let (server, done) = serveOnce(path, body: body)
            let result = try LocalAgentClient(socketPath: path).command("/model").get()
            wait(for: [done], timeout: 5)
            close(server)
            unlink(path)
            XCTAssertEqual(result, expected)
        }
    }

    func testRefusesASocketNotServedByAgentHarness() {
        let path = NSTemporaryDirectory() + "la-peer-\(getpid()).sock"
        let (server, done) = serveOnce(path, body: "{\"reply\":\"spoofed\"}")
        defer {
            close(server)
            unlink(path)
        }
        let client = LocalAgentClient(socketPath: path, requirement: "identifier \"org.telegram.agent-harness\" and anchor apple generic")
        XCTAssertEqual(client.send(chat: 1, text: "hi").map { $0 }, .failure(.transport("the agent socket is not served by Dictator")))
        wait(for: [done], timeout: 5)
    }

    func testASocketThatClosesWhileTheRequestIsWrittenIsATransportFailure() {
        let path = NSTemporaryDirectory() + "la-closed-\(getpid()).sock"
        let server = TestSocket.listening(at: path, backlog: 1)
        defer {
            close(server)
            unlink(path)
        }
        let done = expectation(description: "closed")
        DispatchQueue.global().async {
            for _ in 0 ..< 3 {
                close(accept(server, nil, nil))
            }
            done.fulfill()
        }
        let client = LocalAgentClient(socketPath: path)
        for _ in 0 ..< 3 {
            XCTAssertEqual(client.send(chat: 1, text: String(repeating: "a", count: 4 << 20)), .failure(.transport("write failed")))
        }
        wait(for: [done], timeout: 5)
    }

    func testActionCarriesTheHarnessPolicy() throws {
        let path = NSTemporaryDirectory() + "la-policy-\(getpid()).sock"
        let (server, done) = serveOnce(path, body: "{\"id\":\"a1\",\"action\":\"read_messages\",\"params\":{\"chat\":\"1\"},\"permissions\":{\"fullAccess\":false,\"actions\":{\"read_messages\":\"deny\"},\"blockedChats\":[\"@bank\"]}}")
        defer {
            close(server)
            unlink(path)
        }
        let request = try XCTUnwrap(try LocalAgentClient(socketPath: path, requirement: nil).nextAction(wait: 1).get())
        wait(for: [done], timeout: 5)
        XCTAssertEqual(request.permissions?.rule(for: "read_messages"), .deny)
        XCTAssertEqual(request.permissions?.blockedChats, ["@bank"])
        XCTAssertEqual(request.permissions?.rule(for: "list_chats"), .allow)
    }

    func testBrokenPolicyFailsClosedAndFullAccessIsHonoured() {
        XCTAssertFalse(LocalAgentPermissions.decode("nonsense").enabled)
        XCTAssertFalse(LocalAgentPermissions.decode(["maxMessages": "many"]).enabled)
        XCTAssertEqual(LocalAgentPermissions.decode(["actions": ["read_messages": "confirm"]]).rule(for: "read_messages"), .confirm)
        XCTAssertEqual(LocalAgentPermissions.decode(["fullAccess": true, "actions": ["read_messages": "confirm"]]).rule(for: "read_messages"), .confirm, "an \"on\" from before Full Access sent without asking is not carried over")
        var chosen = LocalAgentPermissions.decode(["version": 2, "fullAccess": true, "actions": ["read_messages": "confirm", "send_message": "confirm"]])
        chosen.lockdown = false
        XCTAssertEqual(chosen.rule(for: "read_messages"), .allow)
        XCTAssertEqual(chosen.rule(for: "send_message"), .allow)
        XCTAssertEqual(LocalAgentPermissions.decode(["fullAccess": false, "actions": ["send_message": "confirm"]]).rule(for: "send_message"), .confirm)
    }

    func testDefaultSocketCandidatesOutsideTheSandbox() {
        guard ProcessInfo.processInfo.environment["AGENT_HARNESS_HOME"] == nil else { return }
        XCTAssertTrue(LocalAgentClient.socketCandidates.first?.hasSuffix("Library/Application Support/AgentHarness/agent.sock") ?? false, "\(LocalAgentClient.socketCandidates)")
    }
}

final class LocalAgentWorkspaceDatesTests: LocalAgentTestCase {
    func testSharedDateParserPreservesWorkspaceRowsAndOptionalDates() throws {
        let baseline: [String: Any] = ["id": 1, "name": "Sample", "title": "Sample", "kind": "schedule", "event": "before_send"]
        let offset = "1970-01-02T03:00:00+03:00"
        let dated = baseline.merging(["created": offset, "next_run": offset, "last_run": offset]) { $1 }
        let invalid = baseline.merging(["created": "invalid", "next_run": "invalid", "last_run": NSNull()]) { $1 }
        let wrongType = baseline.merging(["created": NSNull(), "next_run": 10, "last_run": []]) { $1 }
        let rows = [dated, invalid, baseline, wrongType, [:]]
        let expected: [Date?] = [Date(timeIntervalSince1970: 86_400), nil, nil, nil]
        let formatter = ISO8601DateFormatter()
        let agents = rows.compactMap { LocalAgentCustomAgent($0, using: formatter) }
        let groups = rows.compactMap { LocalAgentGroup($0, using: formatter) }
        let automations = rows.compactMap { LocalAgentAutomation($0, using: formatter) }
        let hooks = rows.compactMap { LocalAgentHook($0, using: formatter) }
        let appHooks = rows.compactMap { LocalAgentAppHook($0, using: formatter) }
        XCTAssertEqual(agents, rows.compactMap(LocalAgentCustomAgent.init))
        XCTAssertEqual(groups, rows.compactMap(LocalAgentGroup.init))
        XCTAssertEqual(automations, rows.compactMap(LocalAgentAutomation.init))
        XCTAssertEqual(hooks, rows.compactMap(LocalAgentHook.init))
        XCTAssertEqual(appHooks, rows.compactMap(LocalAgentAppHook.init))
        XCTAssertEqual(agents.map(\.created), expected)
        XCTAssertEqual(groups.map(\.created), expected)
        XCTAssertEqual(automations.map(\.nextRun), expected)
        XCTAssertEqual(hooks.map(\.lastRun), expected)
        XCTAssertEqual(appHooks.map(\.created), expected)

        let hookRow = dated.merging(["type": "hook"]) { $1 }
        let routineRows = [dated, hookRow, invalid]
        let routines = routineRows.compactMap { LocalAgentRoutine($0, using: formatter) }
        XCTAssertEqual(routines, routineRows.compactMap(LocalAgentRoutine.init))
        XCTAssertEqual(routines, [.automation(try XCTUnwrap(automations.first)), .hook(try XCTUnwrap(hooks.first)), .automation(try XCTUnwrap(automations.dropFirst().first))])
    }

    func testMissingDatesDoNotCreateAFormatter() {
        let row: [String: Any] = ["id": 1, "name": "Sample", "title": "Sample", "kind": "schedule", "event": "before_send"]
        var creations = 0
        func makeFormatter() -> ISO8601DateFormatter {
            creations += 1
            return ISO8601DateFormatter()
        }
        lazy var formatter = makeFormatter()
        XCTAssertNotNil(LocalAgentCustomAgent(row, using: formatter))
        XCTAssertNotNil(LocalAgentGroup(row, using: formatter))
        XCTAssertNotNil(LocalAgentAutomation(row, using: formatter))
        XCTAssertNotNil(LocalAgentHook(row, using: formatter))
        XCTAssertNotNil(LocalAgentAppHook(row, using: formatter))
        XCTAssertNotNil(LocalAgentRoutine(row, using: formatter))
        XCTAssertEqual(creations, 0)
    }
}
