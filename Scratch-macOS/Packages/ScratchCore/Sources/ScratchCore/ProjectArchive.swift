import Foundation

/// The single-file project format (`.scratch`), so a demo can be saved anywhere, shared, and reopened.
///
///     "NTRK" | version (1 byte) | header length (UInt32 LE) | header JSON | float32 LE samples for each layer, in order
///
/// Audio is stored losslessly as mono 48 kHz Float32, exactly what the app records.
public enum ProjectArchive {
    public static let fileExtension = "scratch"
    static let magic = Array("NTRK".utf8)
    static let version: UInt8 = 1

    public struct LayerHeader: Codable, Equatable {
        public var id: UUID; public var name: String; public var color: Int; public var muted: Bool; public var pan: Double; public var frames: Int
        public var volume: Double?
        public var roll: Roll?
        public var tuning: Tuning?
        public init(id: UUID, name: String, color: Int, muted: Bool, pan: Double, frames: Int, roll: Roll? = nil, tuning: Tuning? = nil, volume: Double? = nil) {
            self.volume = volume
            self.roll = roll; self.tuning = tuning
            self.id = id; self.name = name; self.color = color; self.muted = muted; self.pan = pan; self.frames = frames
        }
    }
    public struct Header: Codable, Equatable {
        public var name: String; public var bpm: Int?; public var click: Bool; public var layers: [LayerHeader]
        public var beatsPerBar: Int?          // absent in older files, which means 4/4
        public init(name: String, bpm: Int?, click: Bool, layers: [LayerHeader], beatsPerBar: Int? = nil) {
            self.name = name; self.bpm = bpm; self.click = click; self.layers = layers; self.beatsPerBar = beatsPerBar
        }
    }
    public enum ArchiveError: Error, Equatable { case notAProject, unsupportedVersion(Int), corrupt }

    /// `audio[i]` belongs to `header.layers[i]`; the header's frame counts are set from the audio.
    public static func encode(_ header: Header, audio: [[Float]]) -> Data {
        var h = header
        for i in h.layers.indices { h.layers[i].frames = audio[i].count }
        let json = (try? JSONEncoder().encode(h)) ?? Data()
        var d = Data(magic); d.append(version)
        var len = UInt32(json.count).littleEndian
        withUnsafeBytes(of: &len) { d.append(contentsOf: $0) }
        d.append(json)
        for a in audio { a.withUnsafeBufferPointer { d.append(Data(buffer: $0)) } }
        return d
    }

    public static func decode(_ data: Data) throws -> (header: Header, audio: [[Float]]) {
        let bytes = [UInt8](data)
        guard bytes.count >= 9, Array(bytes[0..<4]) == magic else { throw ArchiveError.notAProject }
        guard bytes[4] == version else { throw ArchiveError.unsupportedVersion(Int(bytes[4])) }
        let hl = Int(bytes[5]) | Int(bytes[6]) << 8 | Int(bytes[7]) << 16 | Int(bytes[8]) << 24
        guard hl > 0, 9 + hl <= bytes.count, let header = try? JSONDecoder().decode(Header.self, from: Data(bytes[9..<(9 + hl)])) else { throw ArchiveError.corrupt }
        var offset = 9 + hl
        var audio: [[Float]] = []
        for l in header.layers {
            guard l.frames >= 0, l.frames <= (bytes.count - offset) / 4 else { throw ArchiveError.corrupt }   // truncated or lying header
            let end = offset + l.frames * 4
            audio.append(bytes[offset..<end].withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
            offset = end
        }
        guard offset == bytes.count else { throw ArchiveError.corrupt }                                       // trailing garbage
        return (header, audio)
    }
}
