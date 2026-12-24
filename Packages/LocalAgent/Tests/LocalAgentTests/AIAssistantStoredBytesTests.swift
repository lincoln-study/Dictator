import PlatformServices
import XCTest
@testable import LocalAgent

final class AIAssistantStoredBytesTests: LocalAgentTestCase {
    private func bytes(_ count: Int) -> Data {
        return Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0) })
    }

    func testFilesSealedWithOpenSSLOpenOnlyUnchanged() throws {
        let directory = AIAssistantTestStorage.configure(FileManager.default.temporaryDirectory.appendingPathComponent("assistant-bytes-\(UUID().uuidString)", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        AIAssistantEncryptedStorage.waitForMigrations()
        let file = directory.appendingPathComponent("account-1/ai-assistant/history.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let files: [(Int, String)] = [
            (0, "VEdBU1NJU1RFTkMwMDAwMDFAQUJDREVGR0hJSktMTU5PboNuk/NtvLkWlV+bMZ0Pb4GXYrnJZPcZADiRc/Npbo8/kh/14SMkHXbAIMPGhJNB"),
            (1, "VEdBU1NJU1RFTkMwMDAwMDFAQUJDREVGR0hJSktMTU5P1oE7Y0C96mIjaFwlfDko1QR8pcDm5/AKllK1hignROAgijdtwHVXrbu0X3fdIHhF"),
            (16, "VEdBU1NJU1RFTkMwMDAwMDFAQUJDREVGR0hJSktMTU5PbZ0gQx6W8xANKS356CemDYM+mZM8Ejfbnv3pAIEPTdbkeZEesgUwEkRTbLexx3YoESCVmKlOzKmvrx+JIyBWeA=="),
            (33, "VEdBU1NJU1RFTkMwMDAwMDFAQUJDREVGR0hJSktMTU5PbZ0gQx6W8xANKS356CemDff0aBnSHkmBjLZwq5+TMZE7daesKQVjPUQLP3ZZ3+4jIO6YOpkubSqeiQlpIXVGGW7vXLA/acURzmmtyDSdhio="),
            (0, "VEdBU1NJU1RFTkMwMDAwMDJAQUJDREVGR0hJSktMTU5PboNuk/NtvLkWlV+bMZ0Pb4xTjLeY0dMF1DKAm9GI704vMWBqQb5moWBDKXZtxFOz"),
            (15, "VEdBU1NJU1RFTkMwMDAwMDJAQUJDREVGR0hJSktMTU5PF+G0dSUy+t641vAti/7rqdJWhDsSXbKlpn39+J6QsGfDqGHOHop7V9Y7N1h5z+Zn"),
            (17, "VEdBU1NJU1RFTkMwMDAwMDJAQUJDREVGR0hJSktMTU5PbZ0gQx6W8xANKS356CemDXON0npLSyL3vhiAKhgBoc+rwiw2FqEAo7/4R2tthMugD6eb1LEjpf6OLEKTaLL7zQ=="),
            (33, "VEdBU1NJU1RFTkMwMDAwMDJAQUJDREVGR0hJSktMTU5PbZ0gQx6W8xANKS356CemDff0aBnSHkmBjLZwq5+TMZE7daesKQVjPUQLP3ZZ3+4jRULIYnsrEx4azAxB2HG6ui6zW0/xdc/6KE4xni6TPwk="),
        ]
        for (count, text) in files {
            let sealed = try XCTUnwrap(Data(base64Encoded: text))
            try sealed.write(to: file)
            XCTAssertEqual(try AIAssistantEncryptedStorage.read(from: file), bytes(count))
            for index in 8 ..< sealed.count {
                var changed = sealed
                changed[index] ^= 1 << UInt8(index % 8)
                try changed.write(to: file)
                XCTAssertThrowsError(try AIAssistantEncryptedStorage.read(from: file), "\(count) bytes, byte \(index)")
                try sealed.prefix(index).write(to: file)
                XCTAssertThrowsError(try AIAssistantEncryptedStorage.read(from: file), "\(count) bytes, first \(index)")
            }
        }
    }

    func testBlockCiphersGiveTheBytesOfOpenSSL() throws {
        let ciphers: [PlatformBlockCipher] = [AIAssistantBlockCipher()] + [Platform.current.blockCipher].compactMap { $0 }
        let key = bytes(32), vector = Data(100 ..< 116)
        let secrets: [(Int, String)] = [
            (0, "95X26IAv0VGgIaQRUNSraQ=="),
            (1, "J8ecI/PIUGUhGJmVDtT55g=="),
            (15, "H2G+I5xdDKvlaTdCVtwYag=="),
            (16, "G03RMqTIQKMpMWSfCOnAQphbH7XnTiwOCxGyK5wKuh0="),
            (17, "G03RMqTIQKMpMWSfCOnAQhG1A2UQr3a1KWhuLxPR/oc="),
        ]
        for (count, text) in secrets {
            let secret = try XCTUnwrap(Data(base64Encoded: text))
            for cipher in ciphers {
                XCTAssertEqual(cipher.encrypt(bytes(count), key: key, vector: vector), secret)
                XCTAssertEqual(cipher.decrypt(secret, key: key, vector: vector), bytes(count))
                XCTAssertNil(cipher.decrypt(secret.dropLast(), key: key, vector: vector))
                XCTAssertNil(cipher.encrypt(bytes(count), key: bytes(31), vector: vector))
                XCTAssertNil(cipher.decrypt(secret, key: key, vector: vector.dropLast()))
            }
        }
    }

    func testEveryByteOfThePaddingCounts() throws {
        let cipher = AIAssistantBlockCipher(), key = bytes(32), vector = bytes(16)
        XCTAssertNil(cipher.decrypt(Data(), key: key, vector: vector))
        let secret = try XCTUnwrap(cipher.encrypt(Data(), key: key, vector: vector))
        for last in 0 ... 255 {
            for wrong in 0 ... 15 {
                var block = [UInt8](repeating: UInt8(last), count: 16)
                block[wrong] = wrong == 15 ? UInt8(last) : ~UInt8(last)
                let changed = Data(zip(vector, block).map { $0 ^ 16 ^ $1 })
                let valid = (1 ... 16).contains(last) && (wrong == 15 || wrong < 16 - last)
                XCTAssertEqual(cipher.decrypt(secret, key: key, vector: changed), valid ? Data(block.dropLast(last)) : nil, "\(last), byte \(wrong)")
            }
        }
    }
}
