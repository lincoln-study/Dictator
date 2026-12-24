import XCTest
import Foundation
import PlatformServices
#if canImport(Security)
import Security
#endif
@testable import LocalAgent

#if canImport(Security)
private func ownDesignatedRequirement() -> String? {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code else {
        return nil
    }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
        return nil
    }
    var requirement: SecRequirement?
    guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement else {
        return nil
    }
    var text: CFString?
    guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else {
        return nil
    }
    return text as String
}
#endif

private func peer(pid: Int32, pidVersion: UInt32) -> PlatformSocketPeer {
    return PlatformSocketPeer(processIdentifier: pid, processVersion: pidVersion, token: Data())
}

private final class NamedRequirement: PlatformCodeRequirement {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    func isMet(by peer: PlatformSocketPeer) -> Bool {
        return false
    }
}

private final class Clock {
    var now: TimeInterval = 1000
}

final class LocalAgentPeerTrustTests: LocalAgentTestCase {
    private let requirement = "identifier \"org.telegram.agent-harness\" and anchor apple generic"

    func testAPassedPeerIsCheckedOncePerProcessInstance() {
        var calls = 0
        let trust = LocalAgentPeerTrust(makeRequirement: NamedRequirement.init, check: { _, _ in
            calls += 1
            return true
        })
        for _ in 0 ..< 100 {
            XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(trust.validityChecks, 1)
    }

    func testAFailedPeerIsCheckedEveryTimeAndNeverTrusted() {
        var calls = 0
        let trust = LocalAgentPeerTrust(makeRequirement: NamedRequirement.init, check: { _, _ in
            calls += 1
            return false
        })
        for _ in 0 ..< 50 {
            XCTAssertFalse(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        }
        XCTAssertEqual(calls, 50)
    }

    func testAFailureDropsAnEarlierPass() {
        var verdict = true
        var calls = 0
        let clock = Clock()
        let trust = LocalAgentPeerTrust(now: { clock.now }, makeRequirement: NamedRequirement.init, check: { _, _ in
            calls += 1
            return verdict
        })
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        verdict = false
        clock.now += LocalAgentPeerTrust.lifetime
        XCTAssertFalse(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        verdict = true
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        verdict = false
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        XCTAssertEqual(calls, 3)
    }

    func testANewProcessInstanceOrRequirementIsCheckedAgain() {
        var calls = 0
        let trust = LocalAgentPeerTrust(makeRequirement: NamedRequirement.init, check: { _, _ in
            calls += 1
            return true
        })
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 8), requirement: requirement))
        XCTAssertTrue(trust.satisfies(peer(pid: 401, pidVersion: 8), requirement: requirement))
        XCTAssertTrue(trust.satisfies(peer(pid: 401, pidVersion: 8), requirement: "anchor apple"))
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        XCTAssertEqual(calls, 4)
    }

    func testAPassExpiresAfterItsLifetime() {
        var calls = 0
        let clock = Clock()
        let trust = LocalAgentPeerTrust(now: { clock.now }, makeRequirement: NamedRequirement.init, check: { _, _ in
            calls += 1
            return true
        })
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        clock.now += LocalAgentPeerTrust.lifetime - 1
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        XCTAssertEqual(calls, 1)
        clock.now += 1
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        XCTAssertEqual(calls, 2)
        clock.now -= 10
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: requirement))
        XCTAssertEqual(calls, 3, "a clock that went back is not trusted")
    }

    func testAnUnknownPidIsNeverCached() {
        var calls = 0
        let trust = LocalAgentPeerTrust(makeRequirement: NamedRequirement.init, check: { _, _ in
            calls += 1
            return true
        })
        _ = trust.satisfies(peer(pid: 0, pidVersion: 0), requirement: requirement)
        _ = trust.satisfies(peer(pid: 0, pidVersion: 0), requirement: requirement)
        XCTAssertEqual(calls, 2)
    }

    func testTheCacheStaysBounded() {
        var calls = 0
        let trust = LocalAgentPeerTrust(makeRequirement: NamedRequirement.init, check: { _, _ in
            calls += 1
            return true
        })
        for pid in 0 ..< Int32(LocalAgentPeerTrust.maxEntries * 3) {
            _ = trust.satisfies(peer(pid: 1000 + pid, pidVersion: 1), requirement: requirement)
        }
        XCTAssertEqual(calls, LocalAgentPeerTrust.maxEntries * 3)
        _ = trust.satisfies(peer(pid: 1000 + Int32(LocalAgentPeerTrust.maxEntries * 3 - 1), pidVersion: 1), requirement: requirement)
        XCTAssertEqual(calls, LocalAgentPeerTrust.maxEntries * 3)
    }

    func testAMalformedRequirementFailsWithoutAValidityCheck() {
        var calls = 0
        let trust = LocalAgentPeerTrust(check: { _, _ in
            calls += 1
            return true
        })
        XCTAssertFalse(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: "not a requirement ((("))
        XCTAssertEqual(calls, 0)
    }

    func testAPeerIsCheckedAgainstTheRequirementItWasAskedFor() {
        var made: [String] = []
        var checked: [String] = []
        let trust = LocalAgentPeerTrust(makeRequirement: { text in
            made.append(text)
            return text.isEmpty ? nil : NamedRequirement(text)
        }, check: { peer, requirement in
            checked.append("\(peer.processIdentifier) \((requirement as? NamedRequirement)?.text ?? "")")
            return peer.processIdentifier == 400
        })
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: "first"))
        XCTAssertFalse(trust.satisfies(peer(pid: 401, pidVersion: 7), requirement: "first"))
        XCTAssertFalse(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: ""))
        XCTAssertFalse(trust.satisfies(peer(pid: 401, pidVersion: 7), requirement: "second"))
        XCTAssertTrue(trust.satisfies(peer(pid: 400, pidVersion: 7), requirement: "first"))
        XCTAssertEqual(made, ["first", "", "second"])
        XCTAssertEqual(checked, ["400 first", "401 first", "401 second"])
    }

    func testNobodyPassesWhereCodeHasNoSignature() {
        let codeSigning = Platform.headless().codeSigning
        let trust = LocalAgentPeerTrust(makeRequirement: { codeSigning.requirement($0) }, check: { _, _ in true })
        for text in [requirement, "anchor apple", ""] {
            XCTAssertFalse(trust.satisfies(peer(pid: getpid(), pidVersion: 7), requirement: text))
        }
        XCTAssertEqual(trust.validityChecks, 0)
    }

    func testAPeerThatCannotBeReadIsNotTrusted() {
        XCTAssertFalse(LocalAgentPeerTrust(makeRequirement: NamedRequirement.init, check: { _, _ in true }).peer(of: -1, satisfies: requirement))
    }

    #if canImport(Security)
    func testARealSocketPeerIsValidatedOnceAndARefusedOneEveryTime() throws {
        let passing = try XCTUnwrap(ownDesignatedRequirement())
        let path = NSTemporaryDirectory() + "la-trust-\(getpid()).sock"
        let server = TestSocket.listening(at: path, backlog: 16)
        defer {
            close(server)
            unlink(path)
        }
        let trust = LocalAgentPeerTrust()
        let requests = 40
        for _ in 0 ..< requests {
            let fd = TestSocket.connected(to: path)
            XCTAssertTrue(trust.peer(of: fd, satisfies: passing))
            close(fd)
            let accepted = accept(server, nil, nil)
            close(accepted)
        }
        XCTAssertEqual(trust.validityChecks, 1)

        for _ in 0 ..< 5 {
            let fd = TestSocket.connected(to: path)
            XCTAssertFalse(trust.peer(of: fd, satisfies: requirement))
            close(fd)
            let accepted = accept(server, nil, nil)
            close(accepted)
        }
        XCTAssertEqual(trust.validityChecks, 6)
    }
    #else
    func testARealSocketPeerIsKnownButNeverTrusted() throws {
        let path = NSTemporaryDirectory() + "la-trust-\(getpid()).sock"
        let server = TestSocket.listening(at: path, backlog: 16)
        let fd = TestSocket.connected(to: path)
        let saved = LocalAgentClient.serverRequirement
        defer {
            LocalAgentClient.serverRequirement = saved
            close(fd)
            close(server)
            unlink(path)
        }
        XCTAssertEqual(Platform.current.codeSigning.peer(ofSocket: fd)?.processIdentifier, getpid())
        let trust = LocalAgentPeerTrust()
        for text in [requirement, "anchor apple", ""] {
            LocalAgentClient.serverRequirement = text
            XCTAssertFalse(trust.peer(of: fd, satisfies: text))
            XCTAssertFalse(LocalAgentDuckEndpoint.isDictator(fd))
        }
        XCTAssertEqual(trust.validityChecks, 0)
    }
    #endif
}
