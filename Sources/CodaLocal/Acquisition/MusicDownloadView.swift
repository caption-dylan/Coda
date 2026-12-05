import SwiftUI

@MainActor
struct MusicDownloadView: View {
    @ObservedObject var player: LocalPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var source: MusicSource = .commons
    @State private var query = ""
    @State private var showMusicDL = false
    @AppStorage("CodaMusicJamendoClientID") private var clientID = ""
    @State private var lossless = false
    @State private var results: [MusicResult] = []
    @State private var selection: MusicResult?
    @State private var active: Task<Void, Never>?
    @State private var downloading: MusicResult?
    @State private var received: Int64 = 0
    @State private var expected: Int64?
    @State private var message = ""
    @State private var searched = false
    @State private var completed: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("音乐下载", systemImage: "arrow.down.circle").font(.title2.bold())
                Spacer()
                Button("musicdl 多音源") { showMusicDL = true }.disabled(active != nil)
                Button("完成") { dismiss() }
            }
            Text("只下载来源明确允许保存的音乐。下载完成并验证后加入本地曲库，不提供在线播放。")
                .font(.caption).foregroundStyle(.secondary)
            Picker("音源", selection: $source) {
                ForEach(MusicSource.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).disabled(active != nil)
            .onChange(of: source) { _ in results = []; completed = []; searched = false; message = "" }
            if source == .jamendo {
                TextField("Jamendo API Client ID", text: $clientID)
                    .textFieldStyle(.roundedBorder).disabled(active != nil)
                Toggle("优先 FLAC 无损下载", isOn: $lossless).disabled(active != nil)
                    .onChange(of: lossless) { _ in results = []; searched = false }
                Text("需要在 Jamendo 开发者平台申请 Client ID。").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                TextField("歌曲、歌手或关键词", text: $query).textFieldStyle(.roundedBorder)
                    .onSubmit { if active == nil { search() } }.disabled(active != nil)
                Button("搜索") { search() }.buttonStyle(.borderedProminent)
                    .disabled(active != nil || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if active != nil {
                if let track = downloading {
                    Text("下载：\(track.title)").font(.subheadline)
                    if let expected, expected > 0 {
                        ProgressView(value: min(Double(received) / Double(expected), 1))
                    } else { ProgressView() }
                    Text(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)).font(.caption)
                } else { ProgressView("正在搜索") }
                Button("取消") { active?.cancel() }
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            if results.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "music.note.list").font(.largeTitle)
                    Text(searched ? "没有符合许可及格式要求的结果" : "输入关键词搜索可下载音乐")
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(results) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.headline).lineLimit(2)
                            Text(item.artist.isEmpty ? item.source.rawValue : item.artist).font(.subheadline).foregroundStyle(.secondary)
                            Text(item.fileExtension.uppercased() + " · " + item.license)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Link("查看来源及许可", destination: item.page).font(.caption)
                        }
                        Spacer(minLength: 4)
                        if completed.contains(item.id) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("已导入")
                        } else {
                            Button { selection = item } label: {
                                Image(systemName: "arrow.down.circle").font(.title2)
                            }.buttonStyle(.borderless).disabled(active != nil || player.importing)
                            .accessibilityLabel("下载 \(item.title)")
                        }
                    }
                    .padding(.vertical, 4)
                }.listStyle(.plain)
            }
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 520)
        #endif
        .confirmationDialog("确认按来源许可下载？", isPresented: Binding(
            get: { selection != nil }, set: { if !$0 { selection = nil } }),
            titleVisibility: .visible, presenting: selection) { item in
                Button("下载到本地曲库") { selection = nil; download(item) }
                Button("取消", role: .cancel) { selection = nil }
            } message: { item in
                Text(item.title + "\n" + item.license + "\n请遵守作者与平台的许可条件。")
            }
        .sheet(isPresented: $showMusicDL) { MusicDLSearchView(player: player) }
        .onDisappear { active?.cancel() }
    }

    private func search() {
        guard active == nil else { return }
        let q = query, s = source, key = clientID, quality = lossless
        results = []; message = ""; searched = false
        active = Task {
            defer { active = nil }
            do {
                let found = try await MusicCatalog.search(q, source: s, clientID: key, lossless: quality)
                try Task.checkCancellation()
                results = found
                searched = true
            } catch is CancellationError { message = "已取消搜索。" }
            catch { message = Task.isCancelled ? "已取消搜索。" : error.localizedDescription }
        }
    }

    private func download(_ item: MusicResult) {
        guard active == nil else { return }
        downloading = item; received = 0; expected = item.size; message = ""
        active = Task {
            defer { active = nil; downloading = nil }
            do {
                let file = try await MusicCatalog.download(item) { count, total in
                    await MainActor.run { received = count; expected = total }
                }
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                try Task.checkCancellation()
                let added = try await player.importCompletedFile(file, attribution: item.attribution)
                completed.insert(item.id)
                message = added ? "已下载并导入：\(item.title)" : "本地曲库已有相同音频，无需重复导入。"
            } catch is CancellationError { message = "已取消下载。" }
            catch { message = Task.isCancelled ? "已取消下载。" : error.localizedDescription }
        }
    }
}
