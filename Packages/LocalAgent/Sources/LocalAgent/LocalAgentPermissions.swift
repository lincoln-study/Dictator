import Foundation
import LockdownMode

public enum LocalAgentRule: String, Codable, CaseIterable {
    case allow
    case confirm
    case deny

    public static func parse(_ value: String) -> LocalAgentRule {
        switch value {
        case "ask":
            return .confirm
        case "never":
            return .deny
        default:
            return LocalAgentRule(rawValue: value) ?? .deny
        }
    }
}

public struct LocalAgentPermissionsReset: Codable, Equatable {
    public enum Reason: String, Codable {
        case sealLost
        case changedOutside
    }

    public var at: Int
    public var reason: Reason

    public init(at: Int, reason: Reason) {
        self.at = at
        self.reason = reason
    }

    public var text: String {
        let date = DateFormatter.localizedString(from: Date(timeIntervalSince1970: TimeInterval(at)), dateStyle: .medium, timeStyle: .none)
        let because = reason == .sealLost ? L.localAgent.permissionsResetSealLost : L.localAgent.permissionsResetChangedOutside
        return L.localAgent.permissionsResetNote(date, because)
    }
}

public struct LocalAgentPermissions: Codable, Equatable {
    public static var defaultActions: [String: LocalAgentRule] {
        return LocalAgentCatalog.defaultRules
    }
    public static let fileName = "telegram-permissions.json"
    public static let version = 2

    public var enabled: Bool
    public var fullAccess: Bool
    public var actions: [String: LocalAgentRule]
    public var blockedChats: [String]
    public var maxMessages: Int
    public var writeCap: LocalAgentRule?
    public var allowedChats: Set<String>?
    public var savedMessages: LocalAgentRule = .confirm
    public var alwaysAllow: [LocalAgentAlwaysRule] = []
    public var reset: LocalAgentPermissionsReset?

    private enum CodingKeys: String, CodingKey {
        case version
        case enabled
        case fullAccess
        case actions
        case blockedChats
        case maxMessages
        case savedMessages
        case alwaysAllow
        case accountAlwaysAllow
        case reset
    }

    public init(enabled: Bool = true, fullAccess: Bool = false, actions: [String: LocalAgentRule] = LocalAgentPermissions.defaultActions, blockedChats: [String] = [], maxMessages: Int = 30) {
        self.enabled = enabled
        self.fullAccess = fullAccess
        self.actions = actions
        self.blockedChats = blockedChats
        self.maxMessages = maxMessages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.fullAccess = (try container.decodeIfPresent(Bool.self, forKey: .fullAccess) ?? false) && version >= LocalAgentPermissions.version
        let raw = try container.decodeIfPresent([String: String].self, forKey: .actions) ?? [:]
        var actions = LocalAgentPermissions.defaultActions
        for (action, value) in raw {
            actions[action] = LocalAgentRule(rawValue: value) ?? .deny
        }
        self.actions = actions
        self.blockedChats = try container.decodeIfPresent([String].self, forKey: .blockedChats) ?? []
        self.maxMessages = max(1, min(100, try container.decodeIfPresent(Int.self, forKey: .maxMessages) ?? 30))
        let saved = (try? container.decodeIfPresent(String.self, forKey: .savedMessages)) ?? nil
        self.savedMessages = saved.map(LocalAgentRule.parse) ?? .confirm
        let always = (try? container.decodeIfPresent([[String: String]].self, forKey: .alwaysAllow)) ?? nil
        let scoped = (try? container.decodeIfPresent([[String: String]].self, forKey: .accountAlwaysAllow)) ?? []
        self.alwaysAllow = LocalAgentPermissions.validAlwaysRules((always ?? []).compactMap(LocalAgentAlwaysRule.init(fields:)) + scoped.compactMap(LocalAgentAlwaysRule.init(fields:)).filter { $0.account != nil })
        self.reset = (try? container.decodeIfPresent(LocalAgentPermissionsReset.self, forKey: .reset)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(LocalAgentPermissions.version, forKey: .version)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(fullAccess, forKey: .fullAccess)
        try container.encode(actions.mapValues(\.rawValue), forKey: .actions)
        try container.encode(blockedChats, forKey: .blockedChats)
        try container.encode(maxMessages, forKey: .maxMessages)
        try container.encode(savedMessages.rawValue, forKey: .savedMessages)
        try container.encode(alwaysAllow.filter { $0.account == nil }.map(\.fields), forKey: .alwaysAllow)
        try container.encode(alwaysAllow.filter { $0.account != nil }.map(\.fields), forKey: .accountAlwaysAllow)
        try container.encodeIfPresent(reset, forKey: .reset)
    }

    public func resetCause(for action: String) -> LocalAgentPermissionsReset? {
        guard let reset, !fullAccess, LocalAgentPermissions.defaultActions[action] == .allow, actions[action] == .confirm else {
            return nil
        }
        return reset
    }

    public static let neverAlwaysAllowed: Set<String> = ["save_shortcut", "pin_shortcut", "run_shortcut"]

    public static func mayAlwaysAllow(_ action: String) -> Bool {
        return defaultActions[action] != nil && !neverAlwaysAllowed.contains(action)
    }

    static func validAlwaysRules(_ rules: [LocalAgentAlwaysRule]) -> [LocalAgentAlwaysRule] {
        var result: [LocalAgentAlwaysRule] = []
        for rule in rules where (mayAlwaysAllow(rule.action) || (rule.action == "saved_messages" && rule.account != nil && rule.chat == nil)) && !result.contains(where: { $0.sameScope(rule) }) {
            result.append(rule)
        }
        return Array(result.suffix(LocalAgentAlwaysRule.limit))
    }

    public func allowsAlways(_ action: String, chat: String?) -> Bool {
        guard enabled, !isLockdown, LocalAgentPermissions.mayAlwaysAllow(action) else {
            return false
        }
        return alwaysAllow.contains { $0.matches(action, chat: chat) }
    }

    public func hasChatAlways(_ action: String) -> Bool {
        return alwaysAllow.contains { $0.action == action && $0.chat != nil }
    }

    public static let destructiveActions: Set<String> = [
        "delete_messages", "delete_member_messages", "delete_chat", "clear_history", "clear_call_history",
        "leave_chat", "block_user", "report", "remove_member", "restrict_member", "set_admin", "chat_permissions",
        "set_privacy", "privacy_exceptions", "edit_message", "delete_story", "delete_contact", "delete_folder",
        "revoke_invite_link", "delete_invite_link", "revoke_folder_link", "delete_business_link", "delete_quick_reply",
        "delete_shortcut", "run_shortcut", "archive_chat", "unpin_all", "auto_delete", "default_auto_delete", "convert_to_supergroup",
        "set_username",
    ]

    public static let lockdownDeniedActions: Set<String> = ["ui_press", "ui_action", "ui_set_value"]

    public var lockdown: Bool?

    public var isLockdown: Bool {
        return lockdown ?? (LockdownMode.effectiveRule(for: .assistant) != .allow)
    }

    private var deniesAssistantAccess: Bool {
        return lockdown == nil && LockdownMode.effectiveRule(for: .assistant) == .never
    }

    public static func lockdownCategory(for action: String, params: [String: Any] = [:]) -> LockdownMode.Category? {
        if action != "clear_call_history", destructiveActions.contains(action) {
            return .destructiveActions
        }
        let operation = (params["action"] as? String)?.lowercased()
        if action == "manage_scheduled" && operation == "cancel" || ["topic_action", "story_albums", "notification_sounds"].contains(action) && operation == "delete" {
            return .destructiveActions
        }
        return nil
    }

    public func isLockdownDenied(_ action: String) -> Bool {
        return enabled && (isLockdown && (deniesAssistantAccess || LocalAgentPermissions.lockdownDeniedActions.contains(action)) || LocalAgentPermissions.lockdownCategory(for: action).map { LockdownMode.effectiveRule(for: $0, scope: .extended) == .never } == true)
    }

    public func rule(for action: String, chat: String? = nil) -> LocalAgentRule {
        guard enabled, LocalAgentPermissions.defaultActions[action] != nil else {
            return .deny
        }
        if deniesAssistantAccess {
            return .deny
        }
        let locked = isLockdown
        if locked, LocalAgentPermissions.lockdownDeniedActions.contains(action) {
            return .deny
        }
        var base: LocalAgentRule
        if fullAccess && !locked {
            base = LocalAgentPermissions.destructiveActions.contains(action) ? .confirm : .allow
        } else {
            base = actions[action] ?? .deny
        }
        if base == .confirm, !locked, allowsAlways(action, chat: chat) {
            base = .allow
        }
        if locked, base == .allow, LocalAgentPermissions.isWrite(action) {
            base = .confirm
        }
        if let category = LocalAgentPermissions.lockdownCategory(for: action) {
            switch LockdownMode.effectiveRule(for: category, scope: .extended) {
            case .allow:
                break
            case .ask:
                if base == .allow { base = .confirm }
            case .never:
                return .deny
            }
        }
        guard let writeCap, LocalAgentPermissions.isWrite(action) else {
            return base
        }
        switch (base, writeCap) {
        case (.deny, _), (_, .deny):
            return .deny
        case (.confirm, _), (_, .confirm):
            return .confirm
        default:
            return base
        }
    }

    public func isBlocked(_ chat: LocalAgentChat) -> Bool {
        if let allowedChats, !allowedChats.contains(chat.id) {
            return true
        }
        return isOnBlocklist(chat)
    }

    public func isOnBlocklist(_ chat: LocalAgentChat) -> Bool {
        let blocked = Set(blockedChats.map { $0.lowercased() })
        if blocked.contains(chat.id) {
            return true
        }
        if let username = chat.username?.lowercased(), blocked.contains("@" + username) {
            return true
        }
        return false
    }

    public static let sharedFolderName = "AgentHarness"

    public static var defaultURL: URL {
        let sandboxed = LocalAgentClient.isSandboxed
        #if canImport(Darwin)
        let group = sandboxed ? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: LocalAgentClient.appGroup) : nil
        #else
        let group: URL? = nil
        #endif
        return folder(override: LocalAgentClient.harnessHomeOverride, sandboxed: sandboxed, group: group, applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]).appendingPathComponent(fileName)
    }

    public static func folder(override: String?, sandboxed: Bool, group: URL?, applicationSupport: URL) -> URL {
        if let override, !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        if sandboxed, let group {
            return group.appendingPathComponent(sharedFolderName, isDirectory: true)
        }
        return applicationSupport.appendingPathComponent(sharedFolderName, isDirectory: true)
    }

    public static func decode(_ object: Any) -> LocalAgentPermissions {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let permissions = try? JSONDecoder().decode(LocalAgentPermissions.self, from: data) else {
            return LocalAgentPermissions(enabled: false)
        }
        return permissions
    }

    public static func load(from url: URL = LocalAgentPermissions.defaultURL) -> LocalAgentPermissions {
        guard let data = try? Data(contentsOf: url) else {
            return LocalAgentPermissions()
        }
        guard let permissions = try? JSONDecoder().decode(LocalAgentPermissions.self, from: data) else {
            return LocalAgentPermissions(enabled: false)
        }
        return permissions
    }
}
