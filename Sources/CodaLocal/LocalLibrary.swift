import Foundation
import AVFoundation
import CryptoKit

/// Optional attribution and fallback tags for an imported audio file.
struct LocalImportMetadata: Codable, Equatable, Sendable {
    let title: String
    let artist: String
    let album: String
    let source: String
    let license: String
    let sourcePage: String
}

struct LocalTrack: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let filename: String
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    let digest: String
    var favorite = false
    var attribution: LocalImportMetadata? = nil

    var subtitle: String {
        [artist, album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

enum LocalLibraryError: LocalizedError {
    case notLocal, unsupported, empty
    var errorDescription: String? {
        switch self {
        case .notLocal: return "只支持设备上的本地文件。"
        case .unsupported: return "无法解码此音频文件。"
        case .empty: return "没有找到可导入的音频文件。"
        }
    }
}

/// The library owns copies. Original user files are never modified or removed.
struct LocalLibrary: Sendable {
    let root: URL
    static let extensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "caf", "flac", "alac", "mp4"]
    var indexURL: URL { root.appendingPathComponent("library.json") }

    static func defaultRoot() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Coda Local", isDirectory: true)
    }

    func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func audioURL(_ track: LocalTrack) -> URL {
        directory(track.id).appendingPathComponent("audio." + URL(fileURLWithPath: track.filename).pathExtension.lowercased())
    }
    func lyricsURL(_ track: LocalTrack) -> URL { directory(track.id).appendingPathComponent("lyrics.lrc") }
    func artworkURL(_ track: LocalTrack) -> URL { directory(track.id).appendingPathComponent("artwork") }

    func load() throws -> [LocalTrack] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return [] }
        return try JSONDecoder().decode([LocalTrack].self, from: Data(contentsOf: indexURL))
    }

    func save(_ tracks: [LocalTrack]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(tracks).write(to: indexURL, options: .atomic)
    }

    static func requireLocal(_ url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { throw LocalLibraryError.notLocal }
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isUbiquitousItemKey, .volumeIsLocalKey])
        guard values.isSymbolicLink != true, values.isUbiquitousItem != true,
              values.volumeIsLocal != false else { throw LocalLibraryError.notLocal }
    }

    static func candidates(_ url: URL) throws -> [URL] {
        try requireLocal(url)
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if values.isDirectory != true {
            return values.isRegularFile == true && extensions.contains(url.pathExtension.lowercased()) ? [url] : []
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .isUbiquitousItemKey, .volumeIsLocalKey]
        guard let iterator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var results: [URL] = []
        for case let file as URL in iterator {
            let info = try? file.resourceValues(forKeys: Set(keys))
            if info?.isSymbolicLink == true || info?.isUbiquitousItem == true || info?.volumeIsLocal == false {
                iterator.skipDescendants()
                continue
            }
            if info?.isRegularFile == true, extensions.contains(file.pathExtension.lowercased()) { results.append(file) }
        }
        return results.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func digest(_ url: URL) throws -> String {
        try requireLocal(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", Int($0)) }.joined()
    }

    func importTrack(_ source: URL, excluding digests: Set<String>, attribution: LocalImportMetadata? = nil) async throws -> LocalTrack? {
        try Self.requireLocal(source)
        guard Self.extensions.contains(source.pathExtension.lowercased()) else { throw LocalLibraryError.unsupported }
        let hash = try Self.digest(source)
        guard !digests.contains(hash) else { return nil }
        let id = UUID()
        let folder = directory(id)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let target = folder.appendingPathComponent("audio." + source.pathExtension.lowercased())
            try fm.copyItem(at: source, to: target)
            let decoder = try AVAudioPlayer(contentsOf: target)
            guard decoder.duration.isFinite, decoder.duration > 0 else { throw LocalLibraryError.unsupported }
            let duration = decoder.duration
            let asset = AVURLAsset(url: target)
            let metadata = (try? await asset.load(.commonMetadata)) ?? []
            func value(_ key: AVMetadataKey) async -> String {
                guard let item = metadata.first(where: { $0.commonKey == key }) else { return "" }
                return (try? await item.load(.stringValue)) ?? ""
            }
            let title = await value(.commonKeyTitle)
            let artist = await value(.commonKeyArtist)
            let album = await value(.commonKeyAlbumName)
            let track = LocalTrack(id: id, filename: source.lastPathComponent,
                title: title.isEmpty ? (attribution?.title ?? source.deletingPathExtension().lastPathComponent) : title,
                artist: artist.isEmpty ? (attribution?.artist ?? "") : artist,
                album: album.isEmpty ? (attribution?.album ?? "") : album,
                duration: duration, digest: hash, attribution: attribution)
            if let item = metadata.first(where: { $0.commonKey == .commonKeyArtwork }),
               let data = try? await item.load(.dataValue), !data.isEmpty, data.count <= 20_000_000 {
                try? data.write(to: artworkURL(track), options: .atomic)
            }
            let sidecar = source.deletingPathExtension().appendingPathExtension("lrc")
            if fm.fileExists(atPath: sidecar.path), (try? Self.requireLocal(sidecar)) != nil {
                try? fm.copyItem(at: sidecar, to: lyricsURL(track))
            }
            return track
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    func deleteFiles(_ track: LocalTrack) {
        try? FileManager.default.removeItem(at: directory(track.id))
    }
}

struct LocalLyric: Identifiable, Equatable {
    let id: Int
    let time: TimeInterval
    let text: String

    static func parse(_ source: String) -> [LocalLyric] {
        let pattern = try! NSRegularExpression(pattern: #"\[(\d+):(\d{1,2})(?:[.:](\d{1,3}))?\]"#)
        var entries: [(TimeInterval, String)] = []
        for line in source.components(separatedBy: .newlines) {
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            let matches = pattern.matches(in: line, range: range)
            guard let last = matches.last else { continue }
            let text = ns.substring(from: NSMaxRange(last.range)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            for match in matches {
                guard let minutes = Double(ns.substring(with: match.range(at: 1))),
                      let seconds = Double(ns.substring(with: match.range(at: 2))), seconds < 60 else { continue }
                let fraction = match.range(at: 3)
                let milliseconds = fraction.location == NSNotFound ? 0 :
                    (Double("0." + ns.substring(with: fraction)) ?? 0)
                entries.append((minutes * 60 + seconds + milliseconds, text))
            }
        }
        return entries.sorted { $0.0 < $1.0 }.enumerated().map { LocalLyric(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }
}
