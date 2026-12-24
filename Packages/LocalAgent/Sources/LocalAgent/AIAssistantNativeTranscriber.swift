import Foundation
import PlatformServices

public enum AIAssistantNativeTranscriber {
    public static var isSupported: Bool {
        return Platform.current.speech.transcribesFiles
    }

    public static func transcribe(url: URL, language: String, timeout: TimeInterval = 20) -> String? {
        return Platform.current.speech.transcribe(url: url, language: language, timeout: timeout)
    }
}
