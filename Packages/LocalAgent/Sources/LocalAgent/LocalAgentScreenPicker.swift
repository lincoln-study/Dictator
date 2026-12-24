import Foundation

public struct LocalAgentVisibleScreen {
    public enum Kind: String {
        case modal
        case screen
        case embedded
        case module
    }

    public var id: String
    public var title: String
    public var kind: Kind
    public var frame: CGRect
    public var locked: Bool
    public var overridden: Bool
    public var chrome: Bool
    public var parent: String?
    public var changeable: Bool
    public var focused: Bool
    public var underPointer: Bool
    public var inTopPane: Bool

    public init(id: String, title: String = "", kind: Kind = .screen, frame: CGRect = .zero, locked: Bool = false, overridden: Bool = false, chrome: Bool = false, parent: String? = nil, changeable: Bool = true, focused: Bool = false, underPointer: Bool = false, inTopPane: Bool = false) {
        self.id = id
        self.title = title
        self.kind = kind
        self.frame = frame
        self.locked = locked
        self.overridden = overridden
        self.chrome = chrome
        self.parent = parent
        self.changeable = changeable
        self.focused = focused
        self.underPointer = underPointer
        self.inTopPane = inTopPane
    }

    var area: CGFloat {
        frame.width * frame.height
    }

    var isDocument: Bool {
        kind != .module
    }

    var editable: Bool {
        changeable && !locked
    }
}

public enum LocalAgentScreenPicker {
    public static let moduleNote = "a part of its parent's document, compiled into it; change it by its id like a screen"
    public static let fixedModuleNote = "a part of its parent's document that can't be changed"

    public static func primary(_ screens: [LocalAgentVisibleScreen]) -> LocalAgentVisibleScreen? {
        let documents = screens.filter { $0.isDocument }
        let content = documents.filter { !$0.chrome }
        if let modal = content.last(where: { $0.kind == .modal }) {
            return modal
        }
        let tiers: [[LocalAgentVisibleScreen]] = [
            content.filter { $0.focused },
            content.filter { $0.underPointer },
            content.filter { $0.inTopPane && $0.kind == .screen },
            content.filter { $0.kind == .screen },
            content,
            documents,
        ]
        for tier in tiers {
            if let best = largest(tier) {
                return best
            }
        }
        return nil
    }

    static func largest(_ screens: [LocalAgentVisibleScreen]) -> LocalAgentVisibleScreen? {
        screens.max { (left: LocalAgentVisibleScreen, right: LocalAgentVisibleScreen) -> Bool in left.area < right.area }
    }

    public static func localImports(in source: String) -> [String] {
        var found: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("import \"./"), trimmed.hasSuffix(".loom\"") else {
                continue
            }
            let name = String(trimmed.dropFirst("import \"./".count).dropLast(".loom\"".count))
            guard !name.isEmpty, !name.contains("/"), !found.contains(name) else {
                continue
            }
            found.append(name)
        }
        return found
    }

    public static func modules(of parent: LocalAgentVisibleScreen, source: (String) -> String?, changeable: (String) -> Bool = { _ in false }) -> [LocalAgentVisibleScreen] {
        var out: [LocalAgentVisibleScreen] = []
        var seen: Set<String> = [parent.id]
        var queue = source(parent.id).map(localImports) ?? []
        while !queue.isEmpty, out.count < 32 {
            let id = queue.removeFirst()
            guard seen.insert(id).inserted else {
                continue
            }
            out.append(LocalAgentVisibleScreen(id: id, kind: .module, frame: parent.frame, locked: parent.locked, chrome: parent.chrome, parent: parent.id, changeable: changeable(id)))
            queue.append(contentsOf: source(id).map(localImports) ?? [])
        }
        return out
    }

    public static func entry(_ screen: LocalAgentVisibleScreen, primary: Bool) -> [String: Any] {
        var out: [String: Any] = [
            "id": screen.id,
            "title": screen.title,
            "kind": screen.kind.rawValue,
            "locked": screen.locked,
            "overridden": screen.overridden,
            "chrome": screen.chrome,
            "editable": screen.editable,
            "primary": primary,
        ]
        if let parent = screen.parent {
            out["parent"] = parent
        }
        if screen.kind == .module {
            out["note"] = screen.editable ? moduleNote : fixedModuleNote
        } else {
            out["frame"] = ["x": Int(screen.frame.minX.rounded()), "y": Int(screen.frame.minY.rounded()), "width": Int(screen.frame.width.rounded()), "height": Int(screen.frame.height.rounded())]
        }
        return out
    }

    public static func report(_ screens: [LocalAgentVisibleScreen], source: (String) -> String?, changeable: (String) -> Bool = { _ in false }) -> [String: Any]? {
        guard let chosen = primary(screens) else {
            return nil
        }
        var listed: [[String: Any]] = []
        var seen: Set<String> = []
        for screen in screens where screen.isDocument && seen.insert(screen.id).inserted {
            listed.append(entry(screen, primary: screen.id == chosen.id))
            for module in modules(of: screen, source: source, changeable: changeable) where seen.insert(module.id).inserted {
                listed.append(entry(module, primary: false))
            }
        }
        return ["ok": true, "id": chosen.id, "title": chosen.title, "locked": chosen.locked, "overridden": chosen.overridden, "kind": chosen.kind.rawValue, "chrome": chosen.chrome, "screens": listed]
    }
}
