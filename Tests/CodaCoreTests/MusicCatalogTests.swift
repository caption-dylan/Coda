import Foundation
import XCTest
@testable import CodaCore

final class MusicCatalogTests: XCTestCase {
    func testJamendoOnlyPermittedDownloads() throws {
        let data = Data("""
        {"headers":{"status":"success"},"results":[
        {"id":"1","name":"Good","artist_name":"Artist","album_name":"Album","license_ccurl":"http://creativecommons.org/licenses/by/4.0/","audiodownload":"https://prod-1.storage.jamendo.com/download/track/1/mp32/","audiodownload_allowed":true,"shareurl":"https://www.jamendo.com/track/1"},
        {"id":"2","name":"Denied","artist_name":"Artist","license_ccurl":"http://creativecommons.org/licenses/by/4.0/","audiodownload":"https://prod-1.storage.jamendo.com/download/track/2/mp32/","audiodownload_allowed":false,"shareurl":"https://www.jamendo.com/track/2"},
        {"id":"3","name":"WrongHost","artist_name":"Artist","license_ccurl":"http://creativecommons.org/licenses/by/4.0/","audiodownload":"https://example.org/a.mp3","audiodownload_allowed":true,"shareurl":"https://www.jamendo.com/track/3"}]}
        """.utf8)
        let results = try MusicCatalog.decode(data, source: .jamendo)
        XCTAssertEqual(results.map(\.id), ["jamendo:1"])
        XCTAssertEqual(results.first?.attribution.artist, "Artist")
        XCTAssertEqual(try MusicCatalog.decode(data, source: .jamendo, lossless: true).first?.fileExtension, "flac")
    }

    func testCommonsLicenseAndFormat() throws {
        let data = Data("""
        {"query":{"pages":[
        {"pageid":1,"title":"File:Good.mp3","imageinfo":[{"url":"https://upload.wikimedia.org/a.mp3","descriptionurl":"https://commons.wikimedia.org/wiki/File:Good.mp3","mime":"audio/mpeg","size":1234,"extmetadata":{"LicenseShortName":{"value":"CC BY-SA 4.0"},"Artist":{"value":"<a>Artist</a>"}}}]},
        {"pageid":2,"title":"File:Unknown.mp3","imageinfo":[{"url":"https://upload.wikimedia.org/b.mp3","descriptionurl":"https://commons.wikimedia.org/wiki/File:Unknown.mp3","mime":"audio/mpeg","size":1234,"extmetadata":{}}]},
        {"pageid":3,"title":"File:Unsupported.ogg","imageinfo":[{"url":"https://upload.wikimedia.org/c.ogg","descriptionurl":"https://commons.wikimedia.org/wiki/File:Unsupported.ogg","mime":"audio/ogg","size":1234,"extmetadata":{"LicenseShortName":{"value":"CC0"}}}]}]}}
        """.utf8)
        let results = try MusicCatalog.decode(data, source: .commons)
        XCTAssertEqual(results.map(\.id), ["commons:1"])
        XCTAssertEqual(results.first?.artist, "Artist")
    }

    func testHostAndLicenseBoundaries() {
        XCTAssertFalse(MusicSource.commons.allowsAudio(URL(string: "http://upload.wikimedia.org/a.mp3")!))
        XCTAssertFalse(MusicSource.jamendo.allowsAudio(URL(string: "https://storage.jamendo.com.example.org/a")!))
        XCTAssertFalse(MusicSource.commons.allowsAudio(URL(string: "https://commons.wikimedia.org/a")!))
        XCTAssertFalse(MusicCatalog.isOpenLicense("CC BY-NC 4.0"))
        XCTAssertTrue(MusicCatalog.isOpenLicense("CC BY 4.0"))
    }
}
