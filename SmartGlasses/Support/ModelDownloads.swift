import CryptoKit
import Foundation
import Observation

struct DownloadableModel: Identifiable, Hashable {
    let id: String
    let name: String
    let size: Int64
    let sha256: String
    let url: URL
    let note: String

    static let whisper: [DownloadableModel] = [
        make("ggml-tiny-q5_1.bin", "Tiny", 32_152_673, "818710568da3ca15689e31a743197b520007872ff9576237bda97bd1b469c3d7", "最速・精度は低め"),
        make("ggml-base-q5_1.bin", "Base", 59_707_625, "422f1ae452ade6f30a004d7e5c6a43195e4433bc370bf23fac9cc591f01a8898", "軽量"),
        make("ggml-small-q5_1.bin", "Small", 190_085_487, "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb", "速度と精度のバランス"),
        make("ggml-large-v3-turbo-q5_0.bin", "Large v3 Turbo", 574_041_195, "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2", "高精度"),
    ]

    /// AGPL-3.0 のためアプリには同梱せず、利用者が条件を確認して取得する。
    static let yolo = DownloadableModel(
        id: "yolo26n.mlpackage.zip", name: "YOLO26n", size: 2_330_762,
        sha256: "4d77f5470e3816e6e56fb679bf88b7d24a2d1453951be216b348eec042b86af6",
        url: URL(string: "https://github.com/ultralytics/yolo-ios-app/releases/download/v8.3.0/yolo26n.mlpackage.zip")!,
        note: "Ultralytics・AGPL-3.0")

    private static func make(_ id: String, _ name: String, _ size: Int64, _ sha: String, _ note: String) -> DownloadableModel {
        .init(id: id, name: name, size: size, sha256: sha, url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(id)")!, note: note)
    }
}

@MainActor @Observable
final class ModelDownloads {
    private(set) var progress: [String: Double] = [:]
    private(set) var installed: Set<String> = []
    @ObservationIgnored private var tasks: [String: Task<Void, Error>] = [:]
    @ObservationIgnored let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? HistoryStore.supportFolder.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        refresh()
    }

    func refresh() { installed = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }
    func url(_ id: String) -> URL { folder.appendingPathComponent(id) }
    var yoloURL: URL { url("yolo26n.mlmodelc") }
    var hasYOLO: Bool { installed.contains("yolo26n.mlmodelc") }

    func delete(_ id: String) throws { try FileManager.default.removeItem(at: url(id)); refresh() }
    func cancel(_ id: String) { tasks[id]?.cancel() }

    /// ダウンロードし、SHA-256が一致したものだけを配置する。
    func download(_ model: DownloadableModel) async throws {
        guard tasks[model.id] == nil else { return }
        if let free = FileStore(root: folder).freeSpace(), free < model.size * 2 + 200_000_000 {
            throw AppError(title: "保存容量が不足しています", advice: "\(model.name) の導入には約\(ByteCountFormatter.string(fromByteCount: model.size * 2, countStyle: .file))の空きが必要です。")
        }
        progress[model.id] = 0
        let task = Task { [folder] in
            let observer = DownloadObserver { value in Task { @MainActor in if self.progress[model.id] != nil { self.progress[model.id] = value } } }
            let (temp, response) = try await URLSession.shared.download(from: model.url, delegate: observer)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw AppError(title: "ダウンロードできません", advice: "配布元が応答しませんでした。時間をおいて再度お試しください。")
            }
            let digest = try await Task.detached { try Self.sha256(temp) }.value
            guard digest == model.sha256 else {
                throw AppError(title: "ダウンロードしたファイルを確認できません", advice: "内容が配布元の情報と一致しないため破棄しました。再度お試しください。")
            }
            try await Self.install(temp, model: model, folder: folder)
        }
        tasks[model.id] = task
        defer { tasks[model.id] = nil; progress[model.id] = nil; refresh() }
        try await task.value
    }

    nonisolated static func install(_ file: URL, model: DownloadableModel, folder: URL) async throws {
        if model.id.hasSuffix(".zip") {
            try await Detector.installPackage(zip: file, to: folder.appendingPathComponent("yolo26n.mlmodelc"))
        } else {
            let target = folder.appendingPathComponent(model.id)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: file, to: target)
        }
    }

    nonisolated static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private final class DownloadObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        observation = task.progress.observe(\.fractionCompleted) { p, _ in report(p.fractionCompleted) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
