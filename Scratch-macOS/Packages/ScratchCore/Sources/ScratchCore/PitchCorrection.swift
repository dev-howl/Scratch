import Foundation

public struct Tuning: Codable, Equatable, Sendable {
    public var root = 0
    public var scale = "Chromatic"
    public var sensitivity = 85.0
    public init() {}
    public static let scales = ["Chromatic", "Major", "Minor", "Harmonic minor", "Major pentatonic", "Minor pentatonic"]
    private static let intervals = [Array(0...11), [0,2,4,5,7,9,11], [0,2,3,5,7,8,10], [0,2,3,5,7,8,11], [0,2,4,7,9], [0,3,5,7,10]]

    public func target(_ midi: Double) -> Int {
        let allowed = Self.intervals[Self.scales.firstIndex(of: scale) ?? 0]
        let n = Int(midi.rounded())
        return (n-6...n+6).filter { allowed.contains(($0 - root % 12 + 120) % 12) }
            .min { abs(Double($0)-midi) < abs(Double($1)-midi) } ?? n
    }

    // Normalized autocorrelation at 6 kHz. Pick the first strong local peak,
    // interpolating between lags to retain sub-semitone precision.
    private func period(_ x: [Float], _ center: Int) -> Double? {
        let start = center - 60
        guard start >= 0, start + 210 < x.count else { return nil }
        var a = Float.zero
        for i in start..<start+120 { a += x[i]*x[i] }
        guard a > 0.00012 else { return nil }
        var left: Float = 0, mid: Float = 0
        for lag in 5...90 {
            var b = Float.zero, dot = Float.zero
            for i in start..<start+120 {
                let v = x[i+lag]
                b += v*v; dot += x[i]*v
            }
            let right = 2*dot/(a+b)
            if lag > 6 && mid > 0.78 && mid > right && mid >= left {
                return 8 * (Double(lag-1) + Double(0.5*(left-right)/(left-2*mid+right)))
            }
            left = mid; mid = right
        }
        return nil
    }

    // Pitch-synchronous overlap-add. Keep unvoiced regions and duration intact.
    public func process(_ dry: [Float]) -> [Float] {
        let strength = clamp(sensitivity/100, 0, 1)
        guard strength > 0, dry.count > 2400 else { return dry }
        var down = [Float](repeating: 0, count: dry.count/8)
        for i in down.indices {
            for j in 0..<8 { down[i] += dry[i*8+j] * 0.125 }
        }
        var wet = [Float](repeating: 0, count: dry.count)
        var weights = wet
        var position = 0.0, shift = 0.0, correction = 0.0
        var analysis = -1, pitch: Double?
        while Int(position) < dry.count {
            let frame = Int(position)/480
            if frame != analysis {
                analysis = frame
                pitch = period(down, frame*60)
                if let p = pitch {
                    let midi = 69 + 12*log2(48000/(440*p))
                    correction += (strength*(Double(target(midi))-midi)-correction)*(0.15+0.85*strength)
                } else { correction = 0 }
            }
            guard let p = pitch else { position += 120; shift = 0; continue }
            let hop = p / pow(2, correction/12)
            shift -= (shift/p).rounded()*p
            let center = Int(position.rounded())
            let offset = Int(shift.rounded())
            let radius = Int(hop.rounded())
            for j in -radius...radius {
                let dst = center + j, src = dst + offset
                guard dry.indices.contains(dst), dry.indices.contains(src) else { continue }
                let weight = Float(1 - abs(Double(j)/Double(radius)))
                wet[dst] += dry[src]*weight
                weights[dst] += weight
            }
            shift += p - hop
            position += hop
        }
        for i in wet.indices {
            wet[i] = wet[i]/max(1, weights[i]) + dry[i]*max(0, 1-weights[i])
        }
        return wet
    }
}
