import AVFoundation
import Foundation
import os.log

/// Streams mono 16 kHz IEEE Float32 PCM directly into a standard 44-byte-header WAV file.
/// Readable directly by Parakeet's Python daemon (zero transcoding), QuickTime, and AVAudioFile.
internal final class Float32WAVWriter {
    static let sampleRate: UInt32 = 16_000
    static let headerSize = 44

    let url: URL
    private var handle: FileHandle?
    private(set) var dataByteCount: UInt64 = 0

    init(url: URL) throws {
        self.url = url
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let fileHandle = try FileHandle(forWritingTo: url)
        try fileHandle.write(contentsOf: Self.makeHeader(dataByteCount: 0))
        self.handle = fileHandle
    }

    func append(_ pcmData: Data) throws {
        guard let handle, !pcmData.isEmpty else { return }
        try handle.write(contentsOf: pcmData)
        dataByteCount += UInt64(pcmData.count)
    }

    func finish() {
        guard let handle else { return }
        self.handle = nil
        do {
            try handle.seek(toOffset: 0)
            let clamped = UInt32(min(dataByteCount, UInt64(UInt32.max - 36)))
            try handle.write(contentsOf: Self.makeHeader(dataByteCount: clamped))
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
        }
    }

    func cancel() {
        if let handle {
            self.handle = nil
            try? handle.close()
        }
        try? FileManager.default.removeItem(at: url)
    }

    static func makeHeader(dataByteCount: UInt32) -> Data {
        var header = Data(capacity: headerSize)
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 32
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let byteRate: UInt32 = sampleRate * UInt32(blockAlign)

        header.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36) &+ dataByteCount)
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))           // fmt chunk size
        appendLE(UInt16(3))            // WAVE_FORMAT_IEEE_FLOAT
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        header.append(contentsOf: "data".utf8)
        appendLE(dataByteCount)
        return header
    }

    /// Quickly checks whether a file is already a non-empty 16 kHz mono IEEE Float32 WAV.
    static func isDirectParakeetWAV(url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: headerSize), header.count == headerSize else {
            return false
        }
        let riff = header[0..<4].elementsEqual("RIFF".utf8)
        let wave = header[8..<12].elementsEqual("WAVE".utf8)
        let fmt = header[12..<16].elementsEqual("fmt ".utf8)
        let data = header[36..<40].elementsEqual("data".utf8)
        guard riff, wave, fmt, data else { return false }

        func readUInt16(_ offset: Int) -> UInt16 {
            header.subdata(in: offset..<(offset + 2)).withUnsafeBytes { $0.load(as: UInt16.self).littleEndian }
        }
        func readUInt32(_ offset: Int) -> UInt32 {
            header.subdata(in: offset..<(offset + 4)).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        }

        let fmtSize = readUInt32(16)
        let audioFormat = readUInt16(20)
        let channels = readUInt16(22)
        let rate = readUInt32(24)
        let bits = readUInt16(34)
        let dataBytes = readUInt32(40)
        return fmtSize == 16 && audioFormat == 3 && channels == 1 && rate == sampleRate && bits == 32 && dataBytes >= 1600 * 4
    }
}

/// Single-microphone capture pipeline that simultaneously:
/// 1. Writes lossless 16 kHz mono Float32 WAV for zero-transcode final transcription
/// 2. Emits 0.8 s PCM chunks for live streaming preview
/// 3. Computes 3-band spectral + waveform frames at ~45 Hz for the KITT voice display
@MainActor
internal final class UnifiedAudioCapture {
    private var engine: AVAudioEngine?
    private var worker: UnifiedCaptureWorker?
    private var configurationObserver: NSObjectProtocol?
    private var outputURL: URL?

    func start(
        outputURL: URL,
        onPreviewPCM: (@Sendable (Data) -> Void)?,
        onMeter: @escaping @Sendable (AudioMeterSnapshot) -> Void,
        onPreviewFailure: @escaping @Sendable () -> Void
    ) throws {
        stop(discardFile: true)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioLoadError.unsupportedFormat
        }
        let writer = try Float32WAVWriter(url: outputURL)
        let worker: UnifiedCaptureWorker
        do {
            worker = try UnifiedCaptureWorker(
                format: format,
                writer: writer,
                onPreviewPCM: onPreviewPCM,
                onMeter: onMeter,
                onPreviewFailure: onPreviewFailure
            )
        } catch {
            writer.cancel()
            throw error
        }

        // 1024 frames (~21 ms at 48 kHz) keeps the KITT visualizer fluid (~47 Hz)
        // with minimal overhead.
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            worker.receive(buffer)
        }
        do {
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.worker = worker
            self.outputURL = outputURL
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: nil
            ) { _ in
                onPreviewFailure()
            }
        } catch {
            input.removeTap(onBus: 0)
            worker.cancel()
            throw error
        }
    }

    @discardableResult
    func stop(discardFile: Bool = false) -> URL? {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        let url = outputURL
        outputURL = nil
        if discardFile {
            worker?.cancel()
            worker = nil
            return nil
        } else {
            worker?.finish()
            worker = nil
            return url
        }
    }
}

private final class UnifiedCaptureWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.audiowhisper.unified-capture", qos: .userInitiated)
    private let lock = NSLock()
    private var active = true
    private var previewEnabled: Bool
    private let converter: PreviewPCMConverter
    private let writer: Float32WAVWriter
    private let analyzer = SpectralAnalyzer()
    private var previewPending = Data()
    private let onPreviewPCM: (@Sendable (Data) -> Void)?
    private let onMeter: @Sendable (AudioMeterSnapshot) -> Void
    private let onPreviewFailure: @Sendable () -> Void
    private let previewChunkBytes = 12_800 * MemoryLayout<Float>.size // 0.8 s at 16 kHz
    private var lastMeterEmit: CFAbsoluteTime = 0
    private let minMeterInterval: CFAbsoluteTime = 1.0 / 45.0

    init(
        format: AVAudioFormat,
        writer: Float32WAVWriter,
        onPreviewPCM: (@Sendable (Data) -> Void)?,
        onMeter: @escaping @Sendable (AudioMeterSnapshot) -> Void,
        onPreviewFailure: @escaping @Sendable () -> Void
    ) throws {
        self.converter = try PreviewPCMConverter(inputFormat: format)
        self.writer = writer
        self.onPreviewPCM = onPreviewPCM
        self.previewEnabled = onPreviewPCM != nil
        self.onMeter = onMeter
        self.onPreviewFailure = onPreviewFailure
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        guard lock.withLock({ active }),
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            return
        }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for index in source.indices {
            guard let from = source[index].mData, let to = target[index].mData else { return }
            memcpy(to, from, Int(source[index].mDataByteSize))
        }
        queue.async { [self] in
            guard lock.withLock({ active }) else { return }
            do {
                let pcm = try converter.convert(copy)
                try writer.append(pcm)

                // Emit spectral meter snapshot at most ~45 Hz
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastMeterEmit >= minMeterInterval {
                    lastMeterEmit = now
                    let snapshot = pcm.withUnsafeBytes { raw -> AudioMeterSnapshot in
                        let floats = raw.bindMemory(to: Float.self)
                        return analyzer.analyze(samples: floats)
                    }
                    onMeter(snapshot)
                }

                // Feed 0.8 s packets to live streaming preview when enabled
                if previewEnabled, let onPreviewPCM {
                    previewPending.append(pcm)
                    while previewPending.count >= previewChunkBytes {
                        onPreviewPCM(Data(previewPending.prefix(previewChunkBytes)))
                        previewPending.removeFirst(previewChunkBytes)
                    }
                }
            } catch {
                Logger.audioRecorder.error("Unified audio capture conversion failed: \(error.localizedDescription)")
                if previewEnabled {
                    previewEnabled = false
                    onPreviewFailure()
                }
            }
        }
    }

    func finish() {
        lock.withLock { active = false }
        queue.sync {
            writer.finish()
            previewPending.removeAll(keepingCapacity: false)
        }
    }

    func cancel() {
        lock.withLock { active = false }
        queue.sync {
            writer.cancel()
            previewPending.removeAll(keepingCapacity: false)
        }
    }
}
