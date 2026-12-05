import XCTest
@testable import CodaCore
final class LocalCoreTests: XCTestCase {
    func testRemoteRejected() {
        XCTAssertThrowsError(try LocalLibrary.requireLocal(URL(string: "https://example.invalid/audio.mp3")!))
    }
}
