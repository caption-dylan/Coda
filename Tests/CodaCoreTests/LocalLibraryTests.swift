import XCTest
import Foundation
import AVFoundation
@testable import CodaCore

final class LocalLibraryTests: XCTestCase {
    func testRejectsRemoteURL() {
        XCTAssertThrowsError(try LocalLibrary.requireLocal(URL(string: "https://example.invalid/song.mp3")!))
    }

    func testIndexRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root: root)
        XCTAssertTrue(try library.load().isEmpty)
        let track = LocalTrack(id: UUID(), filename: "test.mp3", title: "Song", artist: "Artist",
                               album: "Album", duration: 10, digest: "abc", favorite: true)
        try library.save([track])
        XCTAssertEqual(try library.load(), [track])
        XCTAssertTrue(library.audioURL(track).isFileURL)
        try library.save([])
        XCTAssertTrue(try library.load().isEmpty)
    }

    func testFolderCandidatesAndSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appendingPathComponent("song.MP3")
        try Data([1,2,3]).write(to: audio)
        try Data().write(to: root.appendingPathComponent("song.lrc"))
        let link = root.appendingPathComponent("link.mp3")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: audio)
        XCTAssertEqual(try LocalLibrary.candidates(root).map(\.lastPathComponent), ["song.MP3"])
        XCTAssertThrowsError(try LocalLibrary.requireLocal(link))
        XCTAssertEqual(try LocalLibrary.digest(audio).count, 64)
    }

    func testImportLocalWaveAndDeduplicate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("tone.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410)!
        buffer.frameLength = 4410
        for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData?[0][i] = 0 }
        do {
            let file = try AVAudioFile(forWriting: source, settings: format.settings)
            try file.write(from: buffer)
        }
        try "[00:00.01]hello".write(to: root.appendingPathComponent("tone.lrc"), atomically: true, encoding: .utf8)
        let library = LocalLibrary(root: root.appendingPathComponent("Library"))
        let imported = try await library.importTrack(source, excluding: [])
        let track = try XCTUnwrap(imported)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.audioURL(track).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.lyricsURL(track).path))
        XCTAssertGreaterThan(track.duration, 0)
        let duplicate = try await library.importTrack(source, excluding: [track.digest])
        XCTAssertNil(duplicate)
        library.deleteFiles(track)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testLRC() {
        let lines = LocalLyric.parse("[00:03.20][00:05.2]A\n[00:01.001]B\n[ar:Artist]")
        XCTAssertEqual(lines.map(\.text), ["B", "A", "A"])
        XCTAssertEqual(lines[0].time, 1.001, accuracy: 0.0001)
        XCTAssertEqual(lines[2].time, 5.2, accuracy: 0.0001)
    }
}
