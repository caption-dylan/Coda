import SwiftUI

@MainActor
struct MusicDLSearchView: View {
    @ObservedObject var player: LocalPlayer
    @AppStorage("CodaMusicJamendoClientID") private var clientID = ""
    @State private var lossless = false
    @State private var downloadSelection: BridgeTrack?
    @State private var imported: Set<String> = []
    @Environment(\.dismiss) private var dismiss
    @AppStorage("CodaMusicDLServiceURL") private var endpoint = ""
    @State private var token = ""
    @State private var sources = MusicDLBridge.knownSources
    @State private var selected = MusicDLBridge.defaultSources
    @State private var version = ""
    @State private var downloadSources: Set<String> = []
    @State private var onlyDownloadable = false
    @State private var query = ""
    @State private var filter = ""
    @State private var results: [BridgeTrack] = []
    @State private var counts: [String: Int] = [:]
    @State private var sourceErrors: [String: String] = [:]
    @State private var progressText = "正在查询 musicdl 服务"
    @State private var task: Task<Void, Never>?
    @State private var message = ""
    @State private var showSources = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("musicdl 多音源搜索").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }
            }
            TextField("服务地址（HTTPS 或 Mac 本机地址）", text: $endpoint)
                .textFieldStyle(.roundedBorder).disabled(task != nil)
            HStack {
                SecureField("服务访问令牌", text: $token).textFieldStyle(.roundedBorder)
                    .disabled(task != nil)
                Button("连接 / 刷新音源") { connect() }.disabled(task != nil || token.isEmpty)
            }
            HStack {
                Text(version.isEmpty ? "上游注册表 \(sources.count) 个音源（尚未连接）" : "musicdl \(version) · \(sources.count) 个音源")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("选择音源（\(selected.count)）") { showSources = true }.disabled(task != nil)
            }
            HStack {
                TextField("歌曲、歌手、专辑关键词", text: $query)
                    .textFieldStyle(.roundedBorder).disabled(task != nil)
                    .onSubmit { search() }
                Button("搜索") { search() }.buttonStyle(.borderedProminent)
                    .disabled(task != nil || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selected.isEmpty || version.isEmpty)
            }
            if task != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progressText).font(.caption)
                    Spacer()
                    Button("取消") { task?.cancel() }
                }
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            if !counts.isEmpty {
                Text(counts.sorted { $0.key < $1.key }.map { "\(MusicDLBridge.label($0.key)) \($0.value)" }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(3)
            }
            if !sourceErrors.isEmpty {
                DisclosureGroup("异常音源（\(sourceErrors.count)）") {
                    ForEach(sourceErrors.keys.sorted(), id: \.self) { source in
                        Text(MusicDLBridge.label(source) + "： " + (sourceErrors[source] ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if selected.contains("JamendoMusicClient") || results.contains(where: { $0.source == "JamendoMusicClient" }) {
                TextField("Jamendo API Client ID（授权下载）", text: $clientID).textFieldStyle(.roundedBorder).disabled(task != nil)
                Toggle("Jamendo 优先 FLAC", isOn: $lossless).disabled(task != nil)
            }
            HStack {
                Toggle("仅显示可申请下载", isOn: $onlyDownloadable)
                Spacer()
                Text("可申请下载 \(results.filter { unavailableReason($0) == nil }.count)/\(results.count)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if onlyDownloadable && !results.isEmpty && visibleResults.isEmpty {
                Text("当前结果没有可核验下载许可的曲目；关闭筛选可查看全部结果。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            List(visibleResults) { row in
                HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title).font(.headline).lineLimit(2)
                    Text([row.artist, row.album].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Text(MusicDLBridge.label(row.source))
                        if !row.format.isEmpty { Text(row.format.uppercased()) }
                        if !row.duration.isEmpty { Text(row.duration) }
                        if let size = row.size { Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    if imported.contains(row.id) {
                        Label("已导入", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green).font(.caption)
                    } else {
                        let reason = unavailableReason(row)
                        Button { downloadSelection = row } label: {
                            Label("下载", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(.bordered)
                        .disabled(reason != nil || task != nil || player.importing)
                        .accessibilityLabel("下载 " + row.title)
                        if let reason {
                            Text(reason).font(.caption2).foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: 145, alignment: .trailing)
                        }
                    }
                }
                }.padding(.vertical, 3)
            }.listStyle(.plain)
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 600, minHeight: 540)
        #endif
        .sheet(isPresented: $showSources) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("选择音源").font(.headline)
                    Spacer()
                    Button("完成") { showSources = false }
                }
                HStack {
                    Button("全选") { selected = Set(sources) }
                    Button("清空") { selected = [] }
                    Button("常用华语") { selected = Set(sources).intersection(MusicDLBridge.defaultSources) }
                }
                TextField("筛选平台", text: $filter).textFieldStyle(.roundedBorder)
                List(sources.filter {
                    filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) ||
                    MusicDLBridge.label($0).localizedCaseInsensitiveContains(filter)
                }, id: \.self) { source in
                    Toggle(MusicDLBridge.label(source), isOn: Binding(
                        get: { selected.contains(source) },
                        set: { if $0 { selected.insert(source) } else { selected.remove(source) } }
                    ))
                }
            }.padding()
            #if os(macOS)
            .frame(minWidth: 400, minHeight: 480)
            #endif
        }
        .confirmationDialog("检查下载许可并导入？", isPresented: Binding(
            get: { downloadSelection != nil }, set: { if !$0 { downloadSelection = nil } }),
            titleVisibility: .visible, presenting: downloadSelection) { row in
                Button("下载到本地曲库") { downloadSelection = nil; download(row) }
                Button("取消", role: .cancel) { downloadSelection = nil }
            } message: { row in Text(row.title + " · " + MusicDLBridge.label(row.source)) }
        .onDisappear { task?.cancel() }
    }

    private var visibleResults: [BridgeTrack] {
        onlyDownloadable ? results.filter { unavailableReason($0) == nil } : results
    }

    private func unavailableReason(_ row: BridgeTrack) -> String? {
        row.downloadUnavailableReason(serviceSources: downloadSources, clientID: clientID)
    }

    private func download(_ row: BridgeTrack) {
        guard task == nil, !player.importing, unavailableReason(row) == nil else { return }
        let base = endpoint, secret = token, key = clientID, quality = lossless
        progressText = "检查许可并下载：" + row.title
        message = ""
        task = Task {
            defer { task = nil }
            do {
                let (file, attribution) = try await MusicDLBridge.download(base: base, token: secret,
                    track: row, clientID: key, lossless: quality)
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                try Task.checkCancellation()
                let added = try await player.importCompletedFile(file, attribution: attribution)
                imported.insert(row.id)
                message = added ? "已下载并导入：" + row.title : "本地曲库已有相同音频。"
            } catch { message = Task.isCancelled ? "已取消。" : error.localizedDescription }
        }
    }

    private func connect() {
        guard task == nil else { return }
        let base = endpoint, secret = token
        message = ""; version = ""; downloadSources = []; results = []; counts = [:]; sourceErrors = [:]
        progressText = "正在连接 musicdl 服务"
        task = Task {
            defer { task = nil }
            do {
                let value = try await MusicDLBridge.sources(base: base, token: secret)
                try Task.checkCancellation()
                sources = Array(Set(value.sources)).sorted()
                selected = selected.intersection(sources)
                if selected.isEmpty { selected = Set(sources).intersection(MusicDLBridge.defaultSources) }
                version = value.version
                downloadSources = Set(value.downloadSources ?? [])
                message = "已连接，读取到 \(sources.count) 个注册音源，\(downloadSources.count) 个授权下载音源。"
                if value.downloadSources == nil { message += " 请更新并重启桥接服务以启用下载。" }
            } catch { message = Task.isCancelled ? "已取消。" : error.localizedDescription }
        }
    }

    private func search() {
        guard task == nil, !selected.isEmpty, !version.isEmpty,
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let base = endpoint, secret = token, keyword = query, chosen = selected
        results = []; counts = [:]; sourceErrors = [:]; message = ""
        task = Task {
            defer { task = nil }
            do {
                // Return useful batches without waiting for every selected source.
                let ordered = chosen.sorted()
                for start in stride(from: 0, to: ordered.count, by: 5) {
                    try Task.checkCancellation()
                    let batch = Array(ordered[start..<min(start + 5, ordered.count)])
                    progressText = "搜索 \(start + 1)–\(start + batch.count)/\(ordered.count)："
                        + batch.map { MusicDLBridge.label($0) }.joined(separator: "、")
                    do {
                        let value = try await MusicDLBridge.search(base: base, token: secret, keyword: keyword, sources: Set(batch))
                        try Task.checkCancellation()
                        results.append(contentsOf: value.results)
                        counts.merge(value.counts) { _, new in new }
                        sourceErrors.merge(value.errors ?? [:]) { _, new in new }
                    } catch {
                        try Task.checkCancellation()
                        for source in batch { sourceErrors[source] = error.localizedDescription }
                    }
                    message = "已处理 \(start + batch.count)/\(ordered.count) 个音源 · \(results.count) 条结果"
                }
                message = "搜索完成：\(results.count) 条结果，\(sourceErrors.count) 个音源异常。0 条不一定表示歌曲不存在。"
            } catch { message = Task.isCancelled ? "已取消。" : error.localizedDescription }
        }
    }
}
