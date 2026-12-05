import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
public struct LocalWindow: View {
    @StateObject private var player = LocalPlayer.shared
    @State private var query = ""
    @State private var favorites = false
    @State private var picker = false
    @State private var importTypes: [UTType] = [.audio, .mpeg4Movie]
    @State private var showLyrics = false
    @State private var showMusicDownload = false
    @State private var attribution: LocalImportMetadata?
    @State private var pendingRemoval: LocalTrack?
    @State private var draggingSeek = false
    @State private var seekValue = 0.0

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("Coda").font(.title2.bold())
                    Text("LOCAL").font(.caption2.bold()).foregroundStyle(.secondary)
                    Spacer()
                    if player.importing { ProgressView().controlSize(.small) }
                    Button { showMusicDownload = true } label: {
                        Label("音乐下载", systemImage: "arrow.down.circle")
                    }
                    .accessibilityIdentifier("musicDownload")
                    Menu {
                        Button { importTypes = [.audio, .mpeg4Movie]; picker = true } label: { Label("导入音乐文件", systemImage: "music.note") }
                        Button { importTypes = [.folder]; picker = true } label: { Label("导入文件夹", systemImage: "folder") }
                    } label: {
                        Label("导入", systemImage: "plus")
                    }
                    .disabled(player.importing)
                    .accessibilityIdentifier("localImport")
                }
                .padding()
                Picker("曲库", selection: $favorites) {
                    Text("全部音乐").tag(false)
                    Text("喜欢").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索本地歌曲、歌手、专辑", text: $query)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("localSearch")
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) }
                }
                .padding(10)
                .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                .padding()
                libraryContent
                Divider()
                playbackBar
            }
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 400)
            #endif
            .fileImporter(isPresented: $picker, allowedContentTypes: importTypes, allowsMultipleSelection: true) { result in
                handleImport(result)
            }
            .sheet(isPresented: $showLyrics) { nowPlaying }
            .sheet(isPresented: $showMusicDownload) { MusicDownloadView(player: player) }
            .sheet(isPresented: Binding(get: { attribution != nil }, set: { if !$0 { attribution = nil } })) {
                if let info = attribution {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("音乐来源与许可").font(.title2.bold())
                        Text(info.title).font(.headline)
                        Text(info.artist)
                        Text(info.source)
                        Text(info.license).textSelection(.enabled)
                        Text(info.sourcePage).font(.caption).textSelection(.enabled)
                        Button("完成") { attribution = nil }
                    }.padding(24)
                }
            }
            .alert("提示", isPresented: Binding(get: { player.error != nil }, set: { if !$0 { player.error = nil } })) {
                Button("确定") { player.error = nil }
            } message: { Text(player.error ?? "") }
            .confirmationDialog("从本地曲库移除？原始文件不会被删除。", isPresented: Binding(
                get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), titleVisibility: .visible) {
                Button("移除", role: .destructive) { if let track = pendingRemoval { player.remove(track) }; pendingRemoval = nil }
                Button("取消", role: .cancel) { pendingRemoval = nil }
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls): player.importFiles(urls)
        case .failure(let error): player.error = error.localizedDescription
        }
    }

    private var libraryContent: some View {
        let songs = player.matching(query, favorites: favorites)
        return Group {
            if songs.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "music.note.list").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text(query.isEmpty ? (favorites ? "还没有喜欢的音乐" : "本地曲库为空") : "没有匹配的音乐").font(.headline)
                    if !favorites && query.isEmpty {
                        Text("导入设备上的音乐文件或文件夹，离线收听。").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("导入音乐") { importTypes = [.audio, .mpeg4Movie]; picker = true }.buttonStyle(.borderedProminent).disabled(player.importing)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(songs) { track in
                        HStack(spacing: 12) {
                            Button { player.play(track, in: songs) } label: {
                                HStack {
                                    Image(systemName: player.current?.id == track.id ? "speaker.wave.2.fill" : "music.note")
                                        .foregroundStyle(player.current?.id == track.id ? Color.accentColor : Color.secondary)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(track.title).lineLimit(1)
                                        Text(track.subtitle.isEmpty ? track.filename : track.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Text(time(track.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button { player.toggleFavorite(track) } label: {
                                Image(systemName: track.favorite ? "heart.fill" : "heart")
                                    .foregroundStyle(track.favorite ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(track.favorite ? "取消喜欢" : "喜欢")
                        }
                        .contextMenu {
                            Button("播放") { player.play(track, in: songs) }
                            if let info = track.attribution { Button("查看来源与许可") { attribution = info } }
                            Button("移除", role: .destructive) { pendingRemoval = track }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func artwork(size: CGFloat) -> some View {
        Group {
            #if os(macOS)
            if let data = player.artwork, let image = NSImage(data: data) { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "music.note").font(.system(size: size * 0.36)).foregroundStyle(.secondary) }
            #else
            if let data = player.artwork, let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: "music.note").font(.system(size: size * 0.36)).foregroundStyle(.secondary) }
            #endif
        }
        .frame(width: size, height: size)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var playbackBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button { showLyrics = true } label: { artwork(size: 48) }.buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.current?.title ?? "未在播放").font(.headline).lineLimit(1)
                    Text(player.current?.artist ?? "本地音乐").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { showLyrics = true } label: { Image(systemName: "quote.bubble") }
                    .buttonStyle(.plain).accessibilityLabel("播放详情与歌词")
            }
            HStack {
                Text(time(draggingSeek ? seekValue : player.elapsed))
                Slider(value: Binding(get: { draggingSeek ? seekValue : player.elapsed },
                    set: { seekValue = $0; if !draggingSeek { player.seek($0) } }),
                    in: 0...max(1, player.duration), onEditingChanged: { editing in
                        if editing { seekValue = player.elapsed; draggingSeek = true }
                        else { draggingSeek = false; player.seek(seekValue) }
                    })
                    .disabled(player.current == nil)
                Text(time(player.duration))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 24) {
                Button { player.shuffled.toggle() } label: {
                    Image(systemName: "shuffle").foregroundStyle(player.shuffled ? Color.accentColor : Color.secondary)
                }.accessibilityLabel("随机播放")
                Button { player.previous() } label: { Image(systemName: "backward.fill") }.accessibilityLabel("上一首")
                Button { player.toggle() } label: {
                    Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 38))
                }.accessibilityLabel(player.playing ? "暂停" : "播放").disabled(player.tracks.isEmpty)
                Button { player.next() } label: { Image(systemName: "forward.fill") }.accessibilityLabel("下一首")
                Button { player.cycleRepeat() } label: {
                    Image(systemName: player.repeatMode.icon)
                        .foregroundStyle(player.repeatMode == .off ? Color.secondary : Color.accentColor)
                }.accessibilityLabel(player.repeatMode.rawValue)
            }.buttonStyle(.plain)
            #if os(macOS)
            HStack { Image(systemName: "speaker.wave.1"); Slider(value: $player.volume, in: 0...1).frame(maxWidth: 160); Image(systemName: "speaker.wave.3") }
                .foregroundStyle(.secondary)
            #endif
        }
        .padding()
        .background(.regularMaterial)
    }

    private var nowPlaying: some View {
        VStack(spacing: 12) {
            HStack {
                Text("正在播放").font(.headline)
                Spacer()
                Button("完成") { showLyrics = false }
            }
            artwork(size: 150)
            Text(player.current?.title ?? "未在播放").font(.title2.bold())
            Text(player.current?.subtitle ?? "").foregroundStyle(.secondary)
            if player.lyrics.isEmpty {
                Spacer()
                Text("没有本地歌词。导入时可将同名 .lrc 放在歌曲旁边。").foregroundStyle(.secondary).multilineTextAlignment(.center)
                Spacer()
            } else {
                let active = player.lyrics.last(where: { $0.time <= player.elapsed })?.id
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(player.lyrics) { line in
                                Button { player.seek(line.time) } label: {
                                    Text(line.text).font(.headline).foregroundStyle(line.id == active ? Color.primary : Color.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain).id(line.id)
                            }
                        }.padding()
                    }.onChange(of: active) { id in
                        if let id { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) } }
                    }
                }
            }
            playbackBar
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }

    private func time(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

#if os(macOS)
@MainActor
public struct CodaApp: App {
    public init() {}
    public var body: some Scene {
        Window("Coda Local", id: "main") { LocalWindow() }
            .defaultSize(width: 760, height: 620)
    }
}
#endif
