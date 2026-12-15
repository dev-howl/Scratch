import Foundation
import os

// One instance per input stream. Only the render callback mutates DSP state.
// The control thread builds the note map, so render never parses scale names.
public final class LiveTuner: @unchecked Sendable {
    private struct Parameters: Sendable {
        let strength: Double
        let targets: [Int]
        init(_ tuning: Tuning?) {
            strength = clamp((tuning?.sensitivity ?? 0)/100,0,1)
            targets = (0...127).map { tuning?.target(Double($0)) ?? $0 }
        }
    }
    private let pending = OSAllocatedUnfairLock(initialState: Parameters(nil))
    private var params = Parameters(nil)
    private let rate: Double, stride: Int, hop: Int
    private var history = [Float](repeating: 0, count: 32768)
    private var cursor = 0, countdown = 0
    private var phase = 0.0, period = 0.0, delta = 0.0, mix = 0.0
    private var voiced = false

    public init(sampleRate: Double) {
        rate = sampleRate
        stride = max(1,Int((sampleRate/6000).rounded()))
        hop = max(1,Int(sampleRate*0.005))
    }
    public func set(_ tuning: Tuning?) {
        let next = Parameters(tuning)
        pending.withLock { $0 = next }
    }

    // Work backwards from the newest sample. No lookahead or delayed dry path.
    private func detect() -> Double? {
        let sr = rate/Double(stride)
        let count = Int(sr*0.018)
        let last = min(Int(sr/68), (history.count-1)/stride-count)
        guard count > 0, last > 6, cursor >= (count+last)*stride else { return nil }
        var a: Float = 0
        for i in 0..<count {
            let v = history[(cursor-1-i*stride) & 32767]
            a += v*v
        }
        guard a > Float(count)*0.000001 else { return nil }
        var left: Float = 0, mid: Float = 0
        for lag in 5...last {
            var b: Float = 0, dot: Float = 0
            for i in 0..<count {
                let j = cursor-1-i*stride
                let v = history[(j-lag*stride) & 32767]
                b += v*v; dot += history[j & 32767]*v
            }
            let right = 2*dot/(a+b)
            if lag > 6 && mid > 0.78 && mid > right && mid >= left {
                let offset = Double(0.5*(left-right)/(left-2*mid+right))
                return (Double(lag-1)+offset)*Double(stride)
            }
            left = mid; mid = right
        }
        return nil
    }
    private func update() {
        guard let p = detect() else { voiced = false; return }
        let midi = 69 + 12*log2(rate/(440*p))
        let lo = clamp(Int(floor(midi)),0,126)
        let a = Double(params.targets[lo]), b = Double(params.targets[lo+1])
        let target = abs(midi-a) < abs(midi-b) ? a : b
        let strength = params.strength
        let desired = 1-pow(2,(target-midi)*strength/12)
        if !voiced || abs(p-period) > period*0.12 {
            period = p; phase = 0; delta = desired; mix = 0
        } else {
            period += (p-period)*0.35
            delta += (desired-delta)*(0.12+0.88*strength)
        }
        voiced = true
    }
    @inline(__always) private func read(_ delay: Double) -> Float {
        let n = Int(delay), j = cursor-1-n
        let x = history[j & 32767]
        return x + Float(delay-Double(n))*(history[(j-1) & 32767]-x)
    }
    public func process(_ out: UnsafeMutablePointer<Float>, frames: Int) {
        if let latest = pending.withLockIfAvailable({ $0 }) { params = latest }
        guard params.strength > 0 else {
            cursor = 0; countdown = 0; voiced = false; mix = 0
            return
        }
        for i in 0..<frames {
            let dry = out[i]
            history[cursor & 32767] = dry; cursor += 1
            if countdown == 0 { update(); countdown = hop }
            countdown -= 1
            mix = clamp(mix + (voiced ? 1 : -1)/(rate*0.003),0,1)
            guard mix > 0 else { continue }
            // Crossfade two past samples one pitch period apart, wrapping at
            // zero weight. No dependence on host buffer size or future input.
            phase += delta/period
            phase -= floor(phase)
            let first = read(phase*period)
            let second = read((phase+1)*period)
            let wet = second + Float(phase)*(first-second)
            out[i] = dry + Float(mix)*(wet-dry)
        }
    }
}
