import Localization
import Foundation
import PlatformServices

public struct AXAgentRoot {
    public let object: AnyObject
    public let screen: [String]

    public init(_ object: AnyObject, screen: [String] = []) {
        self.object = object
        self.screen = screen
    }
}

public struct AXAgentOptions {
    public var maxNodes: Int
    public var maxChars: Int
    public var maxVisits: Int
    public var maxDepth: Int
    public var excluded: [AnyObject]
    public var extraWords: [String]

    public init(maxNodes: Int = 150, maxChars: Int = 12_000, maxVisits: Int = 6_000, maxDepth: Int = 60, excluded: [AnyObject] = [], extraWords: [String] = []) {
        self.maxNodes = maxNodes
        self.maxChars = maxChars
        self.maxVisits = maxVisits
        self.maxDepth = maxDepth
        self.excluded = excluded
        self.extraWords = extraWords
    }
}

public struct AXAgentNode {
    public let id: String
    public let role: String
    public let label: String?
    public let value: String?
    public let states: [String]
    public let actions: [String]
    public let custom: [String]
    public let depth: Int
    public let hint: String?
    public let blocked: String?

    public var line: String {
        var text = String(repeating: "  ", count: min(depth, 12)) + "[\(id)] \(role)"
        if let label, !label.isEmpty {
            text += " “\(label)”"
        }
        if let value, !value.isEmpty {
            text += " = \(value)"
        }
        if !states.isEmpty {
            text += " (" + states.joined(separator: ", ") + ")"
        }
        if let hint {
            text += " — " + hint
        }
        let all = actions + custom.map { "action: \($0)" }
        if let blocked {
            text += " {blocked: \(blocked)}"
        } else if !all.isEmpty {
            text += " {" + all.joined(separator: ", ") + "}"
        }
        return text
    }

    public var json: [String: Any] {
        var object: [String: Any] = ["id": id, "role": role, "depth": depth]
        if let label {
            object["label"] = label
        }
        if let value {
            object["value"] = value
        }
        if !states.isEmpty {
            object["states"] = states
        }
        if !actions.isEmpty {
            object["actions"] = actions
        }
        if !custom.isEmpty {
            object["custom_actions"] = custom
        }
        if let hint {
            object["hint"] = hint
        }
        if let blocked {
            object["blocked"] = blocked
        }
        return object
    }
}

public struct AXAgentSnapshot {
    public let generation: Int
    public let nodes: [AXAgentNode]
    public let truncated: Bool
    public let visited: Int
    public let milliseconds: Double

    public var outline: String {
        return nodes.map(\.line).joined(separator: "\n")
    }
}

public enum AXAgentError: Error, Equatable {
    case stale(String)
    case invalid(String)
    case unsupported(String)
    case refused(String)
    case failed(String)

    public var text: String {
        switch self {
        case let .stale(text), let .invalid(text), let .unsupported(text), let .refused(text), let .failed(text):
            return text
        }
    }
}

public struct AXAgentTarget {
    public let id: String
    public let object: AnyObject
    public let info: AXAgentElementInfo
    public let custom: [String]
    public let enabled: Bool

    public func isInside(_ ancestor: AnyObject) -> Bool {
        return Platform.current.accessibility.inspect(object)?.isInside(ancestor) != false
    }
}

public final class AXAgentEngine {
    public static let shared = AXAgentEngine()

    private final class Entry {
        weak var object: AnyObject?
        let role: String
        let label: String?
        let screen: [String]

        init(object: AnyObject, role: String, label: String?, screen: [String]) {
            self.object = object
            self.role = role
            self.label = label
            self.screen = screen
        }
    }

    public private(set) var generation = 0
    private var entries: [Int: Entry] = [:]

    public init() {}

    public static func className(_ object: AnyObject) -> String {
        return String(reflecting: type(of: object))
    }

    public static func text(_ value: Any?) -> String? {
        let raw: String?
        switch value {
        case let string as String:
            raw = string
        case let attributed as NSAttributedString:
            raw = attributed.string
        case let number as NSNumber:
            raw = number.stringValue
        default:
            raw = nil
        }
        guard let raw else {
            return nil
        }
        let trimmed = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        return trimmed.count > 240 ? String(trimmed.prefix(240)) + "…" : trimmed
    }

    public static func isOnScreen(_ object: AnyObject) -> Bool {
        return Platform.current.accessibility.inspect(object)?.isOnScreen == true
    }

    private func isExcluded(_ object: AnyObject, step: [AnyObject], options: AXAgentOptions) -> Bool {
        return options.excluded.contains { excluded in excluded === object || step.contains { $0 === excluded } }
    }

    private static func tableHint(_ element: PlatformInspectedElement) -> String? {
        guard let (total, visible) = element.rows else {
            return nil
        }
        guard total > 0 else {
            return L.axAgent.engineEmptyList
        }
        return total > visible ? L.axAgent.engineVisibleRows(total, visible) : L.axAgent.engineRows(total)
    }

    private static func states(_ element: PlatformInspectedElement, role: String, value: Any?) -> [String] {
        var states: [String] = []
        if ["switch", "checkbox", "radio"].contains(role), let number = value as? NSNumber {
            states.append(number.intValue == 0 ? L.axAgent.engineOff : L.axAgent.engineOn)
        }
        if element.isSelected {
            states.append(L.axAgent.engineSelected)
        }
        if role == "disclosure" || element.isExpanded {
            states.append(element.isExpanded ? L.axAgent.engineExpanded : L.axAgent.engineCollapsed)
        }
        if element.isFocused {
            states.append(L.axAgent.engineFocused)
        }
        if !element.isEnabled {
            states.append(L.axAgent.engineDisabled)
        }
        return states
    }

    private static func actions(role: String, enabled: Bool, scrollable: Bool) -> [String] {
        guard enabled else {
            return []
        }
        var actions: [String] = []
        if AXAgentRole.pressable.contains(role) {
            actions.append("press")
        }
        if role == "text_field" || role == "search_field" {
            actions += ["set_value", "focus"]
        }
        if role == "slider" || role == "stepper" {
            actions += ["set_value"]
        }
        if role == "switch" || role == "checkbox" {
            actions.append("set_value")
        }
        if scrollable {
            actions.append("scroll")
        }
        return actions
    }

    public func snapshot(_ roots: [AXAgentRoot], options: AXAgentOptions = AXAgentOptions()) -> AXAgentSnapshot {
        let start = CFAbsoluteTimeGetCurrent()
        let accessibility = Platform.current.accessibility
        generation += 1
        entries.removeAll()
        let generation = self.generation
        var nodes: [AXAgentNode] = []
        var chars = 0
        var visits = 0
        var truncated = false
        var protectedShown = false

        func emit(_ object: AnyObject, role: String, label: String?, value: String?, states: [String], actions: [String], custom: [String], depth: Int, hint: String?, blocked: String?, screen: [String]) -> Bool {
            guard nodes.count < options.maxNodes else {
                truncated = true
                return false
            }
            let index = nodes.count + 1
            let node = AXAgentNode(id: "s\(generation)e\(index)", role: role, label: label, value: value, states: states, actions: actions, custom: custom, depth: depth, hint: hint, blocked: blocked)
            let length = node.line.count + 1
            guard chars + length <= options.maxChars else {
                truncated = true
                return false
            }
            chars += length
            nodes.append(node)
            entries[index] = Entry(object: object, role: role, label: label, screen: screen)
            return true
        }

        func walk(_ object: AnyObject, depth: Int, path: [String], screen: [String], bounds: CGRect?, parentLabel: String?, listParent: Bool) {
            guard !truncated || nodes.count < options.maxNodes else {
                return
            }
            visits += 1
            guard visits <= options.maxVisits, depth <= options.maxDepth else {
                truncated = true
                return
            }
            guard let element = accessibility.inspect(object) else {
                return
            }
            let step = element.pathStep
            guard !isExcluded(object, step: step, options: options), element.isVisible(within: bounds) else {
                return
            }
            var path = path
            if !step.isEmpty {
                path += step.map(AXAgentEngine.className)
                if path.count > 48 {
                    path.removeFirst(path.count - 48)
                }
            }
            let role = element.role
            if role == "chrome" || role == "window_button" {
                return
            }
            let hint = AXAgentEngine.tableHint(element)
            var label = AXAgentEngine.text(element.label) ?? AXAgentEngine.text(element.title)
            let rawValue = element.value
            var value = ["switch", "checkbox", "radio"].contains(role) ? nil : AXAgentEngine.text(rawValue)
            if (role == "text" || role == "heading"), label == nil {
                label = value
                value = nil
            }
            if (role == "text_field" || role == "search_field"), label == nil {
                label = AXAgentEngine.text(element.placeholder)
            }
            let info = AXAgentElementInfo(role: role, label: label, value: value, identifier: element.identifier, classes: path.reversed(), screen: screen, listItem: listParent)
            if !AXAgentSafety.canRead(info) {
                if role == "secure_field" {
                    _ = emit(object, role: role, label: label, value: nil, states: [], actions: [], custom: [], depth: depth, hint: nil, blocked: L.axAgent.enginePasswordField, screen: screen)
                } else if !protectedShown {
                    protectedShown = true
                    _ = emit(object, role: "protected", label: L.axAgent.engineProtectedScreenNotice, value: nil, states: [], actions: [], custom: [], depth: depth, hint: nil, blocked: L.axAgent.engineProtectedScreen, screen: screen)
                }
                return
            }
            var emitted = false
            let isElement = element.isElement || hint != nil
            if isElement {
                let isText = role == "text" || role == "heading"
                let duplicate = isText && (label.flatMap { text in parentLabel.map { $0.contains(text) } } ?? false)
                let meaningful = !duplicate && ((label?.isEmpty == false) || AXAgentRole.actionable.contains(role) || hint != nil)
                if meaningful {
                    let enabled = element.isEnabled
                    let custom = element.actions.map(\.name).filter { !$0.isEmpty }
                    let verdict = AXAgentSafety.classify(info, action: .press, extraWords: options.extraWords)
                    let blocked = verdict.level == .deny && (AXAgentRole.actionable.contains(role) || !custom.isEmpty) ? L.axAgent.engineDedicatedActionRequired : nil
                    emitted = emit(object, role: hint != nil ? "list" : role, label: label, value: value, states: AXAgentEngine.states(element, role: role, value: rawValue), actions: AXAgentEngine.actions(role: role, enabled: enabled, scrollable: hint != nil || role == "scroll"), custom: enabled ? custom : [], depth: depth, hint: hint, blocked: blocked, screen: screen)
                    if !emitted && truncated {
                        return
                    }
                }
            }
            for child in element.children {
                walk(child, depth: emitted ? depth + 1 : depth, path: path, screen: screen, bounds: bounds, parentLabel: emitted ? label : parentLabel, listParent: emitted ? AXAgentEngine.isList(role: role, hint: hint) : listParent)
                if truncated && nodes.count >= options.maxNodes {
                    break
                }
            }
        }

        for root in roots {
            walk(root.object, depth: 0, path: [], screen: root.screen, bounds: accessibility.inspect(root.object)?.windowFrame, parentLabel: nil, listParent: false)
        }
        let milliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000
        return AXAgentSnapshot(generation: generation, nodes: nodes, truncated: truncated, visited: visits, milliseconds: milliseconds)
    }

    public static func parse(_ id: String) -> (generation: Int, index: Int)? {
        let trimmed = id.trimmingCharacters(in: CharacterSet(charactersIn: "[] \n"))
        guard trimmed.hasPrefix("s"), let e = trimmed.firstIndex(of: "e") else {
            return nil
        }
        guard let generation = Int(trimmed[trimmed.index(after: trimmed.startIndex) ..< e]), let index = Int(trimmed[trimmed.index(after: e)...]) else {
            return nil
        }
        return (generation, index)
    }

    public func target(_ id: String) -> Result<AXAgentTarget, AXAgentError> {
        guard let (generation, index) = AXAgentEngine.parse(id) else {
            return .failure(.invalid(L.axAgent.engineInvalidElementId(id)))
        }
        guard generation == self.generation else {
            return .failure(.stale(L.axAgent.engineOutdatedSnapshot(id)))
        }
        guard let entry = entries[index], let object = entry.object, let element = Platform.current.accessibility.inspect(object), element.isOnScreen else {
            return .failure(.stale(L.axAgent.engineElementNoLongerVisible(id)))
        }
        let role = element.role
        let label = AXAgentEngine.text(element.label) ?? AXAgentEngine.text(element.title)
        guard role == entry.role || entry.role == "list" else {
            return .failure(.stale(L.axAgent.engineElementChanged(id)))
        }
        let value = role == "secure_field" ? nil : AXAgentEngine.text(element.value)
        let info = AXAgentElementInfo(role: role, label: label ?? entry.label, value: value, identifier: element.identifier, classes: element.containers.map(AXAgentEngine.className), screen: entry.screen, listItem: AXAgentEngine.isListItem(element))
        let custom = element.actions.map(\.name)
        return .success(AXAgentTarget(id: id, object: object, info: info, custom: custom, enabled: element.isEnabled))
    }

    static func isList(role: String, hint: String?) -> Bool {
        return hint != nil || ["list", "table", "outline"].contains(role)
    }

    static func isListItem(_ element: PlatformInspectedElement) -> Bool {
        var current = element.parent
        var steps = 0
        while let ancestor = current, steps < 40 {
            steps += 1
            guard let element = Platform.current.accessibility.inspect(ancestor) else {
                return false
            }
            if isList(role: element.role, hint: tableHint(element)) {
                return true
            }
            if element.isElement, text(element.label) ?? text(element.title) != nil {
                return false
            }
            current = element.parent
        }
        return false
    }

    public func invalidate() {
        generation += 1
        entries.removeAll()
    }

    public static func describe(_ target: AXAgentTarget) -> String {
        let label = target.info.label.map { L.axAgent.engineQuotedLabel($0) } ?? L.axAgent.engineUnlabeledControl
        return "\(label) (\(target.info.role.replacingOccurrences(of: "_", with: " ")))"
    }

    public func perform(_ action: AXAgentAction, on target: AXAgentTarget, name: String? = nil, value: String? = nil, direction: String? = nil) -> Result<String, AXAgentError> {
        guard let element = Platform.current.accessibility.inspect(target.object) else {
            return .failure(.stale(L.axAgent.engineElementNoLongerVisible(target.id)))
        }
        guard target.enabled || action == .scroll || action == .focus else {
            return .failure(.unsupported(L.axAgent.engineControlDisabled(AXAgentEngine.describe(target))))
        }
        switch action {
        case .press:
            guard AXAgentRole.pressable.contains(target.info.role) || target.info.role == "list" else {
                return .failure(.unsupported(L.axAgent.engineControlNotPressable(AXAgentEngine.describe(target))))
            }
            if element.press() || element.click() {
                return .success("pressed")
            }
            return .failure(.failed(L.axAgent.enginePressFailed(AXAgentEngine.describe(target))))
        case .action:
            guard let name, let found = element.actions.first(where: { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else {
                let available = target.custom.isEmpty ? "none" : target.custom.joined(separator: ", ")
                return .failure(.invalid(L.axAgent.engineUnknownAction(AXAgentEngine.describe(target), name ?? "", available)))
            }
            switch found.perform() {
            case .done:
                return .success(L.axAgent.enginePerformed(found.name))
            case .sent:
                return .success("performed \(found.name)")
            case .failed:
                return .failure(.failed(L.axAgent.engineActionFailed(found.name)))
            }
        case .setValue:
            guard let value else {
                return .failure(.invalid(L.axAgent.engineValueRequired))
            }
            return setValue(value, target: target, element: element)
        case .scroll:
            return scroll(target, element: element, direction: direction ?? "down")
        case .focus:
            element.focus()
            return .success("focused")
        }
    }

    private func setValue(_ value: String, target: AXAgentTarget, element: PlatformInspectedElement) -> Result<String, AXAgentError> {
        switch target.info.role {
        case "switch", "checkbox":
            let desired: Bool
            switch AXAgentSafety.normalized(value) {
            case "on", "true", "1", "yes":
                desired = true
            case "off", "false", "0", "no":
                desired = false
            default:
                return .failure(.invalid(L.axAgent.engineInvalidSwitchValue))
            }
            let current = (element.value as? NSNumber)?.intValue ?? 0
            guard (current != 0) != desired else {
                return .success("already \(desired ? "on" : "off")")
            }
            return element.press() ? .success(desired ? L.axAgent.engineTurnedOn : L.axAgent.engineTurnedOff) : .failure(.failed(L.axAgent.engineSwitchFailed))
        case "slider", "stepper":
            guard let number = Double(value) else {
                return .failure(.invalid(L.axAgent.engineInvalidSliderValue))
            }
            return element.setNumber(number) ? .success("set to \(value)") : .failure(.unsupported(L.axAgent.engineValueUnsupported(AXAgentEngine.describe(target))))
        case "text_field", "search_field":
            return element.replaceText(with: value) ? .success("typed") : .failure(.unsupported(L.axAgent.engineTextNotEditable))
        default:
            return .failure(.unsupported(L.axAgent.engineValueUnsupported(AXAgentEngine.describe(target))))
        }
    }

    private func scroll(_ target: AXAgentTarget, element: PlatformInspectedElement, direction: String) -> Result<String, AXAgentError> {
        let known = PlatformScrollDirection(rawValue: AXAgentSafety.normalized(direction))
        switch element.scroll(known) {
        case .unavailable:
            return .failure(.unsupported(L.axAgent.engineControlNotScrollable(AXAgentEngine.describe(target))))
        case .empty:
            return .failure(.unsupported(L.axAgent.engineNothingToScroll))
        case .unknownDirection:
            return .failure(.invalid(L.axAgent.engineInvalidScrollDirection))
        case .unmoved:
            return .success("already at the \(direction == "up" || direction == "top" ? "top" : "bottom")")
        case .atEnd:
            return .success("already at the \(known == .up || known == .top ? "top" : "bottom")")
        case .moved:
            return .success("scrolled \(direction)")
        }
    }
}
