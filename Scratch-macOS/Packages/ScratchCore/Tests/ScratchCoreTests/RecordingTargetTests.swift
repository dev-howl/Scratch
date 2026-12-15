import XCTest
import ScratchCore

final class RecordingTargetTests: XCTestCase {
    struct Track: Identifiable {
        let id: Int
        let drum: Bool
    }
    let drum = Track(id: 1, drum: true)
    let audio = Track(id: 2, drum: false)

    func testRWithClosedPanelAndUnarmedDrum() {
        XCTAssertEqual(KeyRouter.route(keyCode: 15, character: "r", hasMenuModifier: false,
                                       isRepeat: false, synthOpen: false, drumsOpen: false), .record)
        XCTAssertEqual(RecordingTarget.resolve([drum], armedID: nil, isDrum: \.drum)?.id, drum.id)
        XCTAssertEqual(RecordingTarget.resolve([drum], armedID: 99, isDrum: \.drum)?.id, drum.id)
    }

    func testKeepExplicitChoiceForOtherProjects() {
        XCTAssertNil(RecordingTarget.resolve([Track](), armedID: nil, isDrum: \.drum))
        XCTAssertNil(RecordingTarget.resolve([audio], armedID: nil, isDrum: \.drum))
        XCTAssertNil(RecordingTarget.resolve([drum, audio], armedID: nil, isDrum: \.drum))
        XCTAssertEqual(RecordingTarget.resolve([drum, audio], armedID: audio.id, isDrum: \.drum)?.id, audio.id)
    }
}
