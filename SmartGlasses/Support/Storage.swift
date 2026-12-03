import Foundation
import Observation

enum LibraryKind: String, CaseIterable, Identifiable {
    case photo, video, audio, transcript
    var id: String { rawValue }
    var label: String {
        switch self {
        case .photo: "写真"
        case .video: "動画"
        case .audio: "音声"
        case .transcript: "文字起こし"
        }
    }
    var ext: String {
        switch self {
        case .photo: "jpg"
        case .video: "mp4"
        case .audio: "m4a"
        case .transcript: "txt"
        }
    }
    var icon: String {
        switch self {
        case .photo: "photo"
        case .video: "video"
        case .audio: "waveform"
        case .transcript: "doc.text"
        }
    }
}

struct LibraryItem: Identifiable, Hashable {
    let url: URL
    let kind: LibraryKind
    let created: Date
    let size: Int
    var id: URL { url }
}

/// 保存先フォルダーの管理。種類ごとのサブフォルダーに保存する。
struct FileStore {
    let root: URL

    func folder(_ kind: LibraryKind) -> URL { root.appendingPathComponent(kind.label, isDirectory: true) }

    func newURL(_ kind: LibraryKind, date: Date = Date()) throws -> URL {
        let dir = folder(kind)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = f.string(from: date)
        var url = dir.appendingPathComponent("\(base).\(kind.ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n).\(kind.ext)")
            n += 1
        }
        return url
    }

    /// 空き容量(バイト)。取得できないときは nil。
    func freeSpace() -> Int64? {
        var url = root
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        return try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    static let minimumFree: Int64 = 500_000_000

    func requireSpace() throws {
        if let free = freeSpace(), free < Self.minimumFree {
            throw AppError(title: "保存容量が不足しています", advice: "空き容量が500MBを下回っています。不要なファイルを整理するか、設定で保存先を変更してください。", recovery: .openSettings)
        }
    }

    func checkWritable() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let probe = root.appendingPathComponent(".write-test-\(UUID().uuidString)")
        try Data("ok".utf8).write(to: probe)
        try FileManager.default.removeItem(at: probe)
    }

    func items() -> [LibraryItem] {
        let keys: [URLResourceKey] = [.creationDateKey, .fileSizeKey]
        return LibraryKind.allCases.flatMap { kind -> [LibraryItem] in
            let urls = (try? FileManager.default.contentsOfDirectory(at: folder(kind), includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
            return urls.filter { $0.pathExtension.lowercased() == kind.ext }.map {
                let v = try? $0.resourceValues(forKeys: Set(keys))
                return LibraryItem(url: $0, kind: kind, created: v?.creationDate ?? .distantPast, size: v?.fileSize ?? 0)
            }
        }.sorted { $0.created > $1.created }
    }
}

enum HistoryKind: String, Codable, CaseIterable, Identifiable {
    case textTranslation, conversation, ai, live
    var id: String { rawValue }
    var label: String {
        switch self {
        case .textTranslation: "文字翻訳"
        case .conversation: "会話翻訳"
        case .ai: "AIへの質問"
        case .live: "GPT-Live"
        }
    }
}

struct HistoryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: HistoryKind
    var date = Date()
    /// 原文または質問
    var input: String
    /// 翻訳文または回答
    var output: String
    var sourceLanguage: String?
    var targetLanguage: String?
    var provider: String
}

struct TranscriptRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var transcriptFile: String
    var sourceFile: String?
    var language: String
    var engine: String
}

/// 履歴と文字起こしの関連付けを Application Support に保存する。
@MainActor @Observable
final class HistoryStore {
    private struct Payload: Codable {
        var entries: [HistoryEntry] = []
        var transcripts: [TranscriptRecord] = []
    }

    private(set) var entries: [HistoryEntry] = []
    private(set) var transcripts: [TranscriptRecord] = []
    @ObservationIgnored var onError: ((Error) -> Void)?
    @ObservationIgnored private let file: URL

    static var supportFolder: URL {
        // 検証時に普段のデータと分けられるよう、環境変数で変更できる。
        let override = ProcessInfo.processInfo.environment["SMARTGLASSES_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let url = override ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SmartGlasses", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    init(file: URL? = nil) {
        self.file = file ?? Self.supportFolder.appendingPathComponent("history.json")
        guard let data = try? Data(contentsOf: self.file) else { return }
        if let payload = try? JSONDecoder().decode(Payload.self, from: data) {
            entries = payload.entries
            transcripts = payload.transcripts
        } else {
            // 読めないファイルは上書きせず、退避して残す。
            try? FileManager.default.moveItem(at: self.file, to: self.file.appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970))"))
        }
    }

    func add(_ entry: HistoryEntry) { entries.insert(entry, at: 0); save() }
    func add(_ record: TranscriptRecord) { transcripts.insert(record, at: 0); save() }
    func delete(_ ids: Set<UUID>) { entries.removeAll { ids.contains($0.id) }; save() }
    func record(for transcript: URL) -> TranscriptRecord? { transcripts.first { $0.transcriptFile == transcript.path } }

    private func save() {
        do { try JSONEncoder().encode(Payload(entries: entries, transcripts: transcripts)).write(to: file, options: .atomic) }
        catch { onError?(error) }
    }
}
