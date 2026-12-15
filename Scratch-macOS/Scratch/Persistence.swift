import Foundation
import ScratchCore

struct SavedLayer: Codable { var id: UUID; var name: String; var color: Int; var muted: Bool; var pan: Double?; var roll: Roll?; var tuning: Tuning?; var volume: Double? }
struct SavedProject: Codable { var name: String; var bpm: Int?; var click: Bool; var beatsPerBar: Int? = nil; var layers: [SavedLayer] }

/// project.json plus one raw Float32 file per layer, in Application Support (the app's own container).
enum Persistence {
    static var directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Scratch", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    private static func audioURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".f32") }

    /// Writes only the layers in `write`; removes audio files that no longer belong to the project.
    static func save(_ project: SavedProject, audio: [(id: UUID, samples: [Float])], write: Set<UUID>) throws {
        for a in audio where write.contains(a.id) {
            let data = a.samples.withUnsafeBufferPointer { Data(buffer: $0) }
            try data.write(to: audioURL(a.id), options: .atomic)
        }
        try JSONEncoder().encode(project).write(to: directory.appendingPathComponent("project.json"), options: .atomic)
        let keep = Set(project.layers.map { $0.id.uuidString + ".f32" })
        for f in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where f.hasSuffix(".f32") && !keep.contains(f) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(f))
        }
    }

    static func load() -> (SavedProject, [UUID: [Float]])? {
        guard let json = try? Data(contentsOf: directory.appendingPathComponent("project.json")),
              let project = try? JSONDecoder().decode(SavedProject.self, from: json) else { return nil }
        var audio: [UUID: [Float]] = [:]
        for l in project.layers {
            guard let d = try? Data(contentsOf: audioURL(l.id)) else { continue }
            audio[l.id] = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        return (project, audio)
    }

    static func reset() { try? FileManager.default.removeItem(at: directory); _ = directory; try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
}
