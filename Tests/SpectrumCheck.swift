import AppKit
import Combine
import CoreAudio

@main enum SpectrumCheck {
    @MainActor static func main() {
        let rate = 48000.0
        for (expected, frequency) in [100.0, 250, 630, 1600, 4000, 10000].enumerated() {
            let analyzer = SpectrumAnalyzer(sampleRate: rate)
            // Synthetic tones verify frequency routing, including opposite-phase stereo.
            for i in 0..<4096 {
                let sample = Float(0.2 * sin(2 * Double.pi * frequency * Double(i) / rate))
                analyzer.push(left: sample, right: -sample)
            }
            let bands = analyzer.snapshot()
            let strongest = bands.indices.max(by: { bands[$0] < bands[$1] })!
            precondition(strongest == expected && bands[expected] > 0.5, "Incorrect band for \(frequency) Hz: \(bands)")
            for i in bands.indices where i != expected {
                precondition(bands[expected] - bands[i] > 0.3, "Excessive band leakage: \(bands)")
            }
            for _ in 0..<4096 { analyzer.push(left: 0, right: 0) }
            precondition(analyzer.snapshot().allSatisfy { $0 == 0 }, "Silence must not animate")
            print("PASS \(Int(frequency)) Hz -> band \(expected + 1), stereo phase, silence")
        }
        let analyzer = SpectrumAnalyzer(sampleRate: rate)
        var index = 0
        func tone(_ amplitude: Double, frames: Int) -> CGFloat {
            for _ in 0..<frames {
                let sample = Float(amplitude * sin(2 * Double.pi * 250 * Double(index) / rate))
                analyzer.push(left: sample, right: sample)
                index += 1
            }
            return CGFloat(analyzer.snapshot()[1])
        }
        let quiet = tone(0.006, frames: 4096)
        let steady = tone(0.10, frames: 4096)
        let beat = tone(0.60, frames: 2048)
        let silence = tone(0, frames: 4096)
        precondition(quiet < 0.05 && steady > 0.4 && beat > steady + 0.25 && beat < 0.99 && silence == 0,
                     "Expected a low floor, visible steady signal and unclipped transient: \([quiet, steady, beat, silence])")

        let rise = AudioSpectrum.smoothedLevel(steady, toward: beat, over: 1.0 / 60)
        precondition(rise - steady > (beat - steady) * 0.5 && rise < beat)
        let fall = AudioSpectrum.smoothedLevel(beat, toward: silence, over: 0.09)
        precondition(fall > beat * 0.3 && fall < beat * 0.4)
        precondition(AudioSpectrum.smoothedLevel(beat, toward: beat, over: 1.0 / 60) == beat)
        print("PASS quiet signal, transient headroom and smoothing: \([quiet, steady, beat, silence])")
        checkBuffers(rate: rate)
        checkBarUpdates()
    }

    private static func checkBuffers(rate: Double) {
        for layout in ["mono", "interleaved", "separate"] {
            let blocked = SpectrumAnalyzer(sampleRate: rate)
            let single = SpectrumAnalyzer(sampleRate: rate)
            let buffers = AudioBufferList.allocate(maximumBuffers: layout == "separate" ? 2 : 1)
            defer { buffers.unsafeMutablePointer.deallocate() }
            buffers.count = layout == "separate" ? 2 : 1
            var position = 0
            for frames in [511, 1537, 73, 2049, 512, 1355] {
                let left = (position..<(position + frames)).map { index -> Float in
                    index.isMultiple(of: 317) ? .nan : Float(0.2 * sin(2 * .pi * 250 * Double(index) / rate))
                }
                let right = (position..<(position + frames)).map { index -> Float in
                    index.isMultiple(of: 491) ? .infinity : Float(0.16 * sin(2 * .pi * 4000 * Double(index) / rate))
                }
                position += frames
                let interleaved: [Float] = layout == "interleaved" ? zip(left, right).flatMap { [$0, $1, Float.zero] } : left
                let planarRight: [Float] = right.dropLast().flatMap { [$0, Float.zero] }
                interleaved.withUnsafeBufferPointer { first in
                    planarRight.withUnsafeBufferPointer { second in
                        buffers[0] = AudioBuffer(mNumberChannels: layout == "interleaved" ? 3 : 1,
                                                 mDataByteSize: UInt32(first.count * MemoryLayout<Float>.stride),
                                                 mData: UnsafeMutableRawPointer(mutating: first.baseAddress))
                        if layout == "separate" {
                            buffers[1] = AudioBuffer(mNumberChannels: 2,
                                                     mDataByteSize: UInt32(second.count * MemoryLayout<Float>.stride),
                                                     mData: UnsafeMutableRawPointer(mutating: second.baseAddress))
                        }
                        blocked.consume(UnsafePointer(buffers.unsafeMutablePointer))
                    }
                }
                for index in 0..<(layout == "separate" ? frames - 1 : frames) {
                    single.push(left: left[index], right: layout == "mono" ? left[index] : right[index])
                }
                let actual = blocked.snapshot()
                let expected = single.snapshot()
                precondition(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.000_002 },
                             "\(layout) at \(position) input frames: \(actual) differs from push \(expected)")
            }
        }
        print("PASS AudioBufferList input matches push through FFT boundaries, strides, a short channel, and non-finite samples")
    }

    @MainActor private static func checkBarUpdates() {
        let spectrum = AudioSpectrum()
        let frame = CGRect(x: 0, y: 0, width: SpectrumBarDisplay.width, height: SpectrumBarDisplay.height)
        let view = SpectrumBarDisplay.BarsView(frame: frame)
        let overlapping = SpectrumBarDisplay.BarsView(frame: frame)
        var viewChanges = 0
        let observer = spectrum.objectWillChange.sink { viewChanges += 1 }
        defer { observer.cancel() }
        view.observe(spectrum)
        overlapping.observe(spectrum)
        let layers = view.layer!.sublayers!
        precondition(layers.count == 6 && view.hitTest(.zero) == nil)
        let color = ArtworkPalette.fallback.waveformGradients(barCount: 6, background: .black)
        view.setColors(color, darkRim: 0.8)
        precondition(layers.allSatisfy { $0.borderWidth == 0.45 && ($0 as? CAGradientLayer)?.colors?.count == 4 })
        spectrum.smooth(toward: [0.1, 0.2, 0.3, 0.4, 0.7, 1], over: 1.0 / 30)
        let heights = layers.map { $0.bounds.height }
        precondition(zip(heights, heights.dropFirst()).allSatisfy { $0 < $1 } && heights.first! > 2.25)
        precondition(overlapping.layer!.sublayers!.map { $0.bounds.height } == heights && viewChanges == 0)
        precondition(zip(layers, view.layer!.sublayers!).allSatisfy { $0 === $1 })
        precondition(layers.allSatisfy { $0.sublayers?.first?.bounds.size == $0.bounds.size })
        let secondSource = AudioSpectrum()
        view.observe(secondSource)
        precondition(layers.allSatisfy { $0.bounds.height == 2.25 })
        spectrum.stop()
        precondition(overlapping.layer!.sublayers!.allSatisfy { $0.bounds.height == 2.25 })
        SpectrumBarDisplay.dismantleNSView(view, coordinator: ())
        secondSource.smooth(toward: [1, 1, 1, 1, 1, 1], over: 1.0 / 30)
        precondition(layers.allSatisfy { $0.bounds.height == 2.25 })
        print("PASS six fixed layers update two views without SwiftUI notifications; stop, rebinding and dismantling stay isolated")
    }
}
