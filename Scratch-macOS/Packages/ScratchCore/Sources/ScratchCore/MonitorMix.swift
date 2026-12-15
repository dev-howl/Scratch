import Foundation
import os

/// One hardware input, with independent playback controls and pitch history
/// per monitored track. Changes are published between render blocks.
public final class MonitorMix: @unchecked Sendable {
    private struct Route: Sendable {
        let id: UUID
        let tuner: LiveTuner
        let left: Float
        let right: Float
    }
    private let rate: Double
    private let routes = OSAllocatedUnfairLock(initialState: [Route]())
    private var current: [Route] = []
    private var dry = [Float](repeating: 0,count: 4096)
    private var work = [Float](repeating: 0,count: 4096)
    public init(rate: Double) { self.rate = rate }

    public func enable(_ id: UUID, tuning: Tuning?) {
        let tuner = LiveTuner(sampleRate: rate)
        tuner.set(tuning)
        routes.withLock { list in
            guard !list.contains(where: { $0.id == id }) else { return }
            list.append(Route(id: id,tuner: tuner,left: 0,right: 0))
        }
    }
    public func disable(_ id: UUID) {
        routes.withLock { $0.removeAll { $0.id == id } }
    }
    public func tune(_ id: UUID, _ tuning: Tuning?) {
        let tuner = routes.withLock { $0.first { $0.id == id }?.tuner }
        tuner?.set(tuning)
    }
    public func set(_ id: UUID, volume: Double, pan: Double) {
        let gains = panGains(pan)
        let gain = Float(clamp(volume,0,1))
        routes.withLock { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            let tuner = list[i].tuner
            list[i] = Route(id: id,tuner: tuner,left: gains.left*gain,right: gains.right*gain)
        }
    }

    /// The mono input arrives in the left buffer. Always produce both outputs.
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        if let latest = routes.withLockIfAvailable({ $0 }) { current = latest }
        var offset = 0
        while offset < frames {
            let count = min(frames-offset,dry.count)
            for i in 0..<count {
                dry[i] = left[offset+i]
                left[offset+i] = 0; right[offset+i] = 0
            }
            for route in current {
                for i in 0..<count { work[i] = dry[i] }
                route.tuner.process(&work,frames: count)
                for i in 0..<count {
                    left[offset+i] += work[i]*route.left
                    right[offset+i] += work[i]*route.right
                }
            }
            if current.count > 1 {
                for i in offset..<(offset+count) {
                    left[i] = clamp(left[i],-1,1); right[i] = clamp(right[i],-1,1)
                }
            }
            offset += count
        }
    }
}
