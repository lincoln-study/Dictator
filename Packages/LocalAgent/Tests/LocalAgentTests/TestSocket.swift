import Foundation
import XCTest

enum TestSocket {
    static func listening(at path: String, backlog: Int32) -> Int32 {
        let server = bound(to: path)
        listen(server, backlog: backlog)
        return server
    }

    static func bound(to path: String) -> Int32 {
        unlink(path)
        let server = make()
        XCTAssertEqual(withAddress(of: path) { bindSocket(server, $0, $1) }, 0)
        return server
    }

    static func listen(_ server: Int32, backlog: Int32) {
        XCTAssertEqual(listenOnSocket(server, backlog), 0)
    }

    static func connected(to path: String) -> Int32 {
        let client = make()
        XCTAssertEqual(withAddress(of: path) { connectSocket(client, $0, $1) }, 0)
        return client
    }

    static func answer(_ text: String, on client: Int32) {
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = text.withCString { write(client, $0, strlen($0)) }
        #else
        _ = text.withCString { send(client, $0, strlen($0), Int32(MSG_NOSIGNAL)) }
        #endif
    }

    private static func make() -> Int32 {
        #if canImport(Glibc)
        return socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        return socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
    }

    private static func withAddress(of path: String, _ call: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }
}

private func bindSocket(_ server: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
    return bind(server, address, length)
}

private func listenOnSocket(_ server: Int32, _ backlog: Int32) -> Int32 {
    return listen(server, backlog)
}

private func connectSocket(_ client: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
    return connect(client, address, length)
}
