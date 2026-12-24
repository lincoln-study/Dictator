import Foundation
import PlatformServices

public enum LocalAgentLanguages {
    private static let aliases: [String: String] = ["nb": "no", "iw": "he", "fil": "tl", "jv": "jw"]

    public static func whisperCode(_ identifier: String) -> String? {
        let base = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? ""
        guard (2 ... 3).contains(base.count), base.allSatisfy({ $0.isLetter && $0.isASCII }) else {
            return nil
        }
        return aliases[base] ?? base
    }

    public static func candidates(preferred: [String] = Locale.preferredLanguages, keyboards: [String] = keyboardLanguages()) -> [String] {
        var result: [String] = []
        for identifier in preferred + keyboards {
            if let code = whisperCode(identifier), !result.contains(code) {
                result.append(code)
            }
        }
        return result
    }

    private static let cacheLock = NSLock()
    private static var cachedKeyboards: [String] = []

    public static func keyboardLanguages() -> [String] {
        guard Thread.isMainThread else {
            cacheLock.lock()
            defer { cacheLock.unlock() }
            return cachedKeyboards
        }
        let result = Platform.current.input.typingLanguages
        cacheLock.lock()
        cachedKeyboards = result
        cacheLock.unlock()
        return result
    }
}
