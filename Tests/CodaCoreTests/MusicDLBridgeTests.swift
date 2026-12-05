import XCTest
@testable import CodaCore

final class MusicDLBridgeTests: XCTestCase {
    func testRegistrySnapshot() {
        XCTAssertEqual(MusicDLBridge.knownSources.count, 57)
        XCTAssertEqual(Set(MusicDLBridge.knownSources).count, MusicDLBridge.knownSources.count)
        XCTAssertTrue(MusicDLBridge.defaultSources.isSubset(of: Set(MusicDLBridge.knownSources)))
    }
    func testDownloadVisibilityReasons() {
        let sources = MusicDLBridge.authorizedDownloadSources
        func track(_ source: String, _ id: String?) -> BridgeTrack {
            BridgeTrack(id: "row", source: source, title: "test", artist: "", album: "",
                        format: "mp3", duration: "", size: nil, providerID: id)
        }
        XCTAssertNotNil(track("QQMusicClient", "123").downloadUnavailableReason(serviceSources: sources, clientID: ""))
        XCTAssertNotNil(track("WikimediaCommonsMusicClient", nil).downloadUnavailableReason(serviceSources: sources, clientID: ""))
        XCTAssertNotNil(track("WikimediaCommonsMusicClient", "abc").downloadUnavailableReason(serviceSources: sources, clientID: ""))
        XCTAssertNotNil(track("WikimediaCommonsMusicClient", "123").downloadUnavailableReason(serviceSources: [], clientID: ""))
        XCTAssertNil(track("WikimediaCommonsMusicClient", "123").downloadUnavailableReason(serviceSources: sources, clientID: ""))
        XCTAssertNotNil(track("JamendoMusicClient", "123").downloadUnavailableReason(serviceSources: sources, clientID: " "))
        XCTAssertNil(track("JamendoMusicClient", "123").downloadUnavailableReason(serviceSources: sources, clientID: "test"))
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
