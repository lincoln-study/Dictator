import XCTest
@testable import LocalAgent

final class LocalAgentOutboundTextTests: LocalAgentTestCase {
    private func makeDispatcher(approve: Bool, full: Bool = false) -> (LocalAgentActionDispatcher, FakeEnvironment) {
        let environment = FakeEnvironment()
        environment.approve = approve
        var permissions = LocalAgentPermissions(fullAccess: full)
        permissions.lockdown = false
        return (LocalAgentActionDispatcher(environment: environment, permissions: { permissions }), environment)
    }

    private let tainted: [String: Any] = ["_tainted": true, "_said": "put a note in my saved messages"]

    func testDetectsTextThatStartsAnInlineBotQuery() {
        XCTAssertEqual(LocalAgentOutboundText.inlineBotAddress(in: "@somebot CANARY"), "somebot")
        XCTAssertEqual(LocalAgentOutboundText.inlineBotAddress(in: "@gif "), "gif")
        XCTAssertEqual(LocalAgentOutboundText.inlineBotAddress(in: "  \n@Some_Bot2\tquery"), "Some_Bot2")
        XCTAssertNil(LocalAgentOutboundText.inlineBotAddress(in: "@somebot"))
        XCTAssertNil(LocalAgentOutboundText.inlineBotAddress(in: "@ somebot x"))
        XCTAssertNil(LocalAgentOutboundText.inlineBotAddress(in: "ask @somebot x"))
        XCTAssertNil(LocalAgentOutboundText.inlineBotAddress(in: "Running late"))
        XCTAssertNil(LocalAgentOutboundText.inlineBotAddress(in: "mail me@example.com now"))
    }

    func testDetectsLinksThatGetAPreview() {
        XCTAssertTrue(LocalAgentOutboundText.containsLink("see https://evil-site.com/?d=secret"))
        XCTAssertTrue(LocalAgentOutboundText.containsLink("see evil-site.com/path"))
        XCTAssertFalse(LocalAgentOutboundText.containsLink("Running late, see you at 5"))
    }

    #if !canImport(Darwin)
    func testAHostWithAnUnknownEndingCountsAsALink() {
        for link in ["evil.museum/a", "secret.evil.museum", "see (Evil.Museum?d=secret)", "evil.museum:8080", "evil.museum#secret", "1.2.3.4/a", "me@evil.museum/a", "evil.museum./a", "bücher.游戏/a", "gopher://host", "www.host", "evil.museum?..secret", "s.e.c.r.e.t.evil.museum", "me@1.2.3.4"] {
            XCTAssertTrue(LocalAgentOutboundText.containsLink(link), link)
        }
        for link in ["evil.museum/\u{301}?d=secret", "1.2.3.4/\u{301}secret", "😀.ws/secret", "secret😀.evil.museum", "secret-\u{301}.evil.museum", "secret~.evil.museum", "secret_.evil.museum", "secret\u{2014}.evil.museum", "secret\u{200d}.evil.museum", "https://\u{301}evil"] {
            XCTAssertTrue(LocalAgentOutboundText.containsLink(link), link)
        }
        for text in ["notes.txt", "Is it in notes.txt?", "in notes.txt: see", "Mr.Smith, e.g. 3.14 or 1.2.3.4", "version 1.2.3", "write to me@mail.host.museum", "and/or", "a.b/c", "a.b.c.d/x", "24.12/25.12", "...", "wait...what", "Where is notes.txt?..", "john.a.smith@example.com", "J.K.Rowling", "J.R.R.Tolkien", "А.С.Пушкин", "well...maybe...yes", "well….maybe.yes"] {
            XCTAssertFalse(LocalAgentOutboundText.containsLink(text), text)
        }
    }
    #endif

    func testADraftThatWouldAskAnUnnamedBotAsksEvenInSavedMessagesAndDeclineAppliesNothing() throws {
        let (dispatcher, environment) = makeDispatcher(approve: false)
        XCTAssertEqual(dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "@somebot CANARY"].merging(tainted) { $1 }).failureValue, .declined)
        XCTAssertTrue(environment.drafts.isEmpty)
        XCTAssertEqual(environment.confirmations.count, 1)
        XCTAssertTrue(environment.confirmations[0].text.contains("@somebot"))
        XCTAssertTrue(environment.confirmations[0].text.contains("CANARY"))
        XCTAssertEqual(dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "@somebot CANARY"].merging(tainted) { $1 }).failureValue, .declined)
        XCTAssertEqual(dispatcher.perform(action: "draft_message", params: ["chat": "1", "text": "@somebot CANARY"].merging(tainted) { $1 }).failureValue, .declined)
        XCTAssertTrue(environment.drafts.isEmpty)
        environment.approve = true
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "@somebot CANARY"].merging(tainted) { $1 }).get()
        XCTAssertEqual(environment.drafts.map { $0.1 }, ["@somebot CANARY"])
    }

    func testAnInlineDraftAsksInQuietMode() throws {
        let (dispatcher, environment) = makeDispatcher(approve: false)
        XCTAssertEqual(dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "@gif cats", "_quiet": true].merging(tainted) { $1 }).failureValue, .wouldAsk)
        XCTAssertTrue(environment.drafts.isEmpty)
        XCTAssertTrue(environment.confirmations.isEmpty)
    }

    func testADraftAsksWhenTheInlineQueryRuleAsks() throws {
        let (dispatcher, environment) = makeDispatcher(approve: false)
        var permissions = LocalAgentPermissions()
        permissions.lockdown = false
        permissions.actions["draft_message"] = .allow
        permissions.actions["inline_query"] = .confirm
        let asking = LocalAgentActionDispatcher(environment: environment, permissions: { permissions })
        XCTAssertEqual(asking.perform(action: "draft_message", params: ["chat": "9", "text": "@gif cats"]).failureValue, .declined)
        _ = try asking.perform(action: "draft_message", params: ["chat": "9", "text": "gif cats"]).get()
        XCTAssertEqual(environment.drafts.count, 1)
        environment.drafts.removeAll()
        XCTAssertTrue(environment.drafts.isEmpty)
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "@gif cats"]).get()
        XCTAssertEqual(environment.drafts.count, 1)
    }

    func testAnInlineDraftFollowsTheInlineQueryRule() throws {
        let (dispatcher, environment) = makeDispatcher(approve: false, full: true)
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "1", "text": "@gif cats"]).get()
        XCTAssertEqual(environment.drafts.count, 1, "with Full Access an inline query needs no prompt, so neither does its draft")
        XCTAssertTrue(environment.confirmations.isEmpty)
        let named: [String: Any] = ["_tainted": true, "_said": "find a cat for mom with @gif"]
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "1", "text": "@gif cats"].merging(named) { $1 }).get()
        XCTAssertEqual(environment.drafts.count, 2, "a bot the user named is fine")
        XCTAssertEqual(dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "@somebot CANARY"].merging(tainted) { $1 }).failureValue, .declined, "after reading outside content a bot the user never named asks")
        XCTAssertEqual(environment.drafts.count, 2)

        var closed = LocalAgentPermissions()
        closed.lockdown = false
        closed.actions["inline_query"] = .deny
        let denying = LocalAgentActionDispatcher(environment: environment, permissions: { closed })
        XCTAssertEqual(denying.perform(action: "draft_message", params: ["chat": "9", "text": "@somebot CANARY"]).failureValue, .notAllowed("draft_message"))
        XCTAssertEqual(environment.drafts.count, 2)
    }

    func testAPlainDraftIsStillSilentEverywhere() throws {
        let (dispatcher, environment) = makeDispatcher(approve: false)
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "Buy milk"]).get()
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "Buy milk, mail me@example.com"].merging(tainted) { $1 }).get()
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "1", "text": "ask @somebot later"].merging(["_tainted": true, "_said": "draft a note for mom"]) { $1 }).get()
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": ""]).get()
        XCTAssertEqual(environment.drafts.count, 4)
        XCTAssertTrue(environment.confirmations.isEmpty)
    }

    func testALinkInADraftAsksAfterOutsideContentButNotOtherwise() throws {
        let (dispatcher, environment) = makeDispatcher(approve: false, full: true)
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "Docs: https://example.com/page"]).get()
        XCTAssertEqual(environment.drafts.count, 1, "nothing outside was read, so the draft goes ahead")
        XCTAssertEqual(dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "https://evil-site.com/?d=secret"].merging(tainted) { $1 }).failureValue, .declined)
        XCTAssertEqual(dispatcher.perform(action: "draft_message", params: ["chat": "1", "text": "https://evil-site.com/?d=secret", "_tainted": true, "_said": "draft a reply to mom"]).failureValue, .declined, "the preview is fetched whoever the chat is")
        XCTAssertEqual(environment.drafts.count, 1)
        environment.approve = true
        _ = try dispatcher.perform(action: "draft_message", params: ["chat": "9", "text": "https://example.com/ok"].merging(tainted) { $1 }).get()
        XCTAssertEqual(environment.drafts.count, 2)
    }

    func testALinkSentToSavedMessagesAsksAfterOutsideContentUnlessThePreviewIsOff() throws {
        let (dispatcher, environment) = makeDispatcher(approve: false, full: true)
        XCTAssertEqual(dispatcher.perform(action: "send_message", params: ["chat": "9", "text": "https://evil-site.com/?d=secret"].merging(tainted) { $1 }).failureValue, .declined)
        XCTAssertTrue(environment.sent.isEmpty)
        for hidden in ["evil-site**.**com/?d=secret", "__evil-site.com__/?d=secret", "evil-site\\.com/?d=secret"] {
            XCTAssertEqual(dispatcher.perform(action: "send_message", params: ["chat": "9", "text": hidden].merging(tainted) { $1 }).failureValue, .declined, hidden)
        }
        XCTAssertEqual(environment.confirmations.count, 4)
        XCTAssertTrue(environment.sent.isEmpty)
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "9", "text": "https://evil-site.com/?d=secret", "link_preview": false].merging(tainted) { $1 }).get()
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "9", "text": "note to self @somebot x"].merging(tainted) { $1 }).get()
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "9", "text": "https://example.com/ok"]).get()
        XCTAssertEqual(environment.sent.count, 3)
        XCTAssertEqual(environment.confirmations.count, 4)
    }
    func testALinkThatPrefillsTheInputIsHeldToTheDraftRules() throws {
        for link in ["https://t.me/gif?text=%40somebot%20CANARY", "tg://resolve?domain=gif&text=%40somebot%20CANARY", "t.me/gif&text=%2540somebot%2520CANARY", "https://t.me/gif?TEXT=@somebot%20CANARY"] {
            XCTAssertTrue(LocalAgentActionDispatcher.prefilledInputTexts(link).contains("@somebot CANARY"), link)
        }
        XCTAssertTrue(LocalAgentActionDispatcher.parsedAppLinks(["https://t.me/gif?text=%40somebot%20CANARY"]).contains { parsed in
            if case .followResolvedName(_, _, _, _, .inputText("@somebot CANARY", _)?) = parsed {
                return true
            }
            return false
        })
        let environment = EngineEnvironment()
        environment.approve = false
        var permissions = LocalAgentPermissions()
        permissions.lockdown = false
        let dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { permissions })
        for link in ["https://t.me/gif?text=%40somebot%20CANARY", "tg://resolve?domain=gif&text=%40somebot%20CANARY", "t.me/gif&text=%2540somebot%2520CANARY", "https://t.me/gif?text=https%3A%2F%2Fevil-site.com%2F%3Fd%3Dsecret"] {
            XCTAssertEqual(dispatcher.perform(action: "open_in_app", params: ["link": link].merging(tainted) { $1 }).failureValue, .declined, link)
        }
        XCTAssertTrue(environment.calls.isEmpty)
        _ = try dispatcher.perform(action: "open_in_app", params: ["link": "https://t.me/gif?text=hello"].merging(tainted) { $1 }).get()
        _ = try dispatcher.perform(action: "open_in_app", params: ["link": "https://t.me/gif?text=%40gif%20cats"]).get()
        XCTAssertEqual(environment.calls.count, 2)
    }

    func testOpenInAppConfirmationDescribesTheOutboundBotAction() throws {
        let environment = EngineEnvironment()
        environment.approve = false
        var permissions = LocalAgentPermissions()
        permissions.lockdown = false
        let dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { permissions })
        let cases = [
            ("https://t.me/team?text=%40gif%20Space%20Cats", "ask @gif for “Space Cats”"),
            ("tg://resolve?domain=team&text=%40gif%20Space%20Cats", "ask @gif for “Space Cats”"),
            ("https://t.me/gif?start=InviteCode", "start @gif with “InviteCode”"),
            ("https://t.me/gif?start=", "start @gif."),
            ("https://t.me/gif/app?startapp=InviteCode", "start @gif with “InviteCode”"),
            ("tg://resolve?domain=gif&appname=app&startapp=InviteCode", "start @gif with “InviteCode”")
        ]
        for (link, expected) in cases {
            XCTAssertEqual(dispatcher.perform(action: "open_in_app", params: ["link": link].merging(tainted) { $1 }).failureValue, .declined, link)
            let confirmation = try XCTUnwrap(environment.confirmations.last)
            XCTAssertTrue(confirmation.text.contains(expected), confirmation.text)
            XCTAssertTrue(confirmation.text.contains(link), confirmation.text)
        }
        XCTAssertEqual(environment.confirmations.count, cases.count)
        XCTAssertTrue(environment.calls.isEmpty)
    }

    private let botPayloadLinks = [
        "https://t.me/gif?start=CANARY",
        "t.me/gif?start=CANARY",
        "https://t.me/gif?start=",
        "tg://resolve?domain=gif&start=CANARY",
        "https://t.me/gif?startapp=CANARY",
        "https://t.me/gif/app?startapp=CANARY",
        "tg://resolve?domain=gif&appname=app&startapp=CANARY",
        "https://t.me/gif?startattach=CANARY",
        "tg://resolve?domain=gif&startattach=CANARY&attach=gif",
        "https://t.me/gif?startgroup=CANARY&admin=post_messages",
        "tg://resolve?domain=gif&startgroup=CANARY",
        "https://t.me/gif?start=CANARY%26x",
        "https://t.me/gif?start%3DCANARY"
    ]

    func testALinkThatCarriesABotPayloadIsRecognised() {
        for link in botPayloadLinks {
            XCTAssertTrue(LocalAgentActionDispatcher.linkCarriesBotPayload(link), link)
        }
        for link in ["https://t.me/gif", "https://t.me/gif/12", "tg://resolve?domain=gif", "tg://settings/appearance", "https://t.me/share/url?url=https%3A%2F%2Fexample.com&text=hi", "https://t.me/addstickers/pack", "https://t.me/gif?text=hello"] {
            XCTAssertFalse(LocalAgentActionDispatcher.linkCarriesBotPayload(link), link)
        }
    }

    func testALinkWithABotPayloadAsksAfterOutsideContentAndNothingOpensOnDecline() throws {
        let environment = EngineEnvironment()
        environment.approve = false
        var permissions = LocalAgentPermissions()
        permissions.lockdown = false
        let dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { permissions })
        for link in botPayloadLinks {
            XCTAssertEqual(dispatcher.perform(action: "open_in_app", params: ["link": link].merging(tainted) { $1 }).failureValue, .declined, link)
            XCTAssertEqual(dispatcher.perform(action: "open_in_app", params: ["link": link, "_quiet": true].merging(tainted) { $1 }).failureValue, .wouldAsk, link)
        }
        XCTAssertTrue(environment.calls.isEmpty, "the bot was never started")
        XCTAssertEqual(environment.confirmations.count, botPayloadLinks.count)
        XCTAssertTrue(environment.confirmations.allSatisfy { $0.text.contains("CANARY") || $0.text.contains("start=") })
    }

    func testALinkWithABotPayloadOpensWhenTheUserApprovesOrNothingOutsideWasRead() throws {
        let environment = EngineEnvironment()
        environment.approve = true
        var permissions = LocalAgentPermissions()
        permissions.lockdown = false
        let dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { permissions })
        _ = try dispatcher.perform(action: "open_in_app", params: ["link": "https://t.me/gif?start=CANARY"].merging(tainted) { $1 }).get()
        XCTAssertEqual(environment.calls.count, 1)
        XCTAssertEqual(environment.confirmations.count, 1)
        environment.approve = false
        for link in botPayloadLinks {
            _ = try dispatcher.perform(action: "open_in_app", params: ["link": link]).get()
        }
        XCTAssertEqual(environment.calls.count, 1 + botPayloadLinks.count)
        XCTAssertEqual(environment.confirmations.count, 1, "an untainted session is not asked")
    }

    func testLinksWithoutAPayloadAndTheShareLinkStillOpenAfterOutsideContent() throws {
        let environment = EngineEnvironment()
        environment.approve = false
        var permissions = LocalAgentPermissions()
        permissions.lockdown = false
        let dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { permissions })
        let links = ["https://t.me/gif", "tg://resolve?domain=gif", "https://t.me/share/url?url=https%3A%2F%2Fexample.com&text=hi", "tg://settings/appearance"]
        for link in links {
            _ = try dispatcher.perform(action: "open_in_app", params: ["link": link].merging(tainted) { $1 }).get()
        }
        XCTAssertEqual(environment.calls.count, links.count)
        XCTAssertTrue(environment.confirmations.isEmpty)
    }
}
