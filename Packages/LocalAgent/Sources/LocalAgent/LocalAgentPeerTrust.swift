import Foundation
import PlatformServices

final class LocalAgentPeerTrust {
    static let shared = LocalAgentPeerTrust()
    static let maxEntries = 16
    static let lifetime: TimeInterval = 60

    struct Peer: Hashable {
        let pid: pid_t
        let pidVersion: UInt32
        let requirement: String
    }

    private let lock = NSLock()
    private let now: () -> TimeInterval
    private let makeRequirement: (String) -> PlatformCodeRequirement?
    private let check: (PlatformSocketPeer, PlatformCodeRequirement) -> Bool
    private var compiled: (text: String, requirement: PlatformCodeRequirement)?
    private var passed: [Peer: TimeInterval] = [:]
    private var checks = 0

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, makeRequirement: @escaping (String) -> PlatformCodeRequirement? = { Platform.current.codeSigning.requirement($0) }, check: @escaping (PlatformSocketPeer, PlatformCodeRequirement) -> Bool = { $1.isMet(by: $0) }) {
        self.now = now
        self.makeRequirement = makeRequirement
        self.check = check
    }

    var validityChecks: Int {
        lock.lock()
        defer { lock.unlock() }
        return checks
    }

    func peer(of fd: Int32, satisfies requirement: String) -> Bool {
        guard let peer = Platform.current.codeSigning.peer(ofSocket: fd) else {
            return false
        }
        return satisfies(peer, requirement: requirement)
    }

    func satisfies(_ socketPeer: PlatformSocketPeer, requirement: String) -> Bool {
        let peer = Peer(pid: socketPeer.processIdentifier, pidVersion: socketPeer.processVersion, requirement: requirement)
        let started = now()
        lock.lock()
        if peer.pid > 0, let since = passed[peer], started >= since, started - since < LocalAgentPeerTrust.lifetime {
            lock.unlock()
            return true
        }
        let compiledRequirement = compile(requirement)
        lock.unlock()
        guard let compiledRequirement else {
            return false
        }
        let valid = check(socketPeer, compiledRequirement)
        lock.lock()
        checks += 1
        if valid && peer.pid > 0 {
            if passed[peer] == nil && passed.count >= LocalAgentPeerTrust.maxEntries {
                passed.removeAll()
            }
            passed[peer] = started
        } else {
            passed.removeValue(forKey: peer)
        }
        lock.unlock()
        return valid
    }

    private func compile(_ text: String) -> PlatformCodeRequirement? {
        if let compiled, compiled.text == text {
            return compiled.requirement
        }
        guard let requirement = makeRequirement(text) else {
            return nil
        }
        compiled = (text, requirement)
        return requirement
    }
}
