import ContentDigest
import Foundation
import PlatformServices

final class AIAssistantBlockCipher: PlatformBlockCipher {
    func encrypt(_ data: Data, key: Data, vector: Data) -> Data? {
        guard key.count == AES256.keyLength, vector.count == AES256.blockLength else {
            return nil
        }
        let padding = AES256.blockLength - data.count % AES256.blockLength
        let padded = [UInt8](data) + [UInt8](repeating: UInt8(padding), count: padding)
        return Data(AES256BlockChain(key: [UInt8](key)).encrypt(padded, vector: [UInt8](vector)))
    }

    func decrypt(_ data: Data, key: Data, vector: Data) -> Data? {
        guard key.count == AES256.keyLength, vector.count == AES256.blockLength, !data.isEmpty, data.count % AES256.blockLength == 0 else {
            return nil
        }
        let padded = AES256BlockChain(key: [UInt8](key)).decrypt([UInt8](data), vector: [UInt8](vector))
        let padding = Int(padded[padded.count - 1])
        var difference = ((padding - 1) | (AES256.blockLength - padding)) >> 8
        for index in 0 ..< AES256.blockLength {
            difference |= (Int(padded[padded.count - 1 - index]) ^ padding) & ((index - padding) >> 8)
        }
        guard difference == 0 else {
            return nil
        }
        return Data(padded.dropLast(padding))
    }
}
