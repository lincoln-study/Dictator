import Foundation
import PlatformServices

enum LocalAgentCompatibility {
    static var jsonWritingOptions: JSONSerialization.WritingOptions {
        var options: JSONSerialization.WritingOptions = [.sortedKeys]
        if #available(macOS 10.15, *) {
            options.insert(.withoutEscapingSlashes)
        }
        return options
    }

    static func mimeType(for name: String) -> String {
        return Platform.current.filePanels.mimeType(forExtension: (name as NSString).pathExtension) ?? "application/octet-stream"
    }

    static var groupFolder: URL? {
        #if canImport(Darwin)
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: LocalAgentClient.appGroup)
        #else
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent(LocalAgentClient.appGroup, isDirectory: true)
        #endif
    }
}

extension PlatformImage {
    func jpegData(quality: Double) -> Data? {
        return Platform.current.jpegData(Platform.current.nativeImage(self) ?? storage.identity, quality: quality, maximumPixelSize: nil)
    }
}

extension NSNumber {
    #if canImport(CoreGraphics)
    var isBoolean: Bool { CFGetTypeID(self) == CFBooleanGetTypeID() }
    #else
    var isBoolean: Bool { ["c", "B"].contains(String(cString: objCType)) }
    #endif
}
