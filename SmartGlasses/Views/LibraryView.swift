import AVFoundation
import ImageIO
import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var items: [LibraryItem] = []
    @State private var filter: LibraryKind?
    @State private var deleting: LibraryItem?

    var body: some View {
        let shown = items.filter { filter == nil || $0.kind == filter }
        Group {
            if shown.isEmpty {
                ContentUnavailableView(filter == nil ? "保存したデータはありません" : "\(filter!.label)はありません", systemImage: filter?.icon ?? "photo.on.rectangle",
                                       description: Text("カメラ画面で撮影・録画・録音すると、ここに表示されます。"))
            } else {
                List(shown) { item in
                    HStack(spacing: 12) {
                        Thumbnail(item: item)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.url.lastPathComponent)
                            Text("\(item.kind.label) ・ \(item.created.formatted(date: .abbreviated, time: .standard)) ・ \(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))")
                                .font(.caption).foregroundStyle(.secondary)
                            if let source = model.history.record(for: item.url)?.sourceFile {
                                Text("元の音声: " + URL(fileURLWithPath: source).lastPathComponent).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(item.kind == .audio || item.kind == .video ? "再生" : "開く") { if !NSWorkspace.shared.open(item.url) { model.show(AppError(title: "ファイルを開けません", advice: "ファイルが移動または削除されていないか確認してください。")) } }
                        Menu {
                            switch item.kind {
                            case .photo: Button("写っている文字を翻訳") { model.translateText(in: item.url) }
                            case .audio, .video: Button("文字起こし") { model.section = .transcribe; model.transcribeFile(item.url) }
                            case .transcript: Button("文字起こし画面で開く") { model.openTranscript(item.url) }
                            }
                            Button("Finderで表示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                            Divider()
                            Button("ゴミ箱に入れる…", role: .destructive) { deleting = item }
                        } label: { Image(systemName: "ellipsis") }
                        .menuIndicator(.hidden).fixedSize().accessibilityLabel("\(item.url.lastPathComponent)の操作")
                    }
                    .padding(.vertical, 4)
                    .contextMenu { Button("Finderで表示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .navigationTitle("ライブラリ")
        .navigationSubtitle(filter == nil ? "\(items.count)件" : "\(shown.count)件 / \(items.count)件")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("種類", selection: $filter) {
                    Text("すべて").tag(LibraryKind?.none)
                    ForEach(LibraryKind.allCases) { Text($0.label).tag(Optional($0)) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Finderで開く", systemImage: "folder") {
                    let root = model.store.root
                    do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); NSWorkspace.shared.open(root) }
                    catch { model.show(error, "保存先を開けません") }
                }
                .help("保存先: " + model.settings.data.saveFolder)
            }
        }
        .onAppear(perform: reload)
        .onChange(of: model.notice) { reload() }
        .confirmationDialog("「\(deleting?.url.lastPathComponent ?? "")」をゴミ箱に入れますか?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button("ゴミ箱に入れる", role: .destructive) {
                do { try FileManager.default.trashItem(at: item.url, resultingItemURL: nil) } catch { model.show(error, "ゴミ箱に入れられません") }
                reload()
            }
        } message: { _ in Text("ゴミ箱から元に戻せます。") }
    }

    private func reload() { items = model.store.items() }
}

private struct Thumbnail: View {
    let item: LibraryItem
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.quaternary)
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } else { Image(systemName: item.kind.icon).foregroundStyle(.secondary) }
            if item.kind == .video, image != nil {
                Image(systemName: "play.fill").font(.caption).foregroundStyle(.white).padding(5).background(.black.opacity(0.55), in: .circle)
            }
        }
        .frame(width: 72, height: 46).clipShape(.rect(cornerRadius: 6))
        .task(id: item.url) {
            let url = item.url
            switch item.kind {
            case .photo:
                image = await Task.detached {
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160] as CFDictionary)
                }.value
            case .video:
                // 動画は先頭付近の1コマを縮小して表示する。
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 160, height: 160)
                image = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
            default: break
            }
        }
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filter: HistoryKind?
    @State private var selection: Set<UUID> = []
    @State private var confirming = false

    private var shown: [HistoryEntry] {
        model.history.entries.filter {
            (filter == nil || $0.kind == filter) && (query.isEmpty || $0.input.localizedCaseInsensitiveContains(query) || $0.output.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        Group {
            if shown.isEmpty {
                if query.isEmpty && filter == nil {
                    ContentUnavailableView("履歴はありません", systemImage: "clock", description: Text("文字翻訳・会話翻訳・AIへの質問の結果が、ここに残ります。"))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                List(shown, selection: $selection) { e in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(e.kind.label).font(.callout.weight(.semibold))
                            if let s = e.sourceLanguage, let t = e.targetLanguage { Text("\(AppLanguage.name(s)) → \(AppLanguage.name(t))").font(.caption) }
                            Spacer()
                            Text("\(e.provider) ・ \(e.date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(e.input).foregroundStyle(.secondary).textSelection(.enabled)
                        Text(e.output).textSelection(.enabled)
                        HStack(spacing: 14) {
                            Button("原文をコピー") { model.copy(e.input) }
                            Button("結果をコピー") { model.copy(e.output) }
                            SpeakButton(text: e.output, language: e.targetLanguage)
                        }
                        .buttonStyle(.borderless).font(.callout)
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .navigationTitle("履歴")
        .navigationSubtitle("\(model.history.entries.count)件")
        .searchable(text: $query, placement: .toolbar, prompt: "原文・結果を検索")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Picker("種類", selection: $filter) {
                    Text("すべての種類").tag(HistoryKind?.none)
                    ForEach(HistoryKind.allCases) { Text($0.label).tag(Optional($0)) }
                }
                .fixedSize()
            }
            ToolbarItem(placement: .primaryAction) {
                Button("削除", systemImage: "trash", role: .destructive) { confirming = true }
                    .disabled(selection.isEmpty)
                    .help(selection.isEmpty ? "削除する履歴を選んでください" : "選択した\(selection.count)件を削除")
            }
        }
        .confirmationDialog("\(selection.count)件の履歴を削除しますか?", isPresented: $confirming) {
            Button("削除", role: .destructive) { model.history.delete(selection); selection = [] }
        } message: { Text("この操作は取り消せません。写真や録音のファイルは削除されません。") }
        .onChange(of: query) { selection = [] }
        .onChange(of: filter) { selection = [] }
    }
}
