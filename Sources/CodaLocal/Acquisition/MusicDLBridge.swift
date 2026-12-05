import Foundation

struct BridgeSourceList: Decodable {
    let version: String
    let sources: [String]
    let downloadSources: [String]?
}

struct BridgeTrack: Decodable, Identifiable {
    let id: String
    let source: String
    let title: String
    let artist: String
    let album: String
    let format: String
    let duration: String
    let size: Int64?
    let providerID: String?
    var canRequestDownload: Bool {
        MusicDLBridge.authorizedDownloadSources.contains(source) &&
        providerID?.range(of: #"^[0-9]{1,20}$"#, options: .regularExpression) != nil
    }

    func downloadUnavailableReason(serviceSources: Set<String>, clientID: String) -> String? {
        guard MusicDLBridge.authorizedDownloadSources.contains(source) else { return "该音源暂仅支持搜索" }
        guard serviceSources.contains(source) else { return "服务端未启用此下载接口，请更新并重启服务" }
        guard canRequestDownload else { return "缺少有效的曲目 ID，请重新搜索" }
        if source == "JamendoMusicClient", clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "请先填写 Jamendo Client ID"
        }
        return nil
    }
}

struct BridgeSearchResult: Decodable {
    let results: [BridgeTrack]
    let counts: [String: Int]
    let errors: [String: String]?
}

enum MusicDLBridge {
    private struct Failure: Decodable { let error: String }
    static let authorizedDownloadSources: Set<String> = ["WikimediaCommonsMusicClient", "JamendoMusicClient"]
    // Snapshot of the upstream registry, shown even before connection.
    // A successful connection replaces this with the actual installed registry.
    static let knownSources = [
        "QQMusicClient",
        "KugouMusicClient",
        "StreetVoiceMusicClient",
        "SodaMusicClient",
        "FiveSingMusicClient",
        "NeteaseMusicClient",
        "QianqianMusicClient",
        "MiguMusicClient",
        "KuwoMusicClient",
        "BilibiliMusicClient",
        "BodianMusicClient",
        "MOOVMusicClient",
        "YouTubeMusicClient",
        "JooxMusicClient",
        "AppleMusicClient",
        "JamendoMusicClient",
        "SoundCloudMusicClient",
        "DeezerMusicClient",
        "QobuzMusicClient",
        "SpotifyMusicClient",
        "TIDALMusicClient",
        "FMAMusicClient",
        "JioSaavnMusicClient",
        "OpenGameArtMusicClient",
        "SunoMusicClient",
        "WikimediaCommonsMusicClient",
        "AudiusMusicClient",
        "CCMixterMusicClient",
        "XimalayaMusicClient",
        "LizhiMusicClient",
        "QingtingMusicClient",
        "LRTSMusicClient",
        "ITunesMusicClient",
        "MP3JuiceMusicClient",
        "TuneHubMusicClient",
        "GDStudioMusicClient",
        "MyFreeMP3MusicClient",
        "JBSouMusicClient",
        "XiaoBaiMusicClient",
        "MituMusicClient",
        "BuguyyMusicClient",
        "GequbaoMusicClient",
        "YinyuedaoMusicClient",
        "XiagebaMusicClient",
        "FangpiMusicClient",
        "FiveSongMusicClient",
        "KKWSMusicClient",
        "GequhaiMusicClient",
        "HeishanMusicClient",
        "HTQYYMusicClient",
        "TwoT58MusicClient",
        "YinyuekuMusicClient",
        "GequkeMusicClient",
        "MGMP3MusicClient",
        "LeedodoMusicClient",
        "SgogoMusicClient",
        "XMFWAVMusicClient",
    ]
    static let defaultSources: Set<String> = [
        "QQMusicClient", "NeteaseMusicClient", "KugouMusicClient", "KuwoMusicClient", "MiguMusicClient"
    ]
    static let names: [String: String] = [
        "QQMusicClient": "QQ 音乐", "NeteaseMusicClient": "网易云音乐", "KugouMusicClient": "酷狗音乐",
        "KuwoMusicClient": "酷我音乐", "MiguMusicClient": "咪咕音乐", "SodaMusicClient": "汽水音乐",
        "BodianMusicClient": "波点音乐", "QianqianMusicClient": "千千音乐", "FiveSingMusicClient": "5SING",
        "StreetVoiceMusicClient": "街声", "BilibiliMusicClient": "Bilibili 音乐", "MOOVMusicClient": "摩音符",
        "WikimediaCommonsMusicClient": "Wikimedia Commons", "JamendoMusicClient": "Jamendo",
        "XimalayaMusicClient": "喜马拉雅", "LizhiMusicClient": "荔枝 FM", "QingtingMusicClient": "蜻蜓 FM",
        "LRTSMusicClient": "懒人听书"
    ]
    static func label(_ source: String) -> String {
        names[source] ?? source.replacingOccurrences(of: "MusicClient", with: "")
    }
    static func endpoint(_ value: String) throws -> URL {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { throw BridgeError.invalidEndpoint }
        #if os(macOS)
        if scheme == "http", host == "127.0.0.1" { return url }
        #endif
        guard scheme == "https" else { throw BridgeError.invalidEndpoint }
        return url
    }
    enum BridgeError: LocalizedError {
        case invalidEndpoint, missingToken, status(Int, String?), badResponse
        var errorDescription: String? {
            switch self {
            case .invalidEndpoint: return "请输入 HTTPS 服务地址；Mac 也支持本机 127.0.0.1。"
            case .missingToken: return "请输入 musicdl 服务访问令牌。"
            case .status(let code, let detail): return "musicdl 服务返回 HTTP \(code)。\(detail ?? "请检查服务终端和音源状态。")"
            case .badResponse: return "musicdl 服务返回了无效数据。"
            }
        }
    }
    final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private static func request<T: Decodable>(_ type: T.Type, base: String, token: String,
                                               path: String, body: Data? = nil) async throws -> T {
        let baseURL = try endpoint(base)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.rangeOfCharacter(from: .newlines) == nil else { throw BridgeError.missingToken }
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = path == "v1/search" ? 250 : 15
        config.timeoutIntervalForResource = path == "v1/search" ? 255 : 20
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw BridgeError.badResponse }
        guard data.count <= 2 * 1024 * 1024 else { throw BridgeError.badResponse }
        guard http.statusCode == 200 else {
            let detail = (try? JSONDecoder().decode(Failure.self, from: data))?.error
            throw BridgeError.status(http.statusCode, detail.map { String($0.prefix(300)) })
        }
        return try JSONDecoder().decode(type, from: data)
    }
    struct DownloadMetadata: Decodable {
        let ext: String
        let license: String
        let page: String
    }
    static func download(base: String, token: String, track: BridgeTrack, clientID: String,
                         lossless: Bool) async throws -> (URL, LocalImportMetadata) {
        guard track.canRequestDownload, let providerID = track.providerID else { throw BridgeError.badResponse }
        struct Payload: Encodable {
            let source: String
            let provider_id: String
            let client_id: String
            let lossless: Bool
        }
        let baseURL = try endpoint(base)
        let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty, secret.rangeOfCharacter(from: .newlines) == nil else { throw BridgeError.missingToken }
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/download"))
        request.httpMethod = "POST"
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Payload(source: track.source, provider_id: providerID,
                                                            client_id: clientID, lossless: lossless))
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 200
        config.timeoutIntervalForResource = 220
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (temporary, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse else { throw BridgeError.badResponse }
        let size = (try temporary.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
        if http.statusCode != 200 {
            let detail = size <= 16_384 ? (try? JSONDecoder().decode(Failure.self, from: Data(contentsOf: temporary)))?.error : nil
            throw BridgeError.status(http.statusCode, detail)
        }
        guard size > 0, Int64(size) <= MusicCatalog.maximumBytes,
              let header = http.value(forHTTPHeaderField: "X-Coda-Metadata"),
              let data = Data(base64Encoded: header), data.count <= 8192,
              let meta = try? JSONDecoder().decode(DownloadMetadata.self, from: data),
              LocalLibrary.extensions.contains(meta.ext), !meta.license.isEmpty else { throw BridgeError.badResponse }
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("music." + meta.ext)
        do { try FileManager.default.moveItem(at: temporary, to: file) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        return (file, LocalImportMetadata(title: track.title, artist: track.artist, album: track.album,
                                         source: label(track.source), license: meta.license, sourcePage: meta.page))
    }
    static func sources(base: String, token: String) async throws -> BridgeSourceList {
        try await request(BridgeSourceList.self, base: base, token: token, path: "v1/sources")
    }
    static func search(base: String, token: String, keyword: String, sources: Set<String>) async throws -> BridgeSearchResult {
        struct Payload: Encodable { let keyword: String; let sources: [String] }
        let body = try JSONEncoder().encode(Payload(keyword: keyword, sources: sources.sorted()))
        return try await request(BridgeSearchResult.self, base: base, token: token, path: "v1/search", body: body)
    }
}
