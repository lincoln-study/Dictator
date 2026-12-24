import XCTest
import Foundation
import PlatformServices
@testable import LocalAgent

private final class Flag {
    private let lock = NSLock()
    private var events = 0

    func hit() {
        lock.lock()
        events += 1
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

private func eventually(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        usleep(5000)
    }
    return condition()
}

final class LocalAgentSocketWatcherTests: LocalAgentTestCase {
    private var root: String!

    override func setUp() {
        super.setUp()
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("la-watch-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
        super.tearDown()
    }

    func testReportsTheSocketAppearingAndDisappearing() {
        let path = (root as NSString).appendingPathComponent("agent.sock")
        let present = Flag()
        let absent = Flag()
        let watcher = LocalAgentSocketWatcher(path: path, changed: {
            if LocalAgentSocketWatcher.isSocket(path) {
                present.hit()
            } else {
                absent.hit()
            }
        })
        watcher.start()
        XCTAssertTrue(eventually { absent.count == 1 })
        XCTAssertEqual(watcher.watchedDirectory, root)
        let server = TestSocket.listening(at: path, backlog: 4)
        XCTAssertTrue(eventually { present.count >= 1 })
        close(server)
        unlink(path)
        XCTAssertTrue(eventually { absent.count >= 2 })
        let again = TestSocket.listening(at: path, backlog: 4)
        defer {
            close(again)
            unlink(path)
        }
        XCTAssertTrue(eventually { present.count >= 2 })
        watcher.cancel()
    }

    func testWatchesTheNearestExistingDirectoryUntilTheSocketDirectoryAppears() throws {
        let directory = (root as NSString).appendingPathComponent("AH/n")
        let path = (directory as NSString).appendingPathComponent("agent.sock")
        let present = Flag()
        let watcher = LocalAgentSocketWatcher(path: path, changed: {
            if LocalAgentSocketWatcher.isSocket(path) {
                present.hit()
            }
        })
        watcher.start()
        XCTAssertTrue(eventually { watcher.watchedDirectory == self.root })
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        XCTAssertTrue(eventually { watcher.watchedDirectory == directory })
        let server = TestSocket.listening(at: path, backlog: 4)
        defer {
            close(server)
            unlink(path)
        }
        XCTAssertTrue(eventually { present.count >= 1 })
        watcher.cancel()
    }

    func testFollowsASocketDirectoryThatIsRemovedAndCreatedAgain() throws {
        let directory = (root as NSString).appendingPathComponent("AgentHarness")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = (directory as NSString).appendingPathComponent("agent.sock")
        let present = Flag()
        let watcher = LocalAgentSocketWatcher(path: path, changed: {
            if LocalAgentSocketWatcher.isSocket(path) {
                present.hit()
            }
        })
        watcher.start()
        XCTAssertTrue(eventually { watcher.watchedDirectory == directory })
        try FileManager.default.removeItem(atPath: directory)
        XCTAssertTrue(eventually { watcher.watchedDirectory == self.root })
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        XCTAssertTrue(eventually { watcher.watchedDirectory == directory })
        let server = TestSocket.listening(at: path, backlog: 4)
        defer {
            close(server)
            unlink(path)
        }
        XCTAssertTrue(eventually { present.count >= 1 })
        watcher.cancel()
    }

    func testFollowsASocketDirectoryThatIsRenamedAndMadeAgain() throws {
        let directory = (root as NSString).appendingPathComponent("AgentHarness")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = (directory as NSString).appendingPathComponent("agent.sock")
        let present = Flag()
        let watcher = LocalAgentSocketWatcher(path: path, changed: {
            if LocalAgentSocketWatcher.isSocket(path) {
                present.hit()
            }
        })
        watcher.start()
        XCTAssertTrue(eventually { watcher.watchedDirectory == directory })
        try FileManager.default.moveItem(atPath: directory, toPath: directory + "-old")
        XCTAssertTrue(eventually { watcher.watchedDirectory == self.root })
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        XCTAssertTrue(eventually { watcher.watchedDirectory == directory })
        let server = TestSocket.listening(at: path, backlog: 4)
        defer {
            close(server)
            unlink(path)
        }
        XCTAssertTrue(eventually { present.count >= 1 })
        watcher.cancel()
    }

    func testFollowsASocketDirectoryThatIsReplacedAtOnce() throws {
        let directory = (root as NSString).appendingPathComponent("AgentHarness")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = (directory as NSString).appendingPathComponent("agent.sock")
        let present = Flag()
        let watcher = LocalAgentSocketWatcher(path: path, changed: {
            if LocalAgentSocketWatcher.isSocket(path) {
                present.hit()
            }
        })
        watcher.start()
        XCTAssertTrue(eventually { watcher.watchedDirectory == directory })
        var servers: [Int32] = []
        defer { servers.forEach { close($0) } }
        for round in 1 ... 20 {
            try FileManager.default.removeItem(atPath: directory)
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            usleep(20_000)
            let seen = present.count
            servers.append(TestSocket.listening(at: path, backlog: 4))
            XCTAssertTrue(eventually(2) { present.count > seen }, "round \(round)")
        }
        watcher.cancel()
    }

    func testIsQuietWhileNothingChangesAndAfterCancel() {
        let path = (root as NSString).appendingPathComponent("agent.sock")
        let events = Flag()
        let watcher = LocalAgentSocketWatcher(path: path, changed: {
            events.hit()
        })
        watcher.start()
        XCTAssertTrue(eventually { events.count == 1 })
        usleep(300_000)
        XCTAssertEqual(events.count, 1)
        watcher.cancel()
        XCTAssertTrue(eventually { watcher.watchedDirectory == nil })
        let server = TestSocket.listening(at: path, backlog: 4)
        defer {
            close(server)
            unlink(path)
        }
        usleep(200_000)
        XCTAssertEqual(events.count, 1)
    }

    func testAWatcherThatIsDroppedStopsWatching() {
        let path = (root as NSString).appendingPathComponent("agent.sock")
        let events = Flag()
        weak var weakWatcher: LocalAgentSocketWatcher?
        autoreleasepool {
            let watcher = LocalAgentSocketWatcher(path: path, changed: {
                events.hit()
            })
            weakWatcher = watcher
            watcher.start()
            XCTAssertTrue(eventually { events.count == 1 })
        }
        XCTAssertTrue(eventually { weakWatcher == nil })
        let server = TestSocket.listening(at: path, backlog: 4)
        defer {
            close(server)
            unlink(path)
        }
        usleep(200_000)
        XCTAssertEqual(events.count, 1)
    }
}
