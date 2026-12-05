import XCTest
@testable import CodaCore

final class MusicDLBridgeTests: XCTestCase {
    func testRegistrySnapshot() {
        XCTAssertEqual(MusicDLBridge.knownSources.count, 57)
        XCTAssertEqual(Set(MusicDLBridge.knownSources).count, MusicDLBridge.knownSources.count)
        XCTAssertTrue(MusicDLBridge.defaultSources.isSubset(of: Set(MusicDLBridge.knownSources)))
    }
    func testEndpointPolicy() throws {
        XCTAssertThrowsError(try MusicDLBridge.endpoint("http://example.com:8765"))
        XCTAssertThrowsError(try MusicDLBridge.endpoint("https://user:password@example.com"))
        XCTAssertThrowsError(try MusicDLBridge.endpoint("https://example.com/?token=abc"))
        XCTAssertNoThrow(try MusicDLBridge.endpoint("https://example.com"))
        #if os(macOS)
        XCTAssertNoThrow(try MusicDLBridge.endpoint("http://127.0.0.1:8765"))
        #endif
    }
}
