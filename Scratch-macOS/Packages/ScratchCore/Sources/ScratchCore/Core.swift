import Foundation

/// Pure logic for Scratch: no UI, no audio hardware, so it can be unit-tested from the command line.
public enum NT {
    public static let sampleRate: Double = 48_000
    public static let peakRate = 100            // waveform peaks are stored at 100 per second
}

public struct PaletteColor: Sendable {
    public let name: String
    public let bg: UInt32
    public let bar: UInt32
}
public let layerPalette: [PaletteColor] = [
    .init(name: "Tangerine",  bg: 0xFFE8D6, bar: 0xFF9F1C),
    .init(name: "Mint",       bg: 0xD8F3DC, bar: 0x2EC4B6),
    .init(name: "Periwinkle", bg: 0xE0EAFF, bar: 0x5E60CE),
    .init(name: "Butter",     bg: 0xFFF3B0, bar: 0xF4A261),
]
public let defaultLayerNames = ["GUITAR", "VOCAL", "KEYS", "BASS", "BEATS", "IDEA"]

public func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(hi, max(lo, v)) }

/// 00:00.0
public func formatTime(_ t: Double) -> String {
    let t = max(0, t.isFinite ? t : 0)
    let m = Int(t) / 60, s = Int(t) % 60, d = Int(t * 10) % 10
    return String(format: "%02d:%02d.%d", m, s, d)
}

/// Tap tempo: average of the last 6 intervals (milliseconds in), needs 2+ taps. Clamped to 40...240.
public func bpmFromTaps(_ timesMs: [Double]) -> Int? {
    guard timesMs.count >= 2 else { return nil }
    let intervals = zip(timesMs.dropFirst(), timesMs).map { $0 - $1 }
    let last = intervals.suffix(6)
    let avg = last.reduce(0, +) / Double(last.count)
    guard avg > 0 else { return nil }
    return clamp(Int((60_000 / avg).rounded()), 40, 240)
}

// MARK: - Waveform peaks

/// Max |sample| per 10 ms.
public func computePeaks(_ data: [Float], sampleRate: Double = NT.sampleRate) -> [Float] {
    let bin = max(1, Int((sampleRate / Double(NT.peakRate)).rounded()))
    var peaks = [Float](repeating: 0, count: (data.count + bin - 1) / bin)
    for (i, v) in data.enumerated() {
        let a = abs(v), b = i / bin
        if a > peaks[b] { peaks[b] = a }
    }
    return peaks
}

/// Largest peak between t0 and t1 seconds. Out-of-range is silence, not a crash.
public func peakRange(_ peaks: [Float], _ t0: Double, _ t1: Double) -> Float {
    let a = max(0, Int(floor(t0 * Double(NT.peakRate))))
    let b = min(peaks.count, max(a + 1, Int(ceil(t1 * Double(NT.peakRate)))))
    guard a < b else { return 0 }
    var m: Float = 0
    for i in a..<b where peaks[i] > m { m = peaks[i] }
    return m
}

// MARK: - Audio helpers

/// Mono 24-bit PCM WAV.
public func encodeWav24(_ samples: [Float], sampleRate: Int = 48_000) -> Data { writeWav24([samples], sampleRate: sampleRate) }

/// Stereo 24-bit PCM WAV (left and right must be the same length).
public func encodeWav24Stereo(left: [Float], right: [Float], sampleRate: Int = 48_000) -> Data {
    writeWav24([left, right], sampleRate: sampleRate)
}

private func writeWav24(_ channels: [[Float]], sampleRate: Int) -> Data {
    let ch = channels.count, n = channels.first?.count ?? 0
    let blockAlign = 3 * ch, bytes = n * blockAlign
    var d = Data(); d.reserveCapacity(44 + bytes)
    func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + bytes)); d.append(contentsOf: Array("WAVE".utf8))
    d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(UInt16(ch)); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * blockAlign)); u16(UInt16(blockAlign)); u16(24)
    d.append(contentsOf: Array("data".utf8)); u32(UInt32(bytes))
    var body = [UInt8](repeating: 0, count: bytes)
    var o = 0
    for i in 0..<n {
        for c in 0..<ch {
            let v = max(-1, min(1, channels[c][i]))
            var q = Int32((v < 0 ? Double(v) * 8_388_608 : Double(v) * 8_388_607).rounded())
            if q < 0 { q += 0x1_000_000 }
            body[o] = UInt8(q & 255); body[o + 1] = UInt8((q >> 8) & 255); body[o + 2] = UInt8((q >> 16) & 255)
            o += 3
        }
    }
    d.append(contentsOf: body)
    return d
}

/// Equal-power pan law: -1 = hard left, 0 = centre (-3 dB each side), +1 = hard right.
public func panGains(_ pan: Double) -> (left: Float, right: Float) {
    let a = (clamp(pan, -1, 1) + 1) * Double.pi / 4
    return (Float(cos(a)), Float(sin(a)))
}

/// Pans each mono layer into a stereo bus. Scaled down (both sides equally) only if it would clip.
public func mixDownStereo(_ layers: [(samples: [Float], pan: Double)], frames: Int) -> (left: [Float], right: [Float]) {
    var l = [Float](repeating: 0, count: frames), r = l
    for (s, pan) in layers {
        let g = panGains(pan)
        for i in 0..<min(s.count, frames) { l[i] += s[i] * g.left; r[i] += s[i] * g.right }
    }
    let peak = max(l.reduce(0) { max($0, abs($1)) }, r.reduce(0) { max($0, abs($1)) })
    if peak > 0.98 { let g = 0.98 / peak; for i in 0..<frames { l[i] *= g; r[i] *= g } }
    return (l, r)
}

/// Sum of arrays, scaled down only if it would clip.
public func mixDown(_ arrays: [[Float]], frames: Int) -> [Float] {
    var out = [Float](repeating: 0, count: frames)
    for a in arrays { for i in 0..<min(a.count, frames) { out[i] += a[i] } }
    let peak = out.reduce(0) { max($0, abs($1)) }
    if peak > 0.98 { let g = 0.98 / peak; for i in out.indices { out[i] *= g } }
    return out
}

/// Zero-pad or trim to exactly `frames`, so every stem has the same length and starts at 0.
public func padTo(_ s: [Float], frames: Int, volume: Double = 1) -> [Float] {
    if volume != 1 {
        let gain = Float(clamp(volume,0,1))
        var result = [Float](repeating: 0,count: frames)
        for i in 0..<min(frames,s.count) { result[i] = s[i]*gain }
        return result
    }
    if s.count >= frames { return Array(s.prefix(frames)) }
    return s + [Float](repeating: 0, count: frames - s.count)
}

// MARK: - Solo / mute

public protocol MuteSolo { var isMuted: Bool { get }; var isSolo: Bool { get } }

/// Solo beats mute: if anything is soloed only soloed layers are heard, otherwise everything unmuted.
/// Export ignores solo: it is a listening state.
public func isAudible<L: MuteSolo>(_ l: L, in layers: [L]) -> Bool {
    layers.contains(where: { $0.isSolo }) ? l.isSolo : !l.isMuted
}

// MARK: - Naming + export plan

public func safeName(_ s: String) -> String {
    var out = ""
    var lastUnderscore = false
    for ch in s {
        if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-") { out.append(ch); lastUnderscore = false }
        else if !lastUnderscore { out.append("_"); lastUnderscore = true }
    }
    out = out.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    return out.isEmpty ? "SCRATCH" : out
}

/// SUNSHINE_DEMO_01_96bpm_Layer1.wav (the BPM tag appears only when a tempo is set)
public func stemFilename(project: String, bpm: Int?, n: Int) -> String {
    safeName(project) + (bpm.map { "_\($0)bpm" } ?? "") + "_Layer\(n).wav"
}
public func wavBytes(frames: Int) -> Int { 44 + frames * 3 }
public func humanSize(_ bytes: Int) -> String {
    bytes < 1_048_576 ? "\(max(1, Int((Double(bytes) / 1024).rounded()))) KB" : String(format: "%.1f MB", Double(bytes) / 1_048_576)
}

public struct ExportLayerInfo {
    public let id: UUID; public let name: String; public let muted: Bool; public let duration: Double; public let pan: Double
    public init(id: UUID, name: String, muted: Bool, duration: Double, pan: Double = 0) {
        self.id = id; self.name = name; self.muted = muted; self.duration = duration; self.pan = pan
    }
}
public struct ExportItem: Equatable { public let id: UUID; public let n: Int; public let name: String; public let file: String; public let included: Bool }
public struct ExportPlan {
    public let items: [ExportItem]
    public let frames: Int
    public let duration: Double
    public let format: ExportFormat
    public var mixFile: String { "Full_Mix." + format.rawValue }
    public let mixIncluded: Bool
    /// Stems are always mono and dry. The mix is stereo when any included layer is panned, mono otherwise.
    public let mixIsStereo: Bool
    public var bytes: Int { format == .wav ? wavBytes(frames: frames) : Int(duration*40000) }
    public var mixBytes: Int { format == .wav ? 44 + frames * (mixIsStereo ? 6 : 3) : bytes }
    /// Files that will actually be written: included stems plus the mix.
    public var fileCount: Int { items.filter(\.included).count + (mixIncluded ? 1 : 0) }
}

/// Muted layers are skipped entirely and do not stretch the stems.
/// Track numbers follow track order, so Logic's track order matches.
public func exportPlan(layers: [ExportLayerInfo], project: String, bpm: Int?, sampleRate: Double = NT.sampleRate, format: ExportFormat = .wav) -> ExportPlan {
    let items = layers.enumerated().map { i, l in
        ExportItem(id: l.id, n: i + 1, name: l.name, file: String(stemFilename(project: project, bpm: bpm, n: i + 1).dropLast(3)) + format.rawValue, included: !l.muted)
    }
    let dur = zip(layers, items).filter { $0.1.included }.map { $0.0.duration }.max() ?? 0
    let panned = zip(layers, items).contains { $0.1.included && abs($0.0.pan) > 0.001 }
    return ExportPlan(items: items, frames: Int((dur * sampleRate).rounded()), duration: dur, format: format,
                      mixIncluded: items.contains(where: \.included), mixIsStereo: panned)
}

// MARK: - Timeline + metronome

/// Visible length in seconds: starts at 16 s, grows in 8 s steps with 2 s of headroom.
public func viewDuration(forMax maxDur: Double) -> Double { max(16, ceil((maxDur + 2) / 8) * 8) }
public func firstBeatIndex(startPos p0: Double, beat: Double) -> Int { max(0, Int(ceil(p0 / beat - 1e-9))) }
public func beatOffset(index k: Int, beat: Double, startPos p0: Double) -> Double { Double(k) * beat - p0 }

// MARK: - Delete + undo

/// Delete with restore-at-original-index.
public struct DeleteStack<Item: Identifiable> {
    public private(set) var items: [(item: Item, index: Int, at: Double)] = []
    public init() {}
    public var count: Int { items.count }
    public mutating func push(_ item: Item, index: Int, at: Double) { items.append((item, index, at)) }
    public mutating func undo() -> (item: Item, index: Int, at: Double)? { items.popLast() }
    public mutating func drop(_ id: Item.ID) { items.removeAll { $0.item.id == id } }
    public func contains(_ id: Item.ID) -> Bool { items.contains { $0.item.id == id } }
}

/// R and REC share this destination. A lone drum track can be played again
/// after opening a project, even though projects don't persist the armed ID.
public enum RecordingTarget {
    public static func resolve<Track: Identifiable>(_ tracks: [Track], armedID: Track.ID?,
                                                     isDrum: (Track) -> Bool) -> Track? {
        if tracks.count == 1, let only = tracks.first, isDrum(only) { return only }
        return tracks.first { $0.id == armedID }
    }
}
