import Foundation

/// Which channel of an audio interface to record. Interfaces expose several inputs; Scratch records mono layers, so one
/// input (or a mix of the first two, for a stereo mic) has to be chosen.
public enum InputChannelChoice: Equatable, Sendable {
    case channel(Int)          // 0-based: 0 is "Input 1"
    case mixFirstTwo           // average of inputs 1 and 2

    /// A single integer for UserDefaults: -1 = mix, otherwise the 0-based channel.
    public var stored: Int { if case .channel(let c) = self { return c } else { return -1 } }
    public init(stored: Int) { self = stored < 0 ? .mixFirstTwo : .channel(stored) }
    public static let `default` = InputChannelChoice.channel(0)

    public func title(of index: Int = 0) -> String {
        switch self { case .channel(let c): "Input \(c + 1)"; case .mixFirstTwo: "Inputs 1 + 2 (mono mix)" }
    }
}

/// Picks the chosen channel out of a multichannel buffer. If the device has fewer channels than asked for (a mono mic after
/// you picked "Input 2" on an interface), it falls back to what exists instead of recording silence or crashing.
public func monoFromChannels(_ channels: [[Float]], choice: InputChannelChoice) -> [Float] {
    guard let first = channels.first else { return [] }
    switch choice {
    case .channel(let c):
        return channels[min(max(0, c), channels.count - 1)]
    case .mixFirstTwo:
        guard channels.count > 1 else { return first }
        let a = channels[0], b = channels[1]
        return (0..<min(a.count, b.count)).map { (a[$0] + b[$0]) * 0.5 }
    }
}

/// The choices worth offering for a device with this many input channels.
public func inputChannelChoices(forChannelCount n: Int) -> [InputChannelChoice] {
    guard n > 0 else { return [.channel(0)] }
    var out: [InputChannelChoice] = (0..<min(n, 32)).map { .channel($0) }
    if n >= 2 { out.append(.mixFirstTwo) }
    return out
}
