import Accelerate
import Combine
import Foundation

/// Real-time spectral & waveform snapshot produced on the audio worker queue.
internal struct AudioMeterSnapshot: Sendable, Equatable {
    let level: Float
    let lowBand: Float
    let midBand: Float
    let highBand: Float
    let waveform: [Float]

    static let silent = AudioMeterSnapshot(
        level: 0,
        lowBand: 0,
        midBand: 0,
        highBand: 0,
        waveform: Array(repeating: 0, count: 32)
    )
}

/// Isolated UI observable for the KITT visualizer so 30–60 Hz audio frames
/// never trigger re-evaluation of the transcript text or layout machinery.
@MainActor
internal final class AudioMeterState: ObservableObject {
    @Published private(set) var level: Float = 0
    @Published private(set) var lowBand: Float = 0
    @Published private(set) var midBand: Float = 0
    @Published private(set) var highBand: Float = 0
    @Published private(set) var waveform: [Float] = Array(repeating: 0, count: 32)
    @Published private(set) var history: [Float] = Array(repeating: 0, count: 48)

    func update(_ snapshot: AudioMeterSnapshot) {
        level = snapshot.level
        lowBand = snapshot.lowBand
        midBand = snapshot.midBand
        highBand = snapshot.highBand
        waveform = snapshot.waveform
        if !history.isEmpty {
            history.removeFirst()
        }
        history.append(snapshot.level)
    }

    /// Fallback scalar-only update used when the legacy AVAudioRecorder path runs.
    func updateScalarLevel(_ rawLevel: Float) {
        let clamped = rawLevel.isFinite ? min(1, max(0, rawLevel)) : 0
        let prev1 = history.last ?? 0
        let prev2 = history.count >= 2 ? history[history.count - 2] : 0
        let low = min(1, (clamped * 0.55 + prev1 * 0.35 + prev2 * 0.10) * 0.85)
        let high = min(1, abs(clamped - prev1) * 1.4 + clamped * 0.45)
        level = clamped
        lowBand = low
        midBand = clamped
        highBand = high
        if !history.isEmpty {
            history.removeFirst()
        }
        history.append(clamped)
    }

    func reset() {
        level = 0
        lowBand = 0
        midBand = 0
        highBand = 0
        waveform = Array(repeating: 0, count: 32)
        history = Array(repeating: 0, count: 48)
    }
}

/// Zero-allocation 256-point real FFT analyzer tuned for 16 kHz human speech.
/// Splits audio into three independent perceptual bands plus a 32-point signed waveform.
internal final class SpectralAnalyzer {
    private let fftSize = 256
    private let halfSize = 128
    private let log2n: vDSP_Length = 8
    private let fftSetup: FFTSetup?

    private var hannWindow: [Float]
    private var windowed: [Float]
    private var realBuf: [Float]
    private var imagBuf: [Float]
    private var magnitudes: [Float]

    init() {
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        hannWindow = Array(repeating: 0, count: fftSize)
        vDSP_hann_window(&hannWindow, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        windowed = Array(repeating: 0, count: fftSize)
        realBuf = Array(repeating: 0, count: halfSize)
        imagBuf = Array(repeating: 0, count: halfSize)
        magnitudes = Array(repeating: 0, count: halfSize)
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
    }

    func analyze(samples: UnsafeBufferPointer<Float>) -> AudioMeterSnapshot {
        let count = samples.count
        guard count > 0, let base = samples.baseAddress else { return .silent }

        // Overall RMS level
        var meanSquare: Float = 0
        vDSP_measqv(base, 1, &meanSquare, vDSP_Length(count))
        let rms = sqrtf(max(meanSquare, 0))
        let levelDb = 20.0 * log10f(max(rms, 1e-6))
        let level = normalize(db: levelDb, minDb: -54, maxDb: -8)

        // Signed peak-preserving 32-point waveform slice from the most recent window
        let waveBins = 32
        let sliceCount = min(count, 320)
        let sliceStart = count - sliceCount
        var waveform = Array(repeating: Float(0), count: waveBins)
        let stride = max(1, sliceCount / waveBins)
        for bin in 0..<waveBins {
            let start = sliceStart + bin * stride
            let end = min(count, start + stride)
            guard start < end else { continue }
            var peak: Float = 0
            for idx in start..<end {
                let value = base[idx]
                if abs(value) > abs(peak) {
                    peak = value
                }
            }
            waveform[bin] = tanhf(peak * 4.8)
        }

        // 3-band spectral split via 256-point real FFT (62.5 Hz / bin at 16 kHz)
        guard let fftSetup, count >= fftSize else {
            return AudioMeterSnapshot(
                level: level,
                lowBand: level * 0.8,
                midBand: level,
                highBand: level * 0.65,
                waveform: waveform
            )
        }

        let offset = count - fftSize
        vDSP_vmul(base.advanced(by: offset), 1, hannWindow, 1, &windowed, 1, vDSP_Length(fftSize))

        realBuf.withUnsafeMutableBufferPointer { realPtr in
            imagBuf.withUnsafeMutableBufferPointer { imagPtr in
                var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                windowed.withUnsafeBytes { raw in
                    let complexPtr = raw.bindMemory(to: DSPComplex.self)
                    vDSP_ctoz(complexPtr.baseAddress!, 2, &split, 1, vDSP_Length(halfSize))
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(halfSize))
            }
        }

        let scale = 1.0 / Float(fftSize * fftSize)
        let low = bandLevel(bins: 1...5, scale: scale, minDb: -58, maxDb: -14)
        let mid = bandLevel(bins: 6...38, scale: scale, minDb: -60, maxDb: -16)
        let high = bandLevel(bins: 39...118, scale: scale, minDb: -68, maxDb: -24)

        return AudioMeterSnapshot(
            level: level,
            lowBand: low,
            midBand: mid,
            highBand: high,
            waveform: waveform
        )
    }

    private func bandLevel(bins: ClosedRange<Int>, scale: Float, minDb: Float, maxDb: Float) -> Float {
        var sum: Float = 0
        for bin in bins {
            sum += magnitudes[bin]
        }
        let avgPower = (sum / Float(bins.count)) * scale
        let db = 10.0 * log10f(max(avgPower, 1e-10))
        return normalize(db: db, minDb: minDb, maxDb: maxDb)
    }

    private func normalize(db: Float, minDb: Float, maxDb: Float) -> Float {
        guard db.isFinite else { return 0 }
        return min(1, max(0, (db - minDb) / (maxDb - minDb)))
    }
}
