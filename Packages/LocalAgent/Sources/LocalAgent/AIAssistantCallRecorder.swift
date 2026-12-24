import Foundation
import PlatformServices

public typealias AIAssistantCallRecorderError = PlatformCallSoundError

public struct AIAssistantCallChunk {
    public let url: URL
    public let start: Double
    public let seconds: Double
    public let speaker: String?
}

public struct AIAssistantSpeakerSegmenter {
    public static let blockSeconds = 0.1
    public static let switchBlocks = 8
    public static let me = "me"
    public static let remote = "remote"

    public private(set) var current: String?
    private var candidate: String?
    private var candidateStart = 0
    private var candidateBlocks = 0

    public init() {}

    public static func label(mic: Float, remote: Float) -> String? {
        let threshold: Float = 0.004
        guard max(mic, remote) > threshold else {
            return nil
        }
        if mic > remote * 1.5 {
            return me
        }
        if remote > mic * 1.5 {
            return self.remote
        }
        return nil
    }

    public mutating func add(_ label: String?, at position: Int) -> (position: Int, speaker: String?)? {
        guard let label, !label.isEmpty else {
            return nil
        }
        guard let current else {
            self.current = label
            return nil
        }
        if label == current {
            candidate = nil
            candidateBlocks = 0
            return nil
        }
        if candidate != label {
            candidate = label
            candidateStart = position
            candidateBlocks = 0
        }
        candidateBlocks += 1
        guard candidateBlocks >= AIAssistantSpeakerSegmenter.switchBlocks else {
            return nil
        }
        let cut = (position: candidateStart, speaker: Optional(current))
        self.current = label
        candidate = nil
        candidateBlocks = 0
        return cut
    }

    public mutating func consumed(_ count: Int) {
        candidateStart = max(0, candidateStart - count)
    }
}

public final class AIAssistantCallRecorder {
    public static let outputSampleRate: Double = 16000

    public static var isSupported: Bool {
        return Platform.current.callSound.isSupported
    }

    public let directory: URL
    public let chunkSeconds: Double
    public var onChunk: ((AIAssistantCallChunk) -> Void)?
    public var usesExternalSpeakers = false

    private let callSound: PlatformCallSound
    private let queue = DispatchQueue(label: "org.telegram.ai-assistant.call-recorder")
    private var session: PlatformCallTap?
    private var pending: [Float] = []
    private var sampleRate: Double = 48000
    private var chunkIndex = 0
    private var micEnabledValue = true
    private var externalSpeakerValue: String?
    private let lock = NSLock()
    private var segmenter = AIAssistantSpeakerSegmenter()
    private var flushedSamples = 0
    private var blockFrames = 0
    private var blockStart = 0
    private var blockMic: Float = 0
    private var blockRemote: Float = 0

    public init(directory: URL, chunkSeconds: Double = 120, callSound: PlatformCallSound = Platform.current.callSound) {
        self.directory = directory
        self.chunkSeconds = chunkSeconds
        self.callSound = callSound
    }

    public var micEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return micEnabledValue
        }
        set {
            lock.lock()
            micEnabledValue = newValue
            lock.unlock()
        }
    }

    public var externalSpeaker: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return externalSpeakerValue
        }
        set {
            lock.lock()
            externalSpeakerValue = newValue
            lock.unlock()
        }
    }

    public func start() throws {
        guard callSound.isSupported else {
            throw AIAssistantCallRecorderError.unsupported
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = try callSound.makeTap(queue: queue, includesMicrophone: { [weak self] in self?.micEnabled ?? false }) { [weak self] streams in
            self?.consume(streams)
        }
        sampleRate = session.sampleRate
        self.session = session
        try session.start()
    }

    public func stop() {
        guard let session else {
            return
        }
        session.stop()
        self.session = nil
        queue.sync {
            self.flush(final: true)
        }
    }

    private func consume(_ streams: [PlatformCallStream]) {
        let frames = streams.map(\.frameCount).max() ?? 0
        guard frames > 0 else {
            return
        }
        var mixed = [Float](repeating: 0, count: frames)
        var micEnergy: Float = 0
        var remoteEnergy: Float = 0
        for stream in streams {
            for frame in 0 ..< stream.frameCount {
                var sum: Float = 0
                for channel in 0 ..< stream.channels {
                    sum += stream.samples[frame * stream.channels + channel]
                }
                let value = sum / Float(stream.channels)
                mixed[frame] += value
                if stream.isRemote {
                    remoteEnergy += value * value
                } else {
                    micEnergy += value * value
                }
            }
        }
        pending.append(contentsOf: mixed)
        blockMic += micEnergy
        blockRemote += remoteEnergy
        blockFrames += frames
        let blockSize = Int(sampleRate * AIAssistantSpeakerSegmenter.blockSeconds)
        if blockFrames >= blockSize {
            let label = usesExternalSpeakers ? externalSpeaker : AIAssistantSpeakerSegmenter.label(mic: (blockMic / Float(blockFrames)).squareRoot(), remote: (blockRemote / Float(blockFrames)).squareRoot())
            if let cut = segmenter.add(label, at: blockStart) {
                flush(upTo: cut.position, speaker: cut.speaker, final: false)
            }
            blockStart = pending.count
            blockFrames = 0
            blockMic = 0
            blockRemote = 0
        }
        if Double(pending.count) >= chunkSeconds * sampleRate {
            flush(upTo: pending.count, speaker: segmenter.current, final: false)
        }
    }

    private func flush(final: Bool) {
        flush(upTo: pending.count, speaker: segmenter.current, final: final)
    }

    private func flush(upTo position: Int, speaker: String?, final: Bool) {
        let position = min(position, pending.count)
        guard position > 0 else {
            return
        }
        let samples = Array(pending[0 ..< position])
        pending.removeFirst(position)
        blockStart = max(0, blockStart - position)
        segmenter.consumed(position)
        let start = Double(flushedSamples) / sampleRate
        flushedSamples += position
        let seconds = Double(samples.count) / sampleRate
        guard seconds >= 0.6, AIAssistantCallRecorder.hasSpeech(samples), let data = AIAssistantCallRecorder.wav(samples, sampleRate: sampleRate) else {
            return
        }
        chunkIndex += 1
        let url = directory.appendingPathComponent(String(format: "chunk-%04d.wav", chunkIndex))
        guard (try? data.write(to: url, options: .atomic)) != nil else {
            return
        }
        onChunk?(AIAssistantCallChunk(url: url, start: start, seconds: seconds, speaker: speaker))
    }

    static func hasSpeech(_ samples: [Float]) -> Bool {
        guard !samples.isEmpty else {
            return false
        }
        var energy: Float = 0
        for sample in samples {
            energy += sample * sample
        }
        return (energy / Float(samples.count)).squareRoot() > 0.002
    }

    static func wav(_ samples: [Float], sampleRate: Double) -> Data? {
        let ratio = sampleRate / outputSampleRate
        let count = Int(Double(samples.count) / ratio)
        guard count > 0 else {
            return nil
        }
        let byteCount = count * 2
        var header = Data()
        func append<T>(_ value: T) {
            var value = value
            withUnsafeBytes(of: &value) { header.append(contentsOf: $0) }
        }
        header.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + byteCount).littleEndian)
        header.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16).littleEndian)
        append(UInt16(1).littleEndian)
        append(UInt16(1).littleEndian)
        append(UInt32(outputSampleRate).littleEndian)
        append(UInt32(outputSampleRate * 2).littleEndian)
        append(UInt16(2).littleEndian)
        append(UInt16(16).littleEndian)
        header.append(contentsOf: Array("data".utf8))
        append(UInt32(byteCount).littleEndian)

        var data = header
        data.reserveCapacity(header.count + byteCount)
        let blockSize = 32_768
        var pcm = [UInt8](repeating: 0, count: min(blockSize, count) * 2)
        for first in stride(from: 0, to: count, by: blockSize) {
            let length = min(blockSize, count - first)
            for offset in 0 ..< length {
                let index = first + offset
                let start = Int(Double(index) * ratio)
                let end = min(samples.count, max(start + 1, Int(Double(index + 1) * ratio)))
                var sum: Float = 0
                for position in start ..< end {
                    sum += samples[position]
                }
                let value = max(-1, min(1, sum / Float(end - start)))
                let sample = Int16(value * Float(Int16.max))
                pcm[2 * offset] = UInt8(truncatingIfNeeded: sample)
                pcm[2 * offset + 1] = UInt8(truncatingIfNeeded: sample >> 8)
            }
            data.append(contentsOf: pcm.prefix(length * 2))
        }
        return data
    }
}
