import AVFoundation
import Foundation

@MainActor
internal protocol PreviewAudioCapturing: AnyObject {
    func start(onPCM: @escaping @Sendable (Data) -> Void, onFailure: @escaping @Sendable () -> Void) throws
    func stop()
}

/// An optional preview tap. The existing AAC recorder remains the final-pass source.
@MainActor
internal final class LivePreviewAudioCapture: PreviewAudioCapturing {
    private var engine: AVAudioEngine?
    private var processor: PreviewAudioProcessor?
    private var configurationObserver: NSObjectProtocol?

    func start(onPCM: @escaping @Sendable (Data) -> Void, onFailure: @escaping @Sendable () -> Void) throws {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioLoadError.unsupportedFormat }
        let processor = try PreviewAudioProcessor(format: format, onPCM: onPCM, onFailure: onFailure)
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
            processor.receive(buffer)
        }
        do {
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.processor = processor
            configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak engine] _ in
                if engine?.isRunning != true {
                    onFailure()
                }
            }
        } catch {
            input.removeTap(onBus: 0)
            processor.invalidate()
            throw error
        }
    }

    func stop() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        processor?.invalidate()
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        processor = nil
    }
}

/// Conversion happens on one serial queue, never on the audio callback or main thread.
private final class PreviewAudioProcessor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.audiowhisper.preview-audio", qos: .userInitiated)
    private let lock = NSLock()
    private var valid = true
    private var converter: PreviewPCMConverter
    private var pending = Data()
    private let onPCM: @Sendable (Data) -> Void
    private let onFailure: @Sendable () -> Void
    private let chunkBytes = 12_800 * MemoryLayout<Float>.size // 0.8 seconds at 16 kHz

    init(format: AVAudioFormat, onPCM: @escaping @Sendable (Data) -> Void, onFailure: @escaping @Sendable () -> Void) throws {
        converter = try PreviewPCMConverter(inputFormat: format)
        self.onPCM = onPCM
        self.onFailure = onFailure
    }

    func invalidate() { lock.withLock { valid = false } }

    func receive(_ buffer: AVAudioPCMBuffer) {
        guard lock.withLock({ valid }),
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for index in source.indices {
            guard let from = source[index].mData, let to = target[index].mData else { return }
            memcpy(to, from, Int(source[index].mDataByteSize))
        }
        queue.async { [self] in
            guard lock.withLock({ valid }) else { return }
            do {
                if copy.format != converter.inputFormat {
                    converter = try PreviewPCMConverter(inputFormat: copy.format)
                }
                pending.append(try converter.convert(copy))
                while pending.count >= chunkBytes {
                    onPCM(Data(pending.prefix(chunkBytes)))
                    pending.removeFirst(chunkBytes)
                }
            } catch {
                invalidate()
                onFailure()
            }
        }
    }
}

/// Stateful sample-rate conversion keeps continuity between native microphone buffers.
internal final class PreviewPCMConverter {
    let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let outputFormat: AVAudioFormat
    private let isPassthrough: Bool

    init(inputFormat: AVAudioFormat) throws {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            throw AudioLoadError.unsupportedFormat
        }
        self.inputFormat = inputFormat
        self.outputFormat = output

        if inputFormat.sampleRate == 16_000,
           inputFormat.channelCount == 1,
           inputFormat.commonFormat == .pcmFormatFloat32,
           !inputFormat.isInterleaved {
            self.isPassthrough = true
            self.converter = nil
            return
        }

        self.isPassthrough = false
        guard let converter = AVAudioConverter(from: inputFormat, to: output) else {
            throw AudioLoadError.unsupportedFormat
        }
        // Explicitly map channel 0 when downmixing >2-channel audio interfaces so CoreAudio never rejects unmapped layouts.
        if inputFormat.channelCount > 2 {
            converter.channelMap = [0]
        }
        self.converter = converter
    }

    func convert(_ input: AVAudioPCMBuffer) throws -> Data {
        guard input.frameLength > 0 else { return Data() }
        if isPassthrough, let samples = input.floatChannelData?[0] {
            return Data(bytes: samples, count: Int(input.frameLength) * MemoryLayout<Float>.size)
        }
        guard let converter else { throw AudioLoadError.unsupportedFormat }

        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * 16_000 / input.format.sampleRate)) + 128
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw AudioLoadError.unsupportedFormat
        }

        var result = Data()
        result.reserveCapacity(Int(capacity) * MemoryLayout<Float>.size)
        var offset: AVAudioFrameCount = 0

        // Loop until every input frame is consumed; AVAudioConverter's pull callback often
        // requests at most 4096 frames per pull even when a macOS tap buffer holds 4800+ frames.
        while offset < input.frameLength {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { requestedFrames, inputStatus in
                let remaining = input.frameLength - offset
                guard remaining > 0 else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                let take = min(max(1, requestedFrames), remaining)
                if offset == 0 && take == input.frameLength {
                    offset = input.frameLength
                    inputStatus.pointee = .haveData
                    return input
                }
                guard let slice = Self.sliceBuffer(input, frameOffset: offset, frameCount: take) else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                offset += take
                inputStatus.pointee = .haveData
                return slice
            }
            if let error { throw error }
            guard status != .error else { throw AudioLoadError.unsupportedFormat }
            if output.frameLength > 0, let samples = output.floatChannelData?[0] {
                result.append(UnsafeBufferPointer(start: samples, count: Int(output.frameLength)))
            } else if offset >= input.frameLength {
                break
            }
        }
        return result
    }

    private static func sliceBuffer(
        _ source: AVAudioPCMBuffer,
        frameOffset: AVAudioFrameCount,
        frameCount: AVAudioFrameCount
    ) -> AVAudioPCMBuffer? {
        guard let slice = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: frameCount) else {
            return nil
        }
        slice.frameLength = frameCount
        let bytesPerFrame = Int(source.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return nil }
        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(slice.mutableAudioBufferList)
        let count = min(srcList.count, dstList.count)
        let byteOffset = Int(frameOffset) * bytesPerFrame
        let byteLength = Int(frameCount) * bytesPerFrame
        for idx in 0..<count {
            guard let srcBase = srcList[idx].mData, let dstBase = dstList[idx].mData else { return nil }
            let available = Int(srcList[idx].mDataByteSize) - byteOffset
            guard available >= byteLength else { return nil }
            memcpy(dstBase, srcBase.advanced(by: byteOffset), byteLength)
            dstList[idx].mDataByteSize = UInt32(byteLength)
        }
        return slice
    }
}
