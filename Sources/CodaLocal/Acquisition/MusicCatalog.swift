import Foundation

enum MusicSource: String, CaseIterable, Identifiable, Sendable {
    case commons = "Wikimedia Commons"
    case jamendo = "Jamendo"
    var id: String { rawValue }

    func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        switch self {
        case .commons:
            return host == "commons.wikimedia.org" || host == "upload.wikimedia.org"
        case .jamendo:
            return host == "api.jamendo.com" || host == "storage.jamendo.com" ||
                host.hasSuffix(".storage.jamendo.com") || host == "usercontent.jamendo.com" ||
                host == "www.jamendo.com"
        }
    }

    func allowsAudio(_ url: URL) -> Bool {
        guard allows(url), let host = url.host?.lowercased() else { return false }
        switch self {
        case .commons: return host == "upload.wikimedia.org"
        case .jamendo: return host == "storage.jamendo.com" || host.hasSuffix(".storage.jamendo.com")
        }
    }
}

struct MusicResult: Identifiable, Equatable, Sendable {
    let id: String
    let source: MusicSource
    let title: String
    let artist: String
    let album: String
    let license: String
    let page: URL
    let audio: URL
    let fileExtension: String
    let size: Int64?
    var attribution: LocalImportMetadata {
        LocalImportMetadata(title: title, artist: artist, album: album, source: source.rawValue,
                            license: license, sourcePage: page.absoluteString)
    }
}

enum MusicCatalogError: LocalizedError {
    case missingClientID, invalidResponse, permission, size, badAudio
    var errorDescription: String? {
        switch self {
        case .missingClientID: return "请填写自己的 Jamendo API Client ID。"
        case .invalidResponse: return "音乐来源返回错误或格式不受支持。"
        case .permission: return "该音频没有明确下载许可，或下载地址不受信任。"
        case .size: return "文件超过 150 MB 或为空。"
        case .badAudio: return "下载内容不是支持的音频文件。"
        }
    }
}

/// Reject redirects outside the selected provider; do not share account cookies.
final class CatalogRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let source: MusicSource
    let audioOnly: Bool
    init(source: MusicSource, audioOnly: Bool = false) { self.source = source; self.audioOnly = audioOnly }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let allowed = request.url.map { audioOnly ? source.allowsAudio($0) : source.allows($0) } ?? false
        completionHandler(allowed ? request : nil)
    }
}

struct MusicCatalog {
    static let maximumBytes: Int64 = 150 * 1024 * 1024
    static func session(source: MusicSource, audioOnly: Bool = false) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.httpAdditionalHeaders = ["User-Agent": "CodaLocal/0.1 (https://github.com/caption-dylan/Coda)"]
        return URLSession(configuration: config, delegate: CatalogRedirectGuard(source: source, audioOnly: audioOnly), delegateQueue: nil)
    }

    static func search(_ keyword: String, source: MusicSource, clientID: String = "", lossless: Bool = false) async throws -> [MusicResult] {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var components: URLComponents
        switch source {
        case .commons:
            components = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
            components.queryItems = [
                .init(name: "action", value: "query"), .init(name: "generator", value: "search"),
                .init(name: "gsrsearch", value: query + " filetype:audio"),
                .init(name: "gsrnamespace", value: "6"), .init(name: "gsrlimit", value: "30"),
                .init(name: "prop", value: "imageinfo"), .init(name: "iiprop", value: "url|size|mime|extmetadata"),
                .init(name: "format", value: "json"), .init(name: "formatversion", value: "2")
            ]
        case .jamendo:
            let key = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { throw MusicCatalogError.missingClientID }
            components = URLComponents(string: "https://api.jamendo.com/v3.0/tracks/")!
            components.queryItems = [
                .init(name: "client_id", value: key), .init(name: "format", value: "json"),
                .init(name: "search", value: query), .init(name: "limit", value: "30"),
                .init(name: "type", value: "single albumtrack"), .init(name: "audiodlformat", value: lossless ? "flac" : "mp32")
            ]
        }
        guard let url = components.url, source.allows(url) else { throw MusicCatalogError.invalidResponse }
        let session = session(source: source)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let final = http.url, source.allows(final), data.count <= 8_000_000 else { throw MusicCatalogError.invalidResponse }
        return try decode(data, source: source, lossless: lossless)
    }

    static func decode(_ data: Data, source: MusicSource, lossless: Bool = false) throws -> [MusicResult] {
        switch source {
        case .commons:
            let body = try JSONDecoder().decode(CommonsResponse.self, from: data)
            guard body.error == nil else { throw MusicCatalogError.invalidResponse }
            return (body.query?.pages ?? []).compactMap { page in
                guard let info = page.imageinfo?.first, let mime = info.mime, mime.hasPrefix("audio/"),
                      let audio = info.url, source.allowsAudio(audio),
                      let pageURL = info.descriptionurl, source.allows(pageURL),
                      let size = info.size, size > 0, size <= maximumBytes else { return nil }
                let ext = audio.pathExtension.lowercased()
                guard LocalLibrary.extensions.contains(ext) else { return nil }
                let metadata = info.extmetadata ?? [:]
                let license = plain(metadata["LicenseShortName"]?.value ?? "")
                guard isOpenLicense(license) else { return nil }
                let filename = String(page.title.dropFirst(page.title.hasPrefix("File:") ? 5 : 0))
                let title = plain(metadata["ObjectName"]?.value ?? (filename as NSString).deletingPathExtension)
                let artist = plain(metadata["Artist"]?.value ?? metadata["Credit"]?.value ?? "")
                return MusicResult(id: "commons:\(page.pageid)", source: source, title: title,
                    artist: artist, album: source.rawValue, license: license, page: pageURL,
                    audio: audio, fileExtension: ext, size: size)
            }
        case .jamendo:
            let body = try JSONDecoder().decode(JamendoResponse.self, from: data)
            guard body.headers.status == "success" else { throw MusicCatalogError.invalidResponse }
            return body.results.compactMap { track in
                guard track.audiodownload_allowed == true, let audio = track.audiodownload,
                      source.allowsAudio(audio), let license = track.license_ccurl,
                      let licenseURL = URL(string: license), isCreativeCommonsURL(licenseURL),
                      let page = track.shareurl, source.allows(page) else { return nil }
                return MusicResult(id: "jamendo:\(track.id)", source: source, title: track.name,
                    artist: track.artist_name, album: track.album_name ?? "", license: license,
                    page: page, audio: audio, fileExtension: lossless ? "flac" : "mp3", size: nil)
            }
        }
    }

    static func isOpenLicense(_ name: String) -> Bool {
        let normalized = name.lowercased()
        return normalized == "public domain" || normalized == "cc0" || normalized.hasPrefix("cc0 ") ||
            normalized.range(of: #"^cc by(?:-sa)?(?: [0-9]+(?:\.[0-9]+)?(?: [a-z]+)?)?$"#, options: .regularExpression) != nil
    }

    static func isCreativeCommonsURL(_ url: URL) -> Bool {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.lowercased() == "creativecommons.org" else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        if parts.count >= 2 && parts[0] == "publicdomain" { return ["zero", "mark"].contains(parts[1]) }
        return parts.count >= 3 && parts[0] == "licenses" &&
            ["by", "by-sa", "by-nd", "by-nc", "by-nc-sa", "by-nc-nd"].contains(parts[1])
    }

    static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Download into a private temporary folder; playback is not allowed from a remote URL.
    /// A streamed byte limit avoids storing unbounded or malformed responses.
    static func download(_ result: MusicResult, progress: @escaping @Sendable (Int64, Int64?) async -> Void) async throws -> URL {
        guard result.source.allowsAudio(result.audio), LocalLibrary.extensions.contains(result.fileExtension),
              result.size.map({ $0 > 0 && $0 <= maximumBytes }) ?? true else { throw MusicCatalogError.permission }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("music." + result.fileExtension)
        let session = session(source: result.source, audioOnly: true)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: result.audio)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let final = http.url, result.source.allowsAudio(final),
                  let mime = http.mimeType?.lowercased(),
                  mime.hasPrefix("audio/") || mime == "application/octet-stream" || mime == "application/ogg" else {
                throw MusicCatalogError.badAudio
            }
            let expected = response.expectedContentLength
            guard expected <= maximumBytes else { throw MusicCatalogError.size }
            let total = expected > 0 ? expected : result.size
            guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw MusicCatalogError.badAudio }
            let handle = try FileHandle(forWritingTo: target)
            defer { try? handle.close() }
            var buffer = Data()
            buffer.reserveCapacity(64 * 1024)
            var written: Int64 = 0
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 64 * 1024 {
                    try Task.checkCancellation()
                    written += Int64(buffer.count)
                    guard written <= maximumBytes else { throw MusicCatalogError.size }
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    await progress(written, total)
                }
            }
            written += Int64(buffer.count)
            guard written > 0, written <= maximumBytes, expected <= 0 || expected == written else { throw MusicCatalogError.size }
            try handle.write(contentsOf: buffer)
            try handle.synchronize()
            try Task.checkCancellation()
            await progress(written, total)
            return target
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private struct CommonsResponse: Decodable {
        struct APIError: Decodable { let code: String? }
        struct Query: Decodable { let pages: [Page]? }
        struct Page: Decodable { let pageid: Int; let title: String; let imageinfo: [Info]? }
        struct Info: Decodable {
            struct Value: Decodable {
                let value: String?
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    value = try? c.decode(String.self, forKey: .value)
                }
                enum CodingKeys: String, CodingKey { case value }
            }
            let url: URL?
            let descriptionurl: URL?
            let mime: String?
            let size: Int64?
            let extmetadata: [String: Value]?
        }
        let query: Query?
        let error: APIError?
    }

    private struct JamendoResponse: Decodable {
        struct Header: Decodable { let status: String }
        struct Track: Decodable {
            let id: String
            let name: String
            let artist_name: String
            let album_name: String?
            let license_ccurl: String?
            let audiodownload: URL?
            let audiodownload_allowed: Bool?
            let shareurl: URL?
        }
        let headers: Header
        let results: [Track]
    }
}
