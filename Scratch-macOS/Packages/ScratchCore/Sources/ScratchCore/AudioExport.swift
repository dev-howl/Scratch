import Foundation
import Darwin

public enum ExportFormat: String, CaseIterable, Sendable {
    case wav, mp3

    public func encode(_ left: [Float], right: [Float]? = nil, bpm: Int?, meter: Int) throws -> Data {
        guard right == nil || left.count == right?.count else { throw ExportError.invalid }
        let tag = tempoTag(bpm)
        switch self {
        case .mp3:
            return try mp3(left, right, tag)
        case .wav:
            guard left.count < (Int(UInt32.max)-256)/(right == nil ? 3 : 6) else { throw ExportError.invalid }
            var data = right.map { encodeWav24Stereo(left: left, right: $0) } ?? encodeWav24(left)
            if !data.count.isMultiple(of: 2) { data.append(0) }
            if let bpm, !tag.isEmpty {
                // ACID loop metadata. The beat count describes the padded stem,
                // while the float field preserves the exact project tempo.
                let beats = max(1,Int((Double(left.count)*Double(bpm)/(60*NT.sampleRate)).rounded()))
                data.append(contentsOf: "acid".utf8)
                data.le(UInt32(24))
                data.le(UInt32(0)); data.le(UInt16(0)); data.le(UInt16(0x8000))
                data.le(UInt32(0)); data.le(UInt32(beats))
                data.le(UInt16(4)); data.le(UInt16(meter == 3 ? 3 : 4))
                data.le(Float(bpm).bitPattern)
                data.append(contentsOf: "id3 ".utf8)
                data.le(UInt32(tag.count)); data.append(tag)
                if !data.count.isMultiple(of: 2) { data.append(0) }
            }
            var size = UInt32(data.count-8).littleEndian
            withUnsafeBytes(of: &size) { data.replaceSubrange(4..<8,with:$0) }
            return data
        }
    }

    private func tempoTag(_ bpm: Int?) -> Data {
        guard let bpm, (1...999).contains(bpm) else { return Data() }
        // ID3v2.3 text frame. Both lengths fit in one synchsafe byte.
        let digits = Array(String(bpm).utf8)
        var tag = Data([73,68,51,3,0,0,0,0,0,UInt8(11+digits.count)])
        tag.append(contentsOf: "TBPM".utf8)
        tag.append(contentsOf: [0,0,0,UInt8(1+digits.count),0,0,0])
        tag.append(contentsOf: digits)
        return tag
    }

    private enum ExportError: LocalizedError {
        case unavailable, invalid, encode
        var errorDescription: String? {
            switch self {
            case .unavailable: return "MP3 encoder unavailable. Try WAV."
            case .invalid: return "Invalid or oversized audio."
            case .encode: return "MP3 encoding failed."
            }
        }
    }

    private func mp3(_ left: [Float], _ right: [Float]?, _ tag: Data) throws -> Data {
        let file = "libmp3lame.0.dylib"
        var path = Bundle.main.privateFrameworksURL?.appendingPathComponent(file).path ?? ""
        #if DEBUG
        if !FileManager.default.fileExists(atPath: path) {
            path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../../Codecs/"+file).standardizedFileURL.path
        }
        #endif
        guard let library = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { throw ExportError.unavailable }
        defer { dlclose(library) }
        func symbol<T>(_ name: String, _ type: T.Type) throws -> T {
            guard let pointer = dlsym(library,"lame_"+name) else { throw ExportError.unavailable }
            return unsafeBitCast(pointer,to: type)
        }
        typealias Handle = OpaquePointer
        typealias InitFn = @convention(c) () -> Handle?
        typealias Action = @convention(c) (Handle) -> Int32
        typealias SetFn = @convention(c) (Handle,Int32) -> Int32
        typealias Encode = @convention(c) (Handle,UnsafePointer<Float>,UnsafePointer<Float>,Int32,UnsafeMutablePointer<UInt8>,Int32) -> Int32
        typealias Flush = @convention(c) (Handle,UnsafeMutablePointer<UInt8>,Int32) -> Int32
        typealias Header = @convention(c) (Handle,UnsafeMutablePointer<UInt8>,Int) -> Int
        let close = try symbol("close", Action.self)
        guard !left.isEmpty, let handle = try symbol("init",InitFn.self)() else { throw ExportError.invalid }
        defer { _ = close(handle) }
        for (key,value) in [("num_channels",right == nil ? 1 : 2),("in_samplerate",48000),
                            ("out_samplerate",48000),("brate",320),("bWriteVbrTag",1)] {
            guard try symbol("set_"+key,SetFn.self)(handle,Int32(value)) == 0 else { throw ExportError.encode }
        }
        guard try symbol("init_params",Action.self)(handle) >= 0 else { throw ExportError.encode }
        let encode = try symbol("encode_buffer_ieee_float",Encode.self)
        let flush = try symbol("encode_flush",Flush.self)
        let header = try symbol("get_lametag_frame",Header.self)
        var result = tag
        let capacity: Int32 = 32768
        var buffer = [UInt8](repeating: 0,count: Int(capacity))
        try left.withUnsafeBufferPointer { a in
            try (right ?? left).withUnsafeBufferPointer { b in
                for offset in stride(from: 0,to: left.count,by: 8192) {
                    let count = Int32(min(8192,left.count-offset))
                    let n = encode(handle,a.baseAddress!+offset,b.baseAddress!+offset,count,&buffer,capacity)
                    guard n >= 0 else { throw ExportError.encode }
                    result.append(contentsOf: buffer.prefix(Int(n)))
                }
            }
        }
        let tail = flush(handle,&buffer,capacity)
        guard tail >= 0 else { throw ExportError.encode }
        result.append(contentsOf: buffer.prefix(Int(tail)))
        // Replace the reserved Info frame with final delay and padding for gapless readers.
        let n = header(handle,&buffer,Int(capacity))
        guard n > 0, n <= buffer.count, tag.count+n <= result.count else { throw ExportError.encode }
        result.replaceSubrange(tag.count..<(tag.count+n),with: buffer.prefix(n))
        return result
    }
}

private extension Data {
    mutating func le<T: FixedWidthInteger>(_ x: T) {
        var value = x.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}
