import ImageDecodeXPC
import PlatformServices
import XCTest
@testable import LocalAgent

final class AIAssistantMediaFactsTests: LocalAgentTestCase {
    private final class Film: PlatformVideoMedia {
        let facts: (size: CGSize, duration: Double)?
        let picture = PlatformImage(width: 4, height: 2, pixels: PlatformPixels(premultipliedRGBA: Data(repeating: 255, count: 32)))
        private(set) var previews: [String] = []

        init(_ facts: (size: CGSize, duration: Double)?) {
            self.facts = facts
        }

        func sizeAndDuration(path: String) -> (size: CGSize, duration: Double)? { facts }
        func previewImage(path: String, pathExtension: String, maximumSize: CGSize, seconds: Double, openByteSource: (() -> PlatformVideoByteSource?)?) -> PlatformImage? {
            previews.append("\(path) \(Int(maximumSize.width))x\(Int(maximumSize.height)) at \(seconds)")
            return picture
        }
        func makeFrameReader(path: String, pathExtension: String, targetFps: Int, openByteSource: (() -> PlatformVideoByteSource?)?) -> PlatformVideoFrameReader? { nil }
        func makeFrameWriter(url: URL, size: CGSize, fps: Int) -> PlatformVideoFrameWriter? { nil }
        func image(fromSampleBuffer sampleBuffer: AnyObject) -> PlatformImage? { nil }
    }

    private var directory: URL!
    private var previous: PlatformServicing!

    override func setUp() {
        previous = Platform.current
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("assistant-media-\(UUID().uuidString)")
        AIAssistantTestStorage.configure(directory)
    }

    override func tearDown() {
        Platform.install(previous)
        try? FileManager.default.removeItem(at: directory)
    }

    private func info(_ film: Film) -> (width: Int32, height: Int32, duration: Double, thumbnail: Data?)? {
        Platform.install(Platform.headless(videoMedia: film))
        return AIAssistantHistory(directory: directory).videoInfo(URL(fileURLWithPath: "/film"))
    }

    func testATurnedFilmHasPositiveRoundedSidesAndAPreviewFromItsFirstHalfSecond() throws {
        let long = Film((CGSize(width: -1079.5, height: 1920.4), 12)), short = Film((CGSize(width: 2e6, height: 2), 0.5))
        let turned = try XCTUnwrap(info(long)), wide = try XCTUnwrap(info(short))
        XCTAssertEqual([turned.width, turned.height, wide.width, wide.height], [1080, 1920, 1_000_000, 2])
        XCTAssertEqual([turned.duration, wide.duration], [12, 0.5])
        XCTAssertEqual(long.previews + short.previews, ["/film 640x640 at 0.5", "/film 640x640 at 0.25"])
        let picture = try XCTUnwrap(long.picture).storage.identity
        XCTAssertNotNil(turned.thumbnail)
        XCTAssertEqual(turned.thumbnail, Platform.current.jpegData(picture, quality: 0.8, maximumPixelSize: nil))
    }

    func testAFileWithoutAUsableFilmHasNoFacts() {
        let sizes: [(CGSize, Double)] = [
            (CGSize(width: 0.4, height: 10), 1), (CGSize(width: CGFloat.nan, height: 10), 1), (CGSize(width: 10, height: CGFloat.infinity), 1),
            (CGSize(width: 10, height: 10), 0), (CGSize(width: 10, height: 10), .nan), (CGSize(width: 10, height: 10), .infinity),
        ]
        for (size, duration) in sizes { XCTAssertNil(info(Film((size, duration))), "\(size) \(duration)") }
        XCTAssertNil(info(Film(nil)))
        Platform.install(Platform.headless())
        XCTAssertNil(AIAssistantHistory(directory: directory).videoInfo(URL(fileURLWithPath: "/film")))
    }

    func testAnIncomingFilmBecomesAVideoWithItsPreview() throws {
        Platform.install(Platform.headless(videoMedia: Film((CGSize(width: 320, height: 240), 3))))
        let history = AIAssistantHistory(directory: directory)
        let file = AIAssistantRecord.IncomingFile(name: "clip.mov", mimeType: "application/octet-stream", data: Data("film".utf8))
        let attachment = try XCTUnwrap(history.appendIncoming(file: file, caption: "").flatMap(\.attachment))
        XCTAssertEqual(attachment.mimeType, "video/mp4")
        XCTAssertEqual([attachment.width, attachment.height], [320, 240])
        XCTAssertEqual(attachment.duration, 3)
        XCTAssertEqual(history.storedMediaData(try XCTUnwrap(attachment.thumbnail))?.prefix(2), Data([255, 216]))
    }

    private func attachment(ofPictureAnswering answer: Result<IsolatedMessage, IsolatedFailureCode>) throws -> AIAssistantRecord.Attachment {
        let service = HeadlessIsolatedHelpers.service(.imageDecode, messageWork: { _, _ in answer }), previous = ImageDecodeClient.shared
        ImageDecodeClient.install(ImageDecodeClient { service })
        defer { ImageDecodeClient.install(previous) }
        let history = AIAssistantHistory(directory: directory), saved = expectation(description: "saved")
        let file = AIAssistantRecord.IncomingFile(name: "photo.jpg", mimeType: "image/jpeg", data: Data("photo".utf8))
        var record: AIAssistantRecord?
        DispatchQueue.global().async {
            record = history.appendIncoming(file: file, caption: "")
            saved.fulfill()
        }
        wait(for: [saved], timeout: 15)
        return try XCTUnwrap(record?.attachment)
    }

    func testAPictureKeepsTheSidesItIsStoredWith() throws {
        var reply = ImageDecodeReply(width: 640, height: 480)
        reply.orientation = 6
        reply.properties = ["PixelWidth": 640, "PixelHeight": 480, "Orientation": 6]
        let turned = try attachment(ofPictureAnswering: .success(reply.message))
        XCTAssertEqual([turned.width, turned.height], [640, 480])

        let refused = try attachment(ofPictureAnswering: .failure(.malformedInput))
        XCTAssertNil(refused.width)
        XCTAssertNil(refused.height)
        XCTAssertEqual(refused.size, 5)
    }
}
