#if canImport(CryptoKit)
import CryptoKit
#endif
import XCTest
import Postbox
import TelegramCore
@testable import LocalAgent

final class AIAssistantMarkdownTests: LocalAgentTestCase {
    func testLongChatsOpenWithTheLatestPageAndLoadOlderPages() {
        let records = (1 ... 130).map { AIAssistantRecord(id: Int32($0), outgoing: $0 % 2 == 0, text: "m\($0)", date: Int32($0)) }
        XCTAssertEqual(AIAssistantHistory.firstShown(records, page: 50, unread: 0), 81, "opens with the newest 50")
        XCTAssertEqual(AIAssistantHistory.firstShown(records, page: 50, unread: 70), 51, "keeps every unread message plus some context")
        XCTAssertEqual(AIAssistantHistory.firstShown(Array(records.prefix(20)), page: 50, unread: 0), 1)
        XCTAssertNil(AIAssistantHistory.firstShown([], page: 50, unread: 0))
        XCTAssertEqual(AIAssistantHistory.earlierPage(records, oldestShown: 81, page: 50), 31)
        XCTAssertEqual(AIAssistantHistory.earlierPage(records, oldestShown: 31, page: 50), 1)
        XCTAssertNil(AIAssistantHistory.earlierPage(records, oldestShown: 1, page: 50), "nothing older to load")
        XCTAssertNil(AIAssistantHistory.earlierPage(records, oldestShown: nil, page: 50))
    }

    func testCompactionConcealsEarlierMessagesOnlyAfterItsAnimation() {
        var records = (1 ... 24).map { AIAssistantRecord(id: Int32($0), outgoing: $0 % 2 == 0, text: "m\($0)", date: Int32($0)) }
        records.append(AIAssistantRecord(id: 25, outgoing: false, text: "", date: 25, widget: AIAssistantRecord.Widget(html: "compact", width: 0, height: 0, data: "running")))
        records.append(AIAssistantRecord(id: 26, outgoing: true, text: "after", date: 26))
        let isCompact: (AIAssistantRecord) -> Bool = { $0.widget?.html == "compact" }
        let isDone: (AIAssistantRecord) -> Bool = { $0.widget?.data == "done" }
        XCTAssertNil(AIAssistantHistory.concealPoint(records, isCompact: isCompact, isDone: isDone), "nothing is hidden while compacting")
        records[24].widget?.data = "done"
        let point = AIAssistantHistory.concealPoint(records, isCompact: isCompact, isDone: isDone)
        XCTAssertEqual(point, 24, "the 24 earlier messages go behind the compaction")
        XCTAssertEqual(AIAssistantHistory.shownStart(records, oldestShown: 1, concealPoint: point, showsEarlier: false, concealing: true), 0, "earlier messages stay while they dissolve")
        XCTAssertEqual(AIAssistantHistory.shownStart(records, oldestShown: 1, concealPoint: point, showsEarlier: false, concealing: false), 24, "then the compaction row is the first shown")
        XCTAssertEqual(AIAssistantHistory.shownStart(records, oldestShown: 1, concealPoint: point, showsEarlier: true, concealing: false), 0, "Show earlier brings them back")
        XCTAssertEqual(AIAssistantHistory.shownStart(records, oldestShown: 26, concealPoint: point, showsEarlier: true, concealing: false), 25, "paging still applies")
        XCTAssertNil(AIAssistantHistory.concealPoint(Array(records[24...]), isCompact: isCompact, isDone: isDone), "nothing earlier to hide")
        records.append(AIAssistantRecord(id: 27, outgoing: false, text: "", date: 27, widget: AIAssistantRecord.Widget(html: "compact", width: 0, height: 0, data: "running")))
        XCTAssertNil(AIAssistantHistory.concealPoint(records, isCompact: isCompact, isDone: isDone), "a newer compaction in progress keeps everything shown")
    }

    func testItalicStrikeSpoilerAndQuotes() {
        let parsed = AIAssistantMarkdown.parse("__soft__ ~~old~~ ||secret|| snake_case_name\n> quoted line\nnot a > quote")
        XCTAssertEqual(parsed.text, "soft old secret snake_case_name\nquoted line\nnot a > quote")
        let types = parsed.entities.map { "\($0.type)" }
        XCTAssertEqual(types, ["Italic", "Strikethrough", "Spoiler", "BlockQuote(isCollapsed: false)"])
        XCTAssertEqual(parsed.entities.last?.range, 32 ..< 43)
    }

    func testBoldCodeAndLinks() {
        let parsed = AIAssistantMarkdown.parse("Use **bold**, `code` and [docs](https://example.com).")
        XCTAssertEqual(parsed.text, "Use bold, code and docs.")
        XCTAssertEqual(parsed.entities.map(\.range), [4 ..< 8, 10 ..< 14, 19 ..< 23])
        XCTAssertEqual(parsed.entities.map(\.type), [.Bold, .Code, .TextUrl(url: "https://example.com")])
    }

    func testReplyContextQuotesTheRepliedMessage() {
        let own = AIAssistantRecord(id: 3, outgoing: true, text: "make a voxel dog", date: 1, attachment: AIAssistantRecord.Attachment(fileName: "a", name: "dog.jpg", mimeType: "image/jpeg", size: 10))
        let context = AIAssistantHistory.replyContext(own)
        XCTAssertTrue(context.contains("their own earlier message"))
        XCTAssertTrue(context.contains("make a voxel dog; attached file dog.jpg"))
        let reply = AIAssistantHistory.replyContext(AIAssistantRecord(id: 4, outgoing: false, text: String(repeating: "x", count: 900), date: 2))
        XCTAssertTrue(reply.contains("your earlier reply"))
        XCTAssertTrue(reply.contains(String(repeating: "x", count: 800) + "…"))
        let old = try? JSONDecoder().decode(AIAssistantRecord.self, from: Data(#"{"id":1,"outgoing":true,"text":"hi","date":1,"kind":"text"}"#.utf8))
        XCTAssertNotNil(old, "history saved before replies still loads")
        XCTAssertNil(old?.replyTo)
    }

    func testPersonLinksBecomeMentions() {
        let parsed = AIAssistantMarkdown.parse("[Roman](tg://user?id=42) and [chat](tg://user?id=-5) said hi")
        XCTAssertEqual(parsed.text, "Roman and [chat](tg://user?id=-5) said hi")
        XCTAssertEqual(parsed.entities.first?.type, .TextMention(peerId: PeerId(42)))
        XCTAssertEqual(parsed.entities.first?.range, 0 ..< 5)
    }

    func testACodeBlockWrittenWithWindowsLineEndsKeepsItsLanguage() {
        for display in [false, true] {
            let parsed = AIAssistantMarkdown.parse("Run:\r\n```bash\r\necho hi\r\n```\r\nDone", display: display)
            XCTAssertEqual(parsed.entities.first?.type, .Pre(language: "bash"), "display \(display)")
            for input in ["```\r\ncode\r\n```", "```two words\r\ncode\r\n```", "```. \r\ncode\r\n```", "```swift \r\nlet a = 1\r\n```\r\n**b**"] {
                let unix = input.replacingOccurrences(of: "\r\n", with: "\n")
                XCTAssertEqual(AIAssistantMarkdown.parse(input, display: display).entities.map(\.type), AIAssistantMarkdown.parse(unix, display: display).entities.map(\.type), "\(input.debugDescription) reads like the same text with Unix line ends, display \(display)")
            }
        }
    }

    func testFencedCodeKeepsLanguage() {
        let parsed = AIAssistantMarkdown.parse("Run:\n```bash\necho hi\n```\nDone")
        XCTAssertEqual(parsed.text, "Run:\necho hi\nDone")
        XCTAssertEqual(parsed.entities.first?.type, .Pre(language: "bash"))
        XCTAssertEqual(parsed.entities.first?.range, 5 ..< 12)
    }

    func testHeadingsBecomeBold() {
        let parsed = AIAssistantMarkdown.parse("## Summary\nAll good")
        XCTAssertEqual(parsed.text, "Summary\nAll good")
        XCTAssertEqual(parsed.entities.first?.type, .Bold)
        XCTAssertEqual(parsed.entities.first?.range, 0 ..< 7)
    }

    func testRepliesKeepWholeCharactersAndOnlyMarkTruncatedText() {
        let body = String(repeating: "x", count: 799) + "👩\u{200D}🔬"
        let content = String(repeating: "y", count: 3_999) + "e\u{301}"
        for suffix in ["", "!"] {
            let mark = suffix.isEmpty ? "" : "…"
            let widget = AIAssistantRecord.Widget(html: "", width: 0, height: 0, data: content + suffix)
            let record = AIAssistantRecord(id: 1, outgoing: false, text: body + suffix, date: 1, widget: widget)
            let reply = AIAssistantHistory.replyContext(record)
            XCTAssertTrue(reply.contains("«\(body)\(mark); widget card; its content: \(content)\(mark)»"))
        }
    }

    func testReplyToAWidgetCarriesItsContent() {
        var record = AIAssistantRecord(id: 1, outgoing: false, text: "", date: 1)
        record.widget = .init(html: "<html><style>td{color:red}</style><script>var x=1</script><table><tr><td>PR #12 Fix login</td><td>open</td></tr></table></html>", width: 0, height: 0, name: "prs")
        let fromHTML = AIAssistantHistory.replyContext(record)
        XCTAssertTrue(fromHTML.contains("widget prs; its content: PR #12 Fix login open"), fromHTML)
        XCTAssertFalse(fromHTML.contains("var x"))
        XCTAssertFalse(fromHTML.contains("color:red"))
        record.widget = .init(html: "<div id=app></div>", width: 0, height: 0, name: "prs", data: "{\"items\":[\"PR #12\"]}")
        XCTAssertTrue(AIAssistantHistory.replyContext(record).contains("its content: {\"items\":[\"PR #12\"]}"))
        record.widget = .init(html: String(repeating: "<p>row</p>", count: 2000), width: 0, height: 0)
        XCTAssertTrue(AIAssistantHistory.replyContext(record).contains("…»"))
    }

    func testFormulasWantPage() {
        for text in ["\\(\\displaystyle e^{i\\pi} + 1 = 0\\)", "Euler: $e^{i\\pi}+1=0$", "where $\\alpha$ is small", "\\[\nx^2\n\\]", "$$a^2$$"] {
            XCTAssertTrue(AIAssistantMarkdown.wantsPage(text), text)
        }
        for text in ["costs $5 and $10", "`$x^2$` in code", "echo $PATH_X and $HOME", "plain (x)", "```\n\\(x\\)\n```"] {
            XCTAssertFalse(AIAssistantMarkdown.wantsPage(text), text)
        }
    }

    func testBareLinksAreDetectedAndUnclosedMarkersStay() {
        let parsed = AIAssistantMarkdown.parse("See https://telegram.org and 2 ** 3")
        XCTAssertEqual(parsed.text, "See https://telegram.org and 2 ** 3")
        XCTAssertEqual(parsed.entities.map(\.type), [.Url])
    }

    func testUrlInCodeSpanBecomesALink() {
        let parsed = AIAssistantMarkdown.parse("Live at `https://app1.tgcloud.ai/` via `npx tgcloud push`")
        XCTAssertEqual(parsed.text, "Live at https://app1.tgcloud.ai/ via npx tgcloud push")
        XCTAssertEqual(parsed.entities.map(\.type), [.Url, .Code])
        XCTAssertEqual(parsed.entities.first?.range, 8 ..< 32)
    }

    func testEmojiOffsetsAreUTF16() {
        let parsed = AIAssistantMarkdown.parse("👋 **hi**")
        XCTAssertEqual(parsed.text, "👋 hi")
        XCTAssertEqual(parsed.entities.first?.range, 3 ..< 5)
    }
}

final class AIAssistantHistoryTests: LocalAgentTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ai-assistant-tests-\(UUID().uuidString)")
        AIAssistantTestStorage.configure(directory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testARecordNumberIsNotGivenAgainWhileTheChatIsOpen() {
        let history = AIAssistantHistory(directory: directory)
        let first = history.append(outgoing: true, text: "question")
        let second = history.append(outgoing: false, text: "answer")
        history.remove(ids: [second.id])
        let third = history.append(outgoing: false, text: "another answer")
        XCTAssertGreaterThan(third.id, second.id, "whatever still refers to the removed answer by its number must not find this one")
        history.clear()
        let fourth = history.append(outgoing: true, text: "after clearing")
        XCTAssertGreaterThan(fourth.id, third.id)
        XCTAssertGreaterThan(first.id, 0)
        let reopened = AIAssistantHistory(directory: directory)
        XCTAssertEqual(reopened.append(outgoing: false, text: "next").id, fourth.id + 1)
    }

    func testARecordWithTheLargestNumberDoesNotStopTheChat() {
        let history = AIAssistantHistory(directory: directory)
        history.append(outgoing: true, text: "one")
        history.update(id: 1) { $0 = AIAssistantRecord(id: Int32.max, outgoing: $0.outgoing, text: $0.text, date: $0.date, kind: $0.kind) }
        XCTAssertEqual(history.append(outgoing: false, text: "two").id, Int32.max, "a damaged file must not be able to crash the app at the next message")
    }

    func testARecordNumberIsNotGivenAgainInAChatOpenedFromItsFile() {
        let written = AIAssistantHistory(directory: directory)
        written.append(outgoing: true, text: "question")
        written.append(outgoing: false, text: "answer")
        let last = written.append(outgoing: false, text: "a card")
        AIAssistantHistory.flushAll()

        let history = AIAssistantHistory(directory: directory)
        XCTAssertEqual(history.records.map(\.id), written.records.map(\.id))
        history.remove(ids: [last.id])
        let next = history.append(outgoing: false, text: "another")
        XCTAssertGreaterThan(next.id, last.id, "a job that still updates the removed card by its number must not find this record")
        history.clear()
        XCTAssertGreaterThan(history.append(outgoing: true, text: "after clearing").id, next.id)
    }

    func testNumbersAHealthyFileCannotHaveAreGivenAgainInOrder() {
        let written = AIAssistantHistory(directory: directory)
        for text in ["one", "two", "three", "four"] {
            written.append(outgoing: text == "one", text: text)
        }
        written.update(id: 2) { $0.id = 3 }
        written.update(id: 4) { $0.id = Int32.max; $0.replyTo = 3 }
        written.update(id: 1) { $0.replyTo = 77 }
        AIAssistantHistory.flushAll()

        let history = AIAssistantHistory(directory: directory)
        XCTAssertEqual(history.records.map(\.text), ["one", "two", "three", "four"])
        XCTAssertEqual(history.records.map(\.id), [1, 2, 3, 4], "two records with one number, or a number no chat can reach, would be mixed up by everything that goes by the number")
        XCTAssertEqual(history.records[3].replyTo, 2, "a reply keeps pointing at the record it pointed at: the first one with that number")
        XCTAssertNil(history.records[0].replyTo, "a reply to a record that isn't there points at nothing")
        XCTAssertEqual(history.append(outgoing: false, text: "five").id, 5)
        XCTAssertLessThan(history.nextId, AIAssistantHistory.idCeiling)

        let far = AIAssistantHistory(directory: directory.appendingPathComponent("far"))
        far.append(outgoing: true, text: "a")
        far.append(outgoing: false, text: "b")
        far.update(id: 2) { $0.id = AIAssistantHistory.idCeiling + 5 }
        AIAssistantHistory.flushAll()
        XCTAssertEqual(AIAssistantHistory(directory: directory.appendingPathComponent("far")).records.map(\.id), [1, 2], "a number past the ceiling runs into the numbers of the next chat")

        let healthy = AIAssistantHistory(directory: directory.appendingPathComponent("healthy"))
        healthy.append(outgoing: true, text: "a")
        let kept = healthy.append(outgoing: false, text: "b")
        healthy.append(outgoing: false, text: "c")
        healthy.remove(ids: [1])
        AIAssistantHistory.flushAll()
        XCTAssertEqual(AIAssistantHistory(directory: directory.appendingPathComponent("healthy")).records.map(\.id), [kept.id, kept.id + 1], "numbers that only have gaps are left alone")
    }

    func testRecordsPersistAndIdsGrow() {
        let history = AIAssistantHistory(directory: directory)
        let first = history.append(outgoing: true, text: "hello")
        let second = history.append(outgoing: false, text: "hi")
        XCTAssertEqual(second.id, first.id + 1)
        XCTAssertGreaterThan(second.date, first.date)

        let reloaded = AIAssistantHistory(directory: directory)
        XCTAssertEqual(reloaded.records, history.records)
        reloaded.remove(ids: [first.id])
        XCTAssertEqual(AIAssistantHistory(directory: directory).records.map(\.text), ["hi"])
    }

    func testVoiceFilesAreRemovedWithTheirRecords() throws {
        let history = AIAssistantHistory(directory: directory)
        let name = try XCTUnwrap(history.storeVoice(Data([1, 2, 3])))
        let voice = AIAssistantRecord.Voice(fileName: name, duration: 2, waveform: nil, size: 3)
        let record = history.append(outgoing: true, text: "", voice: voice)
        XCTAssertTrue(FileManager.default.fileExists(atPath: history.voiceURL(voice).path))
        history.remove(ids: [record.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.voiceURL(voice).path))
    }

    func testAttachmentFilesPersistAndAreRemovedWithTheirRecords() throws {
        let history = AIAssistantHistory(directory: directory)
        let name = try XCTUnwrap(history.storeAttachment(Data([4, 5]), name: "../Report.final.PDF"))
        XCTAssertTrue(name.hasSuffix(".PDF"))
        let attachment = AIAssistantRecord.Attachment(fileName: name, name: "Report.final.PDF", mimeType: "application/pdf", size: 2)
        let record = history.append(outgoing: true, text: "summarise", attachment: attachment)
        XCTAssertEqual(AIAssistantHistory(directory: directory).records.last?.attachment, attachment)
        XCTAssertEqual(try Data(contentsOf: history.attachmentURL(attachment)), Data([4, 5]))
        history.remove(ids: [record.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.attachmentURL(attachment).path))
    }

    func testHistoryIsCapped() {
        let history = AIAssistantHistory(directory: directory)
        for index in 0 ..< AIAssistantHistory.limit + 5 {
            history.append(outgoing: index % 2 == 0, text: "\(index)")
        }
        XCTAssertEqual(history.records.count, AIAssistantHistory.limit)
        XCTAssertEqual(history.records.first?.text, "5")
    }

    func testPreviewFlattensLineFeedsAfterLimitingUTF16() {
        let record = AIAssistantRecord(id: 1, outgoing: false, text: "e\u{301}\r\n🌙", date: 1)
        let raw = AIAssistantPreview(records: [record])
        XCTAssertTrue(raw.text.utf8.elementsEqual("e\u{301}\r 🌙".utf8))
        let prefix = String(repeating: "a", count: 399_998)
        let whole = AIAssistantPreview(records: [record], parsedText: prefix + "🌙")
        XCTAssertEqual(whole.text, prefix + "🌙")
        let split = AIAssistantPreview(records: [record], parsedText: prefix + "\n🌙")
        XCTAssertEqual(split.text, prefix + " \u{FFFD}")
    }

    func testPreviewDescribesVoiceAndStripsMarkdown() {
        XCTAssertEqual(AIAssistantPreview(records: [AIAssistantRecord(id: 1, outgoing: true, text: "", date: 1, voice: .init(fileName: "a", duration: 1, waveform: nil, size: 1))]).text, "Voice message")
        XCTAssertEqual(AIAssistantPreview(records: [AIAssistantRecord(id: 1, outgoing: false, text: "**Done**\nnext", date: 1)], parsedText: "Done\nnext").text, "Done next")
        XCTAssertEqual(AIAssistantPreview(records: [AIAssistantRecord(id: 1, outgoing: false, text: "Two backticks open inline code:\n``", date: 1)]).text, "Two backticks open inline code: ``", "a saved reply is finished, so the marks it ends with are its own")
        XCTAssertEqual(AIAssistantPreview(records: [AIAssistantRecord(id: 1, outgoing: true, text: "", date: 1, attachment: .init(fileName: "f", name: "report.pdf", mimeType: "application/pdf", size: 1))]).text, "report.pdf")
        func widget(_ html: String, data: String? = nil, name: String? = nil) -> String {
            return AIAssistantPreview(records: [AIAssistantRecord(id: 1, outgoing: false, text: "", date: 1, widget: .init(html: html, width: 0, height: 0, name: name, data: data))]).text
        }
        XCTAssertEqual(widget("<div></div>", data: #"{"v":1,"state":"done","total":6,"steps":[]}"#), "✅ Done · 6 steps")
        XCTAssertEqual(widget("<div></div>", data: #"{"v":1,"state":"running","total":1,"steps":[],"ti":"Checking facts"}"#), "⏳ Checking facts · 1 step")
        XCTAssertEqual(widget("<div></div>", data: #"{"title":"Send to “Mom”?","text":"x","action":"Send","state":"pending"}"#), "❓ Send to “Mom”?")
        XCTAssertEqual(widget("<html><head><title>Weather in Dubai</title></head></html>"), "Weather in Dubai")
        XCTAssertEqual(widget("<body><h2>Top &amp; trending</h2></body>"), "Top & trending")
        XCTAssertEqual(widget("<div></div>", name: "crypto_prices"), "crypto prices")
        XCTAssertEqual(widget("<div></div>"), "Widget")
        XCTAssertEqual(AIAssistantPreview(records: [AIAssistantRecord(id: 1, outgoing: true, text: "", date: 1, attachment: .init(fileName: "f", name: "photo.jpg", mimeType: "image/jpeg", size: 1, width: 10, height: 10))]).text, "Photo")
    }
}

final class AIAssistantConnectionTests: LocalAgentTestCase {
    func testAssistantContactLookupsKeepApproximatePresence() {
        let now: Int32 = 1000
        for hidden in [true, false] {
            let presence = EnginePeer.Presence(status: .recently(isHidden: hidden), lastActivity: now)
            XCTAssertEqual(TelegramAgentEnvironment.lastSeen(presence, now: now), "recently")
        }
        let online = EnginePeer.Presence(status: .present(until: now + 30), lastActivity: now)
        XCTAssertEqual(TelegramAgentEnvironment.lastSeen(online, now: now), "online")
    }

    func testStatusTextFollowsHarnessPhase() {
        XCTAssertEqual(AIAssistantConnection.notRunning.statusText, "Dictator isn't running")
        XCTAssertEqual(AIAssistantConnection.connected(LocalAgentStatus(paired: false, pairingRequested: true)).statusText, "waiting for approval")
        XCTAssertEqual(AIAssistantConnection.connected(LocalAgentStatus(phase: .ready, ready: true, paired: true)).statusText, "choose a model in Dictator")
        XCTAssertEqual(AIAssistantConnection.connected(LocalAgentStatus(phase: .provisioning, detail: "Downloading Debian", paired: true, hasKey: true)).statusText, "setting up · downloading debian")
        XCTAssertEqual(AIAssistantConnection.connected(LocalAgentStatus(phase: .ready, ready: false, paired: true, hasKey: true)).statusText, "connecting…")
        let online = AIAssistantConnection.connected(LocalAgentStatus(phase: .ready, ready: true, paired: true, hasKey: true))
        XCTAssertEqual(online.chatStatusText, "AI assistant")
        XCTAssertEqual(online.statusText, "online")
        XCTAssertEqual(AIAssistantConnection.connected(LocalAgentStatus(phase: .ready, ready: true, paired: true)).chatStatusText, "choose a model in Dictator")
        XCTAssertTrue(online.isOnline)
        XCTAssertEqual(online.settingsText, "Online")
    }

    func testStatusDecodesHarnessJSON() {
        let status = LocalAgentStatus(["phase": "ready", "ready": true, "paired": true, "provider": "openrouter", "providerTitle": "OpenRouter", "model": "m", "voice": true, "plugins": ["whisper"]])
        XCTAssertEqual(status.phase, .ready)
        XCTAssertTrue(status.voice)
        XCTAssertEqual(status.plugins, ["whisper"])
        XCTAssertEqual(LocalAgentStatus(["phase": "bogus"]).phase, .stopped)
    }

    func testACrashedHarnessIsRelaunchedAtMostOnceAMinuteAndOnlyWhenTheAssistantIsOn() {
        let defaults = UserDefaults(suiteName: "ai-assistant-tests-\(UUID().uuidString)")!
        let service = AIAssistantService(defaults: defaults)
        var launches = 0
        service.relaunchHarness = { launches += 1 }
        let start = Date()
        service.relaunchAfterCrash(now: start)
        drainMain()
        XCTAssertEqual(launches, 0, "an assistant the user never turned on stays off")
        service.isEnabled = true
        service.relaunchAfterCrash(now: start)
        service.relaunchAfterCrash(now: start.addingTimeInterval(10))
        drainMain()
        XCTAssertEqual(launches, 1)
        service.relaunchAfterCrash(now: start.addingTimeInterval(AIAssistantService.relaunchInterval + 1))
        drainMain()
        XCTAssertEqual(launches, 2)
    }

    func testUnlinkingInTheHarnessTurnsTheAssistantOffSoItIsNotRelaunched() {
        let defaults = UserDefaults(suiteName: "ai-assistant-tests-\(UUID().uuidString)")!
        let service = AIAssistantService(defaults: defaults)
        service.isEnabled = true
        var launches = 0
        service.relaunchHarness = { launches += 1 }
        service.apply(.connected(LocalAgentStatus(["phase": "ready", "ready": true, "paired": false, "pairingRequested": true])))
        drainMain()
        XCTAssertTrue(service.isEnabled, "a harness asking to pair again keeps the assistant on")
        service.apply(.connected(LocalAgentStatus(["phase": "ready", "ready": true, "paired": true])))
        drainMain()
        XCTAssertTrue(service.isEnabled)
        service.apply(.connected(LocalAgentStatus(["phase": "ready", "ready": true, "paired": false])))
        drainMain()
        XCTAssertFalse(service.isEnabled)
        service.relaunchAfterCrash()
        drainMain()
        XCTAssertEqual(launches, 0, "an unlinked harness that quits stays quit")
        service.apply(.notRunning)
        drainMain()
        XCTAssertFalse(service.isEnabled)
    }

    func testAHarnessThatStayedHealthyAfterARelaunchIsRelaunchedAgainAtOnceButACrashLoopWaits() {
        let defaults = UserDefaults(suiteName: "ai-assistant-tests-\(UUID().uuidString)")!
        let service = AIAssistantService(defaults: defaults)
        service.isEnabled = true
        var launches = 0
        service.relaunchHarness = { launches += 1 }
        let start = Date()
        service.relaunchAfterCrash(now: start)
        service.noteHealthy(now: start.addingTimeInterval(5))
        service.relaunchAfterCrash(now: start.addingTimeInterval(6))
        drainMain()
        XCTAssertEqual(launches, 1, "a harness that dies again before running healthy is a crash loop")
        service.noteHealthy(now: start.addingTimeInterval(AIAssistantService.healthyUptime + 1))
        service.relaunchAfterCrash(now: start.addingTimeInterval(AIAssistantService.healthyUptime + 2))
        drainMain()
        XCTAssertEqual(launches, 2, "a harness that ran healthy after the relaunch comes back without the minute wait")
        service.relaunchAfterCrash(now: start.addingTimeInterval(AIAssistantService.healthyUptime + 4))
        drainMain()
        XCTAssertEqual(launches, 2, "dying again right after that relaunch waits again")
    }

    func testAHarnessThatQuitIsNotRelaunchedByALeftoverSharedSocketButACrashedOneIs() {
        let leftoverShared = ScriptedAgentServer("quit-shared")
        defer { leftoverShared.stop() }
        let crashed = ScriptedAgentServer("quit-primary")
        defer { crashed.stop() }
        var primary = NSTemporaryDirectory() + "absent-\(UUID().uuidString).sock"
        let defaults = UserDefaults(suiteName: "ai-assistant-tests-\(UUID().uuidString)")!
        let service = AIAssistantService(defaults: defaults, passcodeGate: LocalAgentPasscodeGate(locked: false), makeClient: {
            LocalAgentClient(socketPath: [primary, leftoverShared.path].first(where: LocalAgentClient.isSocket) ?? primary, requirement: nil)
        })
        service.primarySocket = { primary }
        service.isEnabled = true
        var launches = 0
        service.relaunchHarness = { launches += 1 }

        service.poll()
        drainMain()
        XCTAssertEqual(service.currentConnection, .notRunning)
        XCTAssertEqual(launches, 0, "a quit removes the harness socket; a shared socket it never served refuses but is no crash")

        primary = crashed.path
        service.poll()
        drainMain()
        XCTAssertEqual(service.currentConnection, .notRunning)
        XCTAssertEqual(launches, 1, "a crash leaves the harness socket behind, and that still brings the harness back")
    }

    func testTheSwitchSurvivesAnUnverifiedPairing() {
        let unverified = LocalAgentStatus(["phase": "ready", "paired": false, "pairing": "unverified"])
        XCTAssertTrue(unverified.assistantEnabled(current: true))
        XCTAssertFalse(unverified.assistantEnabled(current: false))
        XCTAssertTrue(LocalAgentStatus(["paired": true, "pairing": "unverified"]).assistantEnabled(current: true))
        XCTAssertFalse(LocalAgentStatus(["paired": true, "pairing": "unverified"]).paired, "unverified is not paired for chatting or actions")
        XCTAssertFalse(LocalAgentStatus(["paired": false, "pairing": "unpaired"]).assistantEnabled(current: true))
        XCTAssertFalse(LocalAgentStatus(["paired": false]).assistantEnabled(current: true), "an older Dictator without the field")
        XCTAssertTrue(LocalAgentStatus(["paired": false, "pairingRequested": true]).assistantEnabled(current: true))
        XCTAssertTrue(LocalAgentStatus(["paired": true, "pairing": "paired"]).assistantEnabled(current: false))
        let defaults = UserDefaults(suiteName: "ai-assistant-tests-\(UUID().uuidString)")!
        let service = AIAssistantService(defaults: defaults)
        service.apply(.connected(LocalAgentStatus(["phase": "ready", "ready": true, "paired": true, "pairing": "paired"])))
        drainMain()
        XCTAssertTrue(service.isEnabled)
        service.apply(.connected(unverified))
        drainMain()
        XCTAssertTrue(service.isEnabled, "a locked Keychain in Dictator isn't a disconnect")
        service.apply(.notRunning)
        drainMain()
        XCTAssertTrue(service.isEnabled, "no status while Dictator restarts")
        service.apply(.connected(LocalAgentStatus(["paired": false, "pairing": "unpaired"])))
        drainMain()
        XCTAssertFalse(service.isEnabled)
    }

    func testPairingRequestFiresOncePerRequest() {
        let defaults = UserDefaults(suiteName: "ai-assistant-tests-\(UUID().uuidString)")!
        let service = AIAssistantService(defaults: defaults)
        var requests = 0
        service.onPairingRequested = { requests += 1 }
        let waiting = AIAssistantConnection.connected(LocalAgentStatus(paired: false, pairingRequested: true))
        service.apply(waiting)
        service.apply(waiting)
        drainMain()
        XCTAssertEqual(requests, 1)
        service.apply(.connected(LocalAgentStatus(paired: false)))
        service.apply(waiting)
        drainMain()
        XCTAssertEqual(requests, 2)
        XCTAssertFalse(service.isEnabled)
        service.apply(.connected(LocalAgentStatus(phase: .ready, ready: true, paired: true)))
        drainMain()
        XCTAssertTrue(service.isEnabled)
    }

    func testPairingRequestRecoversAfterLateHandlerBlockedPresentationDisconnectAndActivation() {
        let server = ScriptedAgentServer("pairing-prompt")
        defer { server.stop() }
        let pending = #"{"paired":false,"pairingRequested":true,"lockdown":false}"#
        server.serve([.answer(200, pending), .answer(200, pending)])
        let defaults = UserDefaults(suiteName: "ai-assistant-tests-\(UUID().uuidString)")!
        let service = AIAssistantService(defaults: defaults, makeClient: {
            LocalAgentClient(socketPath: server.path, requirement: nil)
        })
        let waiting = AIAssistantConnection.connected(LocalAgentStatus(paired: false, pairingRequested: true))
        service.apply(waiting)
        drainMain()

        var allowPresentation = false
        var attempts = 0
        var presented = 0
        let firstPresentation = expectation(description: "Pending pairing presented on refresh")
        service.presentPairingRequest = {
            attempts += 1
            guard allowPresentation else { return false }
            presented += 1
            if presented == 1 {
                firstPresentation.fulfill()
            }
            return true
        }
        service.refreshPairingPrompt(force: true)
        XCTAssertEqual(attempts, 1, "refreshing after installing the handler checks an already pending pairing request")
        XCTAssertEqual(presented, 0)

        allowPresentation = true
        wait(for: [firstPresentation], timeout: 5)
        XCTAssertEqual(attempts, 2, "a blocked presentation does not latch pairingPresented")
        XCTAssertEqual(presented, 1)

        service.apply(waiting)
        drainMain()
        XCTAssertEqual(presented, 1, "already presented pairing does not duplicate on polls")

        service.apply(.notRunning)
        drainMain()
        service.apply(waiting)
        drainMain()
        XCTAssertEqual(presented, 2, "disconnecting resets pairingPresented for the next connection")

        service.refreshPairingPrompt(force: true)
        drainMain()
        XCTAssertEqual(presented, 3, "app activation or deep link forces re-presentation while pairing is pending")
    }

    func testEndToEndUnixSocketPairingFlowRecoversAndCompletes() {
        let server = ScriptedAgentServer("pairing-e2e")
        defer { server.stop() }
        let waitingBody = #"{"phase":"stopped","ready":false,"paired":false,"pairingRequested":true,"lockdown":false}"#
        let pairedBody = #"{"phase":"ready","ready":true,"paired":true,"pairingRequested":false,"lockdown":false}"#
        server.serve([
            .answer(200, waitingBody),
            .answer(200, waitingBody),
            .answer(200, #"{"ok":true}"#),
            .answer(200, pairedBody),
            .answer(200, pairedBody),
        ])

        let defaults = UserDefaults(suiteName: "ai-assistant-socket-tests-\(UUID().uuidString)")!
        let gate = LocalAgentPasscodeGate(locked: false)
        let service = AIAssistantService(defaults: defaults, passcodeGate: gate, makeClient: {
            LocalAgentClient(socketPath: server.path, requirement: nil)
        })
        defer { service.stop() }

        var unlocked = false
        var attempts = 0
        var presented = 0
        let firstAttempt = expectation(description: "blocked attempt while locked")
        let unlockedPresent = expectation(description: "presented after unlock")
        service.presentPairingRequest = {
            attempts += 1
            if !unlocked {
                firstAttempt.fulfill()
                return false
            }
            presented += 1
            if presented == 1 {
                unlockedPresent.fulfill()
            }
            return true
        }

        service.refresh()
        wait(for: [firstAttempt], timeout: 5)
        XCTAssertEqual(presented, 0)

        unlocked = true
        service.refreshPairingPrompt(force: true)
        wait(for: [unlockedPresent], timeout: 5)
        XCTAssertEqual(presented, 1)

        let pairDone = expectation(description: "pair over unix socket")
        var pairError: LocalAgentError?
        let disposable = service.pair().start(next: { _ in
            pairDone.fulfill()
        }, error: { error in
            pairError = error
            pairDone.fulfill()
        })
        defer { disposable.dispose() }
        wait(for: [pairDone], timeout: 5)
        XCTAssertNil(pairError)

        let deadline = Date().addingTimeInterval(3)
        while service.currentConnection.status?.paired != true && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(service.currentConnection.status?.paired, true)
        XCTAssertEqual(service.currentConnection.status?.pairingRequested, false)
        XCTAssertTrue(server.requests.contains(where: { $0.contains("POST /v1/pair ") }))
    }

    private func drainMain() {
        let done = expectation(description: "main")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 2)
    }
}

final class AIAssistantWidgetTests: LocalAgentTestCase {
    func testWidgetsAreParsedAndKeptInHistory() throws {
        XCTAssertNil(AIAssistantRecord.Widget(nil))
        XCTAssertNil(AIAssistantRecord.Widget(["html": ""]))
        let widget = try XCTUnwrap(AIAssistantRecord.Widget(["html": "<b>31°C</b>", "width": 900, "height": NSNumber(value: 120)]))
        XCTAssertEqual(widget, AIAssistantRecord.Widget(html: "<b>31°C</b>", width: 600, height: 120))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ai-widgets-\(UUID().uuidString)")
        AIAssistantTestStorage.configure(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = AIAssistantHistory(directory: directory)
        history.append(outgoing: false, text: "", widget: widget)
        XCTAssertEqual(AIAssistantHistory(directory: directory).records.last?.widget, widget)
        XCTAssertEqual(AIAssistantPreview(records: history.records).text, "Widget")
    }

    func testSelectedMessagesBecomeOneOrderedContextForTheAgent() throws {
        let utc = TimeZone(identifier: "UTC")!
        let selected = [
            AIAssistantRecord.Quote.Selected(id: 12, date: 1_793_436_300, author: "Fela", text: "So there's no flashing in the screen"),
            AIAssistantRecord.Quote.Selected(id: 10, date: 1_793_436_120, author: "Fela", text: "By the way, you're supposed to run the highlight on a worker thread"),
            AIAssistantRecord.Quote.Selected(id: 11, date: 1_793_436_200, author: "Mike", text: ""),
        ]
        let transcript = AIAssistantRecord.Quote.selectionTranscript(selected, timeZone: utc)
        let lines = transcript.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("message id 10] Fela: By the way"), "messages are in chat order")
        XCTAssertTrue(lines[1].contains("message id 11] Mike: [message without text]"))
        XCTAssertTrue(lines[2].hasSuffix("Fela: So there's no flashing in the screen"))

        let quote = AIAssistantRecord.Quote(peer: 42, namespace: AIAssistantRecord.Quote.selectionNamespace, id: 1, chat: "Fela", author: "3 Selected Messages", text: "Fela: By the way…", messages: transcript)
        XCTAssertTrue(quote.isSynthetic)
        XCTAssertTrue(quote.context.hasPrefix("[The user selected these messages in the Telegram chat Fela (chat id 42)"))
        XCTAssertTrue(quote.context.contains(transcript))
        let restored = try JSONDecoder().decode(AIAssistantRecord.Quote.self, from: JSONEncoder().encode(quote))
        XCTAssertEqual(restored, quote)
        let old = try JSONDecoder().decode(AIAssistantRecord.Quote.self, from: Data(#"{"peer":1,"namespace":0,"id":5,"chat":"A","author":"B","text":"hi"}"#.utf8))
        XCTAssertNil(old.messages, "quotes saved before selections still load")
        XCTAssertFalse(old.isSynthetic)
    }

    func testQuotesAndSelectionsKeepTheSameCharacterBoundary() {
        let body = String(repeating: "a", count: 1_499) + "🏳\u{FE0F}\u{200D}🌈"
        for suffix in ["", "b"] {
            let text = body + suffix
            let expected = body + (suffix.isEmpty ? "" : "…")
            let quote = AIAssistantRecord.Quote(peer: 1, namespace: 0, id: 1, chat: "Group", author: "A", text: text)
            XCTAssertTrue(quote.context.contains("«\(expected)»"))
            let selected = AIAssistantRecord.Quote.Selected(id: 1, date: 0, author: "A", text: text)
            XCTAssertTrue(AIAssistantRecord.Quote.selectionTranscript([selected]).hasSuffix(expected))
        }
    }

    func testAHugeSelectionIsClippedAndSaysHowManyMessagesDidNotFit() {
        let long = String(repeating: "a", count: 5_000)
        let selected = (1 ... 40).map { AIAssistantRecord.Quote.Selected(id: Int32($0), date: 0, author: "A", text: long) }
        let transcript = AIAssistantRecord.Quote.selectionTranscript(selected)
        XCTAssertLessThanOrEqual(transcript.count, AIAssistantRecord.Quote.selectionLimit + 200)
        XCTAssertTrue(transcript.components(separatedBy: "\n").first?.hasSuffix("…") == true, "each message is clipped")
        XCTAssertTrue(transcript.hasSuffix("more selected messages that did not fit"))
    }
}

final class AIAssistantServiceNoteTests: LocalAgentTestCase {
    func testTheReviewerLineBecomesItsOwnNote() {
        let improved = AIAssistantServiceNote.split("**Background task done:** Report\n\nAll good.\n\n_✓ Improved after a reviewer agent's check_")
        XCTAssertEqual(improved.body, "**Background task done:** Report\n\nAll good.")
        XCTAssertEqual(improved.note, "✓ Improved after a reviewer agent's check")
        let checked = AIAssistantServiceNote.split("Done.\n\n_✓ Checked by a reviewer agent_\n")
        XCTAssertEqual(checked.body, "Done.")
        XCTAssertEqual(checked.note, "✓ Checked by a reviewer agent")
    }

    func testOnlyATerminalNoteMayBeFollowedByWhitespace() {
        let reply = "Report\n\n_✓ Checked_"
        for suffix in ["", "\r\n", "\u{00a0}", "\u{2028}\t", "\u{3000}"] {
            let split = AIAssistantServiceNote.split(reply + suffix)
            XCTAssertEqual(split.body, "Report")
            XCTAssertEqual(split.note, "✓ Checked")
        }
        for suffix in ["!", "...\n", "\u{301}", "\u{200B}"] {
            let split = AIAssistantServiceNote.split(reply + suffix)
            XCTAssertEqual(split.body, reply + suffix)
            XCTAssertNil(split.note)
        }
    }

    func testOtherTextIsLeftAlone() {
        for text in ["_✓ Checked by a reviewer agent_", "Use _italic_ here", "Line\n\n_not a note_", "✓ done"] {
            let split = AIAssistantServiceNote.split(text)
            XCTAssertEqual(split.body, text)
            XCTAssertNil(split.note)
        }
    }
}

final class AIAssistantWidgetPagesTests: LocalAgentTestCase {
    private func directory() -> URL {
        return AIAssistantTestStorage.configure(URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("widget-pages-\(UUID().uuidString)", isDirectory: true))
    }

    func testMediaAndWidgetNamesKeepTheExistingDigestEncoding() {
        let html = String(repeating: "<p>Cafe\u{301} and 🧪</p>", count: 100)
        let bytes = Data(html.utf8)
        let digests: [(Data, String)] = [
            (Data(), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            (Data([0, 1, 16, 254, 255]), "6e43f508fa9afea3cea2dd15b5bb6435c52d5dd3d060e32522ba312e9356e146"),
            (bytes, "e778370363732f1a97680b2caad7472c018caca9aa9c09dcf37348cc9974f289"),
            (bytes.dropFirst(), "7c6fae86bce374e40c82db5a798d3cebaed34e94a3df5d8e9760bc0f83be0ef5"),
        ]
        for (input, expected) in digests {
            XCTAssertEqual(AIAssistantHistory.mediaDigest(input), expected)
            #if canImport(CryptoKit)
            if #available(macOS 10.15, *) {
                XCTAssertEqual(SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined(), expected)
            }
            #endif
        }
        XCTAssertEqual(AIAssistantWidgetPages.name(html), digests[2].1)
    }

    func testMixedHistoryKeepsInlinePagesWhenThePageFolderIsUnavailable() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = AIAssistantHistory(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let folder = directory.appendingPathComponent("widget-pages")
        try Data().write(to: folder)
        let html = String(repeating: "x", count: 1024)
        history.append(outgoing: true, text: "start")
        history.append(outgoing: false, text: "", widget: AIAssistantRecord.Widget(html: html, width: 10, height: 20))
        history.append(outgoing: true, text: "end")
        let expected = history.records
        AIAssistantHistory.flushAll()
        XCTAssertEqual(AIAssistantHistory(directory: directory).records, expected)

        try FileManager.default.removeItem(at: folder)
        history.append(outgoing: true, text: "next")
        AIAssistantHistory.flushAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
        XCTAssertEqual(history.records[1].widget?.html, html)
        XCTAssertEqual(AIAssistantHistory(directory: directory).records, history.records)
    }

    func testRepeatedWidgetPagesAreStoredOnceOutsideTheHistory() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let big = "<!doctype html><div id=\"card\">" + String(repeating: "x", count: 4000) + "</div>"
        let history = AIAssistantHistory(directory: directory)
        history.append(outgoing: false, text: "", widget: AIAssistantRecord.Widget(html: big, width: 0, height: 0, data: "{}"))
        history.append(outgoing: false, text: "", widget: AIAssistantRecord.Widget(html: big, width: 0, height: 0, data: "{\"a\":1}"))
        history.append(outgoing: false, text: "", widget: AIAssistantRecord.Widget(html: "<b>small</b>", width: 0, height: 0, data: nil))
        AIAssistantHistory.flushAll()
        let stored = try String(assistantContentsOf: directory.appendingPathComponent("history.json"), encoding: .utf8)
        XCTAssertFalse(stored.contains(String(repeating: "x", count: 100)), "big pages leave the history file")
        XCTAssertTrue(stored.contains("small"), "small pages stay inline")
        let pages = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("widget-pages").path)
        XCTAssertEqual(pages.count, 1, "the same page is stored once")
        let reloaded = AIAssistantHistory(directory: directory)
        XCTAssertEqual(reloaded.records.compactMap { $0.widget?.html }, [big, big, "<b>small</b>"])
        XCTAssertEqual(reloaded.records.map { $0.widget?.data ?? "" }, ["{}", "{\"a\":1}", ""])
    }

    func testAPageNoRecordUsesIsRemoved() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = AIAssistantHistory(directory: directory)
        let record = history.append(outgoing: false, text: "", widget: AIAssistantRecord.Widget(html: String(repeating: "y", count: 3000), width: 0, height: 0, data: nil))
        AIAssistantHistory.flushAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("widget-pages").path).count, 1)
        history.remove(ids: [record.id])
        AIAssistantHistory.flushAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("widget-pages").path).count, 0)
        XCTAssertTrue(AIAssistantHistory(directory: directory).records.isEmpty)
    }

    func testSavesAreWrittenInTheBackgroundAndReadBackAtOnce() {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = AIAssistantHistory(directory: directory)
        history.append(outgoing: true, text: "hello")
        XCTAssertEqual(AIAssistantHistory(directory: directory).records.map(\.text), ["hello"], "a new reader waits for the pending write")
    }
}
