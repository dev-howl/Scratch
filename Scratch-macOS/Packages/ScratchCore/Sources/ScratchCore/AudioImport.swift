import Foundation
import AudioToolbox

/// Decode Finder drops into the same mono 48 kHz samples used for microphone takes.
public enum AudioImport {
    public enum Failure: Error { case unreadable, invalidFormat, tooLarge }
    public static func read(_ url: URL) throws -> [Float] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw Failure.unreadable
        }
        do { return try nativeRead(url) }
        catch Failure.invalidFormat { return try compressedRead(url) }
        catch Failure.unreadable { return try compressedRead(url) }
    }

    // Some hosts cannot start the system codec service. If a local FFmpeg
    // installation exists, pass only the dropped file descriptor and raw PCM.
    private static func compressedRead(_ url: URL) throws -> [Float] {
        let formats = ["mp3":"mp3","m4a":"mov","aac":"aac","flac":"flac","ogg":"ogg","opus":"ogg"]
        guard let format = formats[url.pathExtension.lowercased()],
              let path = ["/opt/homebrew/bin/ffmpeg","/usr/local/bin/ffmpeg"].first(where: {
                  FileManager.default.isExecutableFile(atPath: $0)
              }) else { throw Failure.invalidFormat }
        let task = Process(), pipe = Pipe()
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = ["-nostdin","-v","error","-protocol_whitelist","fd,pipe","-f",format,
                          "-i","fd:","-map","0:a:0","-ac","1","-ar","48000","-f","f32le","pipe:1"]
        task.standardInput = input
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        defer { if task.isRunning { task.terminate() } }
        var pcm = Data()
        while let block = try pipe.fileHandleForReading.read(upToCount: 65536), !block.isEmpty {
            guard pcm.count + block.count < Int(UInt32.max) else { throw Failure.tooLarge }
            pcm.append(block)
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0, !pcm.isEmpty, pcm.count%4 == 0 else { throw Failure.unreadable }
        return pcm.withUnsafeBytes { bytes in bytes.bindMemory(to: Float.self).map { $0.isFinite ? $0 : 0 } }
    }

    private static func nativeRead(_ url: URL) throws -> [Float] {
        var handle: ExtAudioFileRef?
        guard url.isFileURL, ExtAudioFileOpenURL(url as CFURL, &handle) == noErr,
              let file = handle else { throw Failure.unreadable }
        defer { ExtAudioFileDispose(file) }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        guard ExtAudioFileGetProperty(file,kExtAudioFileProperty_FileDataFormat,&size,&format) == noErr,
              (1...32).contains(format.mChannelsPerFrame), format.mSampleRate > 0 else { throw Failure.invalidFormat }
        let channels = format.mChannelsPerFrame
        var pcm = AudioStreamBasicDescription(mSampleRate: NT.sampleRate,
            mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
            mBytesPerPacket: 4*channels, mFramesPerPacket: 1, mBytesPerFrame: 4*channels,
            mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
        guard ExtAudioFileSetProperty(file,kExtAudioFileProperty_ClientDataFormat,size,&pcm) == noErr else {
            throw Failure.invalidFormat
        }
        let count = Int(channels)
        var chunk = [Float](repeating: 0, count: 8192*count)
        var samples = [Float]()
        try chunk.withUnsafeMutableBufferPointer { ptr in
            while true {
                var frames: UInt32 = 8192
                let buffer = AudioBuffer(mNumberChannels: channels, mDataByteSize: frames*4*channels, mData: ptr.baseAddress)
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
                guard ExtAudioFileRead(file,&frames,&list) == noErr else { throw Failure.unreadable }
                if frames == 0 { break }
                guard samples.count + Int(frames) < Int(UInt32.max)/4 else { throw Failure.tooLarge }
                for frame in 0..<Int(frames) {
                    var value: Float = 0
                    for channel in 0..<count { value += ptr[frame*count+channel] }
                    samples.append(value.isFinite ? value / Float(count) : 0)
                }
            }
        }
        guard !samples.isEmpty else { throw Failure.unreadable }
        return samples
    }
}
