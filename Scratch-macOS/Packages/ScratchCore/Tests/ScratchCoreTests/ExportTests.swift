import XCTest
@testable import ScratchCore

final class ExportTests: XCTestCase {
    func testFormatsAndEmbeddedTempo() throws {
        let signal = (0..<48001).map { Float(sin(Double($0)*0.05))*0.25 }
        let source = ExportLayerInfo(id: UUID(),name: "Lead",muted: false,duration: 1)
        for format in ExportFormat.allCases {
            let plan = exportPlan(layers: [source],project: "Song",bpm: 123,format: format)
            XCTAssertEqual(plan.items.first?.file,"Song_123bpm_Layer1."+format.rawValue)
            XCTAssertEqual(plan.mixFile,"Full_Mix."+format.rawValue)
            for stereo in [true,false] {
                for bpm in [123,nil] {
                    let bytes = try format.encode(signal,right: stereo ? signal : nil,bpm: bpm,meter: 3)
                    XCTAssertEqual(bytes.range(of: Data("TBPM".utf8)) != nil,bpm != nil)
                    if format == .wav {
                        XCTAssertEqual(bytes.count%2,0)
                        XCTAssertEqual(bytes.range(of: Data("acid".utf8)) != nil,bpm != nil)
                        XCTAssertEqual(bytes[22],stereo ? 2 : 1)
                    } else {
                        XCTAssertTrue(bytes.count > 39000)
                        XCTAssertEqual(bytes.first,bpm == nil ? 255 : 73)
                    }
                }
            }
        }
    }
}

extension ExportTests {
    func testTrackVolume() throws {
        let raw: [Float] = [1,-0.5]
        let half = padTo(raw, frames: 3, volume: 0.5)
        XCTAssertEqual(half,[0.5,-0.25,0])
        XCTAssertEqual(padTo(raw,frames:2,volume:0),[0,0])
        XCTAssertEqual(padTo(raw,frames:2),raw)
        XCTAssertEqual(mixDown([half],frames:3),half)
        XCTAssertEqual(mixDownStereo([(half,1)],frames:3).right,half)
        let h = ProjectArchive.Header(name: "Gain",bpm: 120,click: false,layers: [
            .init(id:UUID(),name:"Beat",color:0,muted:false,pan:0,frames:2,volume:0.5)])
        let restored = try ProjectArchive.decode(ProjectArchive.encode(h,audio:[raw]))
        XCTAssertEqual(restored.header.layers[0].volume,0.5)
        XCTAssertEqual(restored.audio[0],raw)
    }
}
