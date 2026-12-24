import PlatformServices
import XCTest
@testable import LocalAgent

final class AIAssistantCallRecorderTests: LocalAgentTestCase {
    func testWavIsDownsampledMonoPCM() throws {
        let samples = (0 ..< 48000).map { Float(sin(Double($0) / 10)) * 0.5 }
        let data = try XCTUnwrap(AIAssistantCallRecorder.wav(samples, sampleRate: 48000))
        XCTAssertEqual(String(data: data.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: data.subdata(in: 8 ..< 16), encoding: .ascii), "WAVEfmt ")
        let rate = data.subdata(in: 24 ..< 28).withUnsafeBytes { $0.load(as: UInt32.self) }
        XCTAssertEqual(rate, 16000)
        XCTAssertEqual(data.count, 44 + 16000 * 2)
    }

    func testWavKeepsFractionalResamplingAcrossTheLastPartialBlock() throws {
        var samples = [Float](repeating: 0, count: 90_320)
        samples[0 ..< 8] = [0.75, 0.25, -0.75, -0.25, -0.5, 1.5, 0.75, 1.5]
        samples[90_314...] = [-1.5, -0.75, 0, 0, -1.5, 1]
        let data = try XCTUnwrap(AIAssistantCallRecorder.wav(samples, sampleRate: 44_100))
        var expected = Data([0xff, 0x3f, 0x01, 0xc0, 0xff, 0x7f])
        expected.append(Data(count: (32_768 - 4) * 2))
        expected.append(contentsOf: [0x01, 0x80, 0x01, 0xc0])
        XCTAssertEqual(data.dropFirst(44), expected)
        XCTAssertEqual(Array(data[4 ..< 8]), [0x26, 0x00, 0x01, 0x00])
        XCTAssertEqual(Array(data[40 ..< 44]), [0x02, 0x00, 0x01, 0x00])
    }

    func testSilenceIsSkipped() {
        XCTAssertFalse(AIAssistantCallRecorder.hasSpeech([Float](repeating: 0.0001, count: 1000)))
        XCTAssertTrue(AIAssistantCallRecorder.hasSpeech((0 ..< 1000).map { Float(sin(Double($0))) * 0.2 }))
        XCTAssertFalse(AIAssistantCallRecorder.hasSpeech([]))
    }

    func testSpeakerTurnsCutAfterASustainedChange() {
        var segmenter = AIAssistantSpeakerSegmenter()
        XCTAssertEqual(AIAssistantSpeakerSegmenter.label(mic: 0.05, remote: 0.001), AIAssistantSpeakerSegmenter.me)
        XCTAssertEqual(AIAssistantSpeakerSegmenter.label(mic: 0.001, remote: 0.05), AIAssistantSpeakerSegmenter.remote)
        XCTAssertNil(AIAssistantSpeakerSegmenter.label(mic: 0.001, remote: 0.001))
        XCTAssertNil(AIAssistantSpeakerSegmenter.label(mic: 0.05, remote: 0.05))
        var position = 0
        for _ in 0 ..< 20 {
            XCTAssertNil(segmenter.add("Alice", at: position))
            position += 100
        }
        for _ in 0 ..< 3 {
            XCTAssertNil(segmenter.add("Bob", at: position))
            position += 100
        }
        XCTAssertNil(segmenter.add(nil, at: position))
        position += 100
        XCTAssertNil(segmenter.add("Alice", at: position))
        position += 100
        let switchAt = position
        var cut: (position: Int, speaker: String?)?
        for _ in 0 ..< AIAssistantSpeakerSegmenter.switchBlocks {
            cut = cut ?? segmenter.add("Bob", at: position)
            position += 100
        }
        XCTAssertEqual(cut?.position, switchAt)
        XCTAssertEqual(cut?.speaker, "Alice")
        XCTAssertEqual(segmenter.current, "Bob")
    }
}

private final class CallSoundStub: PlatformCallSound, PlatformCallTap {
    let isSupported: Bool
    let sampleRate: Double = 16000
    private(set) var taps = 0
    private(set) var isRunning = false
    private var deliver: (([PlatformCallStream]) -> Void)?
    private var includesMicrophone: (() -> Bool)?

    init(isSupported: Bool = true) {
        self.isSupported = isSupported
    }

    func makeTap(queue: DispatchQueue, includesMicrophone: @escaping () -> Bool, handler: @escaping ([PlatformCallStream]) -> Void) throws -> PlatformCallTap {
        taps += 1
        self.includesMicrophone = includesMicrophone
        deliver = { streams in queue.sync { handler(streams) } }
        return self
    }

    func start() throws {
        isRunning = true
    }

    func stop() {
        isRunning = false
    }

    func hear(microphone: [Float], remote: [Float], channels: Int = 2) {
        let own = includesMicrophone?() == true ? [PlatformCallStream(samples: microphone, channels: 1, isRemote: false)] : []
        deliver?(own + [PlatformCallStream(samples: remote, channels: channels, isRemote: true)])
    }
}

final class AIAssistantCallRecorderTapTests: LocalAgentTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("call-recorder-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func record(_ sound: CallSoundStub, chunkSeconds: Double = 120, _ body: (AIAssistantCallRecorder) -> Void) throws -> [AIAssistantCallChunk] {
        let recorder = AIAssistantCallRecorder(directory: directory, chunkSeconds: chunkSeconds, callSound: sound)
        var chunks: [AIAssistantCallChunk] = []
        recorder.onChunk = { chunks.append($0) }
        try recorder.start()
        XCTAssertTrue(sound.isRunning)
        body(recorder)
        recorder.stop()
        XCTAssertFalse(sound.isRunning)
        return chunks
    }

    private func wav(_ value: Float, frames: Int) throws -> Data {
        return try XCTUnwrap(AIAssistantCallRecorder.wav([Float](repeating: value, count: frames), sampleRate: 16000))
    }

    func testBothSidesAreMixedIntoOneChunk() throws {
        let sound = CallSoundStub()
        let chunks = try record(sound) { _ in
            sound.hear(microphone: [Float](repeating: 0.25, count: 16000), remote: (0 ..< 32000).map { $0 % 2 == 0 ? 0.5 : 0.25 })
        }
        XCTAssertEqual(chunks.map(\.url.lastPathComponent), ["chunk-0001.wav"])
        XCTAssertEqual(chunks.map(\.start), [0])
        XCTAssertEqual(chunks.map(\.seconds), [1])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(chunks.first).url), try wav(0.625, frames: 16000))
    }

    func testTheMicrophoneIsLeftOutWhileItIsSwitchedOff() throws {
        let sound = CallSoundStub()
        let chunks = try record(sound, chunkSeconds: 1) { recorder in
            for isEnabled in [false, true, false] {
                recorder.micEnabled = isEnabled
                sound.hear(microphone: [Float](repeating: 0.5, count: 16000), remote: [Float](repeating: 0.25, count: 32000))
            }
        }
        XCTAssertEqual(chunks.map(\.start), [0, 1, 2])
        XCTAssertEqual(try chunks.map { try Data(contentsOf: $0.url) }, try [wav(0.25, frames: 16000), wav(0.75, frames: 16000), wav(0.25, frames: 16000)])
    }

    func testTheLouderSideNamesTheSpeaker() throws {
        let sound = CallSoundStub()
        let chunks = try record(sound) { _ in
            for index in 0 ..< 40 {
                let isMine = index < 20
                sound.hear(microphone: [Float](repeating: isMine ? 0.5 : 0, count: 1600), remote: [Float](repeating: isMine ? 0 : 0.5, count: 1600), channels: 1)
            }
        }
        XCTAssertEqual(chunks.map(\.speaker), [AIAssistantSpeakerSegmenter.me, AIAssistantSpeakerSegmenter.remote])
        XCTAssertEqual(chunks.map(\.start), [0, 2])
        XCTAssertEqual(chunks.map(\.seconds), [2, 2])
    }

    func testNothingIsTappedWhereCallSoundIsUnsupported() {
        let sound = CallSoundStub(isSupported: false)
        let recorder = AIAssistantCallRecorder(directory: directory, callSound: sound)
        XCTAssertThrowsError(try recorder.start()) { XCTAssertEqual($0 as? AIAssistantCallRecorderError, .unsupported) }
        XCTAssertEqual(sound.taps, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }
}

final class AIAssistantDominantSpeakerTests: LocalAgentTestCase {
    private func run(_ tracker: inout AIAssistantDominantSpeaker, _ levels: [String: Double], from start: Double, seconds: Double) -> String? {
        var time = start
        var result: String?
        while time < start + seconds {
            result = tracker.update(levels, at: time)
            time += 0.1
        }
        return result
    }

    func testPicksOneLoudestSpeakerAndIgnoresBackgroundNoise() {
        var tracker = AIAssistantDominantSpeaker()
        XCTAssertEqual(run(&tracker, ["Alex": 0.5, "Igor": 0.08], from: 0, seconds: 1), "Alex")
        XCTAssertEqual(run(&tracker, ["Alex": 0.4, "Igor": 0.3], from: 1, seconds: 2), "Alex", "a similar level never takes over")
        XCTAssertEqual(run(&tracker, ["Igor": 0.02], from: 3, seconds: 0.5), "Alex", "short pauses keep the speaker")
        XCTAssertNil(run(&tracker, ["Igor": 0.02], from: 3.5, seconds: 2), "noise below the threshold is nobody")
    }

    func testSwitchesOnlyAfterTheOtherIsClearlyLouderForAMoment() {
        var tracker = AIAssistantDominantSpeaker()
        _ = run(&tracker, ["Alex": 0.5], from: 0, seconds: 1)
        XCTAssertEqual(run(&tracker, ["Alex": 0.05, "Igor": 0.6], from: 1, seconds: 0.2), "Alex", "a blip doesn't switch")
        XCTAssertEqual(run(&tracker, ["Igor": 0.6], from: 1.2, seconds: 1.5), "Igor")
    }

    func testDropsKnownWhisperHallucinations() {
        XCTAssertTrue(AIAssistantDominantSpeaker.isHallucination("субтитров."))
        XCTAssertTrue(AIAssistantDominantSpeaker.isHallucination("Продолжение следует..."))
        XCTAssertTrue(AIAssistantDominantSpeaker.isHallucination("Thank you for watching!"))
        XCTAssertTrue(AIAssistantDominantSpeaker.isHallucination("..."))
        XCTAssertFalse(AIAssistantDominantSpeaker.isHallucination("закончиться, я могу выкатить."))
        XCTAssertFalse(AIAssistantDominantSpeaker.isHallucination("You should ship it today"))
    }
}

final class AIAssistantCallLanguageTests: LocalAgentTestCase {
    func testStartsWithTheRememberedLanguageAndIgnoresOneOffMisdetections() {
        var language = AIAssistantCallLanguage(initial: "ru")
        XCTAssertFalse(language.shouldProbe())
        XCTAssertEqual((1 ... 3).map { _ in language.shouldProbe() }, [false, false, false])
        XCTAssertTrue(language.shouldProbe(), "every fifth chunk is checked")
        XCTAssertFalse(language.observe("en", textLength: 120), "a single English guess is redone in Russian")
        XCTAssertEqual(language.current, "ru")
        XCTAssertTrue(language.observe("ru", textLength: 80))
        XCTAssertFalse(language.observe("en", textLength: 80))
        XCTAssertTrue(language.observe("en", textLength: 80), "two in a row switch the call")
        XCTAssertEqual(language.current, "en")
    }

    func testLocksOnlyAfterThreeVotesWhenNothingIsRemembered() {
        var language = AIAssistantCallLanguage(initial: nil)
        XCTAssertTrue(language.shouldProbe())
        XCTAssertTrue(language.observe("en", textLength: 50))
        XCTAssertTrue(language.observe("ru", textLength: 50))
        XCTAssertTrue(language.observe("ru", textLength: 5), "short text doesn't vote")
        XCTAssertNil(language.current)
        _ = language.observe("ru", textLength: 50)
        _ = language.observe("ru", textLength: 50)
        XCTAssertEqual(language.current, "ru")
    }
}
