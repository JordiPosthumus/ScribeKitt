import AVFoundation
import Foundation
import XCTest
@testable import AudioWhisper

final class UnifiedAudioCaptureTests: XCTestCase {
    func testFloat32WAVWriterCreatesValidDirectParakeetWAV() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WAVWriterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appendingPathComponent("recording_test.wav")
        let writer = try Float32WAVWriter(url: wavURL)
        let sampleCount = 8_000 // 0.5 s at 16 kHz
        let originalSamples: [Float] = (0..<sampleCount).map { idx in
            sin(Float(idx) * 2.0 * .pi * 440.0 / 16_000.0) * 0.25
        }
        let pcmData = originalSamples.withUnsafeBytes { Data($0) }
        try writer.append(pcmData)
        writer.finish()

        XCTAssertTrue(Float32WAVWriter.isDirectParakeetWAV(url: wavURL))

        // Verify AVAudioFile reads it cleanly as 16 kHz mono
        let audioFile = try AVAudioFile(forReading: wavURL)
        XCTAssertEqual(audioFile.fileFormat.sampleRate, 16_000, accuracy: 0.1)
        XCTAssertEqual(audioFile.fileFormat.channelCount, 1)
        XCTAssertEqual(Int(audioFile.length), sampleCount)

        // Verify AudioProcessor reads bit-exact samples
        let decoded = try loadAudio(url: wavURL, samplingRate: 16_000)
        XCTAssertEqual(decoded.count, sampleCount)
        for i in stride(from: 0, to: sampleCount, by: 250) {
            XCTAssertEqual(decoded[i], originalSamples[i], accuracy: 1e-5)
        }
    }

    func testSpectralAnalyzerSeparatesLowMidAndHighFrequencies() {
        let analyzer = SpectralAnalyzer()

        func sine(hz: Float, count: Int = 512) -> [Float] {
            (0..<count).map { i in sin(2.0 * .pi * hz * Float(i) / 16_000.0) * 0.4 }
        }

        let silent = Array(repeating: Float(0), count: 512)
        let silentSnap = silent.withUnsafeBufferPointer { analyzer.analyze(samples: $0) }
        XCTAssertEqual(silentSnap.level, 0, accuracy: 0.001)
        XCTAssertEqual(silentSnap.midBand, 0, accuracy: 0.001)

        let lowSnap = sine(hz: 180).withUnsafeBufferPointer { analyzer.analyze(samples: $0) }
        XCTAssertGreaterThan(lowSnap.lowBand, lowSnap.highBand + 0.3)

        let midSnap = sine(hz: 1100).withUnsafeBufferPointer { analyzer.analyze(samples: $0) }
        XCTAssertGreaterThan(midSnap.midBand, midSnap.lowBand + 0.2)
        XCTAssertGreaterThan(midSnap.midBand, midSnap.highBand + 0.2)

        let highSnap = sine(hz: 4800).withUnsafeBufferPointer { analyzer.analyze(samples: $0) }
        XCTAssertGreaterThan(highSnap.highBand, highSnap.lowBand + 0.3)
        XCTAssertEqual(highSnap.waveform.count, 32)
    }

    func testConverterHandlesBluetoothHFPAndMultiChannelInterfaces() throws {
        // 16 kHz mono (Bluetooth HFP narrowband passthrough), 24 kHz mono (Bluetooth HFP wideband),
        // and 4-channel / 8-channel 48 kHz audio interfaces.
        let configs: [(Double, AVAudioChannelCount)] = [
            (16_000, 1),
            (24_000, 1),
            (24_000, 2),
            (48_000, 4),
            (48_000, 8)
        ]

        for (rate, channels) in configs {
            let format: AVAudioFormat
            if channels <= 2 {
                format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false))
            } else {
                let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)))
                format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout)
            }
            let converter = try PreviewPCMConverter(inputFormat: format)
            let frames = Int(rate * 0.25)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for ch in 0..<Int(channels) {
                for idx in 0..<frames {
                    buffer.floatChannelData![ch][idx] = Float(sin(Double(idx) * 2 * .pi * 440.0 / rate) * 0.3)
                }
            }
            let data = try converter.convert(buffer)
            let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            XCTAssertEqual(Double(samples.count), 4_000, accuracy: 80, "Expected ~0.25 s at 16 kHz for \(rate) Hz / \(channels) ch")
            XCTAssertTrue(samples.allSatisfy(\.isFinite))
            let rms = sqrt(samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count))
            XCTAssertGreaterThan(rms, 0.15, "Non-silent signal expected for \(rate) Hz / \(channels) ch")
        }
    }
}
