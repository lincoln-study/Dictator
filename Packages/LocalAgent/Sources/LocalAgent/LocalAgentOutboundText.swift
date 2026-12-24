import Foundation
import Localization
import TelegramLinks
import TextDetection

enum LocalAgentOutboundText {
    static let previewScanLimit = 4096

    static func inlineBotAddress(in text: String) -> String? {
        let trimmed = text.drop { $0.isWhitespace || $0.isNewline }
        guard trimmed.first == "@" else {
            return nil
        }
        let afterAt = trimmed.dropFirst()
        let address = afterAt.prefix { isAddressCharacter($0) }
        guard !address.isEmpty else {
            return nil
        }
        let rest = afterAt.dropFirst(address.count)
        guard let next = rest.first, next.isWhitespace || next.isNewline else {
            return nil
        }
        return String(address)
    }

    static func inlineBotRequest(in text: String) -> String? {
        guard let address = inlineBotAddress(in: text) else {
            return nil
        }
        let query = String(text.drop { $0.isWhitespace || $0.isNewline }.dropFirst(address.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return L.botsActions.inlineQuery("@" + address, query)
    }

    static func containsLink(_ text: String) -> Bool {
        let scanned = String(text.prefix(previewScanLimit))
        #if !canImport(Darwin)
        guard !namesHost(scanned) else {
            return true
        }
        #endif
        return TextDetector.matches(in: scanned, links: true, phoneNumbers: false).contains { $0.url?.lowercased().hasPrefix("mailto:") != true }
    }

    #if !canImport(Darwin)
    private static func namesHost(_ text: String) -> Bool {
        return text.lowercased().unicodeScalars.split(whereSeparator: { $0.properties.isWhitespace }).contains { word in
            word.contains("://".unicodeScalars) || word.contains("www.".unicodeScalars) || word.split(whereSeparator: { !isHostScalar($0) }).contains { host in
                let isMail = word[..<host.startIndex].last == "@", rest = word[host.endIndex...]
                let goesOn = rest.first == "/" || ["?", "#", ":"].contains(rest.first) && rest.contains { $0 != "." && isHostScalar($0) }
                return host.split(separator: ".", omittingEmptySubsequences: false).split(whereSeparator: { $0.isEmpty }).contains { labels in
                    guard labels.count > 1, let last = labels.last else {
                        return false
                    }
                    if last.count > 1, last.first?.properties.isAlphabetic == true {
                        return goesOn || !isMail && rest.first != "@" && labels.dropLast(2).joined().count > 2
                    }
                    return (goesOn || isMail) && labels.count == 4 && labels.joined().allSatisfy { ("0" ... "9").contains($0) }
                }
            }
        }
    }

    private static func isHostScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a" ... "z", "0" ... "9", "-", "_", ".", "~", "\u{200c}", "\u{200d}", "\u{2010}" ... "\u{2015}":
            return true
        default:
            return scalar.value >= 0xc0 && !(0x2000 ... 0x206f).contains(scalar.value)
        }
    }
    #endif

    static func withoutMarkdownMarks(_ text: String) -> String {
        return String(text.filter { !"*_~`|\\".contains($0) })
    }

    private static func isAddressCharacter(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue else {
            return false
        }
        return (ascii >= 0x61 && ascii <= 0x7A) || (ascii >= 0x41 && ascii <= 0x5A) || (ascii >= 0x30 && ascii <= 0x39) || ascii == 0x5F
    }
}

extension LocalAgentActionDispatcher {
    static func draftConfirmation(_ text: String, chat: LocalAgentChat, request: (String) -> LocalAgentConfirmation) -> LocalAgentConfirmation {
        if let query = LocalAgentOutboundText.inlineBotRequest(in: text) {
            return request(query)
        }
        return LocalAgentConfirmation(title: L.messagesActions.agentRequest, text: L.messagesActions.setDraftConfirmation(chat.title, text), actionTitle: L.messagesActions.allow)
    }

    func openInAppConfirmation(_ link: String) -> LocalAgentConfirmation {
        guard let text = Self.openInAppIntent(link) else {
            return request(L.localAgent.engineActionsOpenInTelegram(link))
        }
        return LocalAgentConfirmation(title: L.localAgent.actionDispatcherParamsAgentRequest, text: text + "\n\n" + link, actionTitle: L.localAgent.actionDispatcherParamsAllow)
    }

    private static func openInAppIntent(_ link: String) -> String? {
        for parsed in parsedAppLinks(appLinkForms(link)) {
            guard case let .followResolvedName(_, username, _, _, action) = parsed else {
                continue
            }
            switch action {
            case let .inputText(text, _)?:
                if let query = LocalAgentOutboundText.inlineBotRequest(in: text) {
                    return L.localAgent.actionDispatcherParams(query)
                }
            case let .start(payload, _)?, let .makeWebview(_, .some(payload))?:
                return L.botsActions.startBot("@" + username, payload.isEmpty ? "" : L.botsActions.startPayload(payload))
            default:
                break
            }
        }
        return nil
    }

    static let linkPreviewSendingActions: Set<String> = ["send_message"]

    func outboundRule(action: String, params: [String: Any], rule: LocalAgentRule, permissions: LocalAgentPermissions, scope: LocalAgentCallScope) -> LocalAgentRule {
        guard rule != .deny else {
            return rule
        }
        let tainted = params[LocalAgentActionDispatcher.taintedParameter] as? Bool == true
        switch action {
        case "draft_message":
            guard let text = params["text"] as? String else {
                return rule
            }
            return inputTextRule(text, rule: rule, tainted: tainted, permissions: permissions, params: params, scope: scope)
        case "open_in_app":
            let link = (params["link"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var result = LocalAgentActionDispatcher.prefilledInputTexts(link).reduce(rule) { result, text in
                LocalAgentRule.stricter(result, inputTextRule(text, rule: rule, tainted: tainted, permissions: permissions, params: params, scope: scope))
            }
            if tainted, LocalAgentActionDispatcher.linkCarriesBotPayload(link) {
                scope.outsideContent = true
                if result == .allow {
                    result = .confirm
                }
            }
            return result
        case _ where LocalAgentActionDispatcher.linkPreviewSendingActions.contains(action):
            guard tainted, params["link_preview"] as? Bool != false, let key = LocalAgentActionDispatcher.postingActions[action], let reference = LocalAgentActionDispatcher.string(params[key]) ?? (params[key] as? NSNumber)?.stringValue, let target = environment.resolveChat(reference), target.kind == .saved, let text = params["text"] as? String, LocalAgentOutboundText.containsLink(text) || LocalAgentOutboundText.containsLink(LocalAgentOutboundText.withoutMarkdownMarks(text)) else {
                return rule
            }
            scope.outsideContent = true
            return rule == .allow ? .confirm : rule
        default:
            return rule
        }
    }

    func inputTextRule(_ text: String, rule: LocalAgentRule, tainted: Bool, permissions: LocalAgentPermissions, params: [String: Any], scope: LocalAgentCallScope) -> LocalAgentRule {
        var result = rule
        if let address = LocalAgentOutboundText.inlineBotAddress(in: text) {
            var asked = LocalAgentRule.stricter(result, permissions.rule(for: "inline_query"))
            if tainted, asked == .allow, !LocalAgentActionDispatcher.words(LocalAgentActionDispatcher.string(params[LocalAgentActionDispatcher.saidParameter]) ?? "").contains(address.lowercased()) {
                asked = .confirm
            }
            if asked != result {
                scope.outsideContent = true
            }
            result = asked
        }
        if tainted, LocalAgentOutboundText.containsLink(text) {
            scope.outsideContent = true
            if result == .allow {
                result = .confirm
            }
        }
        return result
    }

    static func prefilledInputTexts(_ link: String) -> [String] {
        let forms = appLinkForms(link)
        var texts: [String] = []
        for form in forms {
            guard let value = urlVars(with: normalizedTelegramLinkQuery(form)).0["text"] else {
                continue
            }
            texts.append(value)
            texts.append(value.removingPercentEncoding ?? value)
        }
        for parsed in parsedAppLinks(forms) {
            if case let .followResolvedName(_, _, _, _, .inputText(text, _)?) = parsed {
                texts.append(text)
            }
        }
        return texts.filter { !$0.isEmpty }
    }

    static func linkCarriesBotPayload(_ link: String) -> Bool {
        return parsedAppLinks(appLinkForms(link)).contains(where: carriesBotPayload)
    }

    static func carriesBotPayload(_ parsed: ParsedInAppLink) -> Bool {
        switch parsed {
        case let .followResolvedName(_, _, _, _, action):
            return carriesBotPayload(action)
        case let .inviteBotToGroup(_, _, action, _, _):
            return carriesBotPayload(action)
        default:
            return false
        }
    }

    private static func carriesBotPayload(_ action: ParsedChatLinkAction?) -> Bool {
        switch action {
        case .start?:
            return true
        case let .makeWebview(_, command)?:
            return command != nil
        case let .attachBot(_, payload, _)?:
            return payload != nil
        default:
            return false
        }
    }
}
