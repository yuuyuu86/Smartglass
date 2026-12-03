import CoreImage
import CoreML
import Foundation
import Vision

struct Detection: Identifiable, Equatable {
    let id = UUID()
    let label: String
    let confidence: Float
    /// 左上原点、0〜1の座標。
    let box: CGRect
    var name: String { Detection.names[label] ?? label }

    static let names: [String: String] = [
        "person": "人", "bicycle": "自転車", "car": "車", "motorcycle": "バイク", "airplane": "飛行機", "bus": "バス", "train": "電車",
        "truck": "トラック", "boat": "船", "traffic light": "信号機", "fire hydrant": "消火栓", "stop sign": "一時停止標識",
        "parking meter": "パーキングメーター", "bench": "ベンチ", "bird": "鳥", "cat": "猫", "dog": "犬", "horse": "馬", "sheep": "羊",
        "cow": "牛", "elephant": "象", "bear": "熊", "zebra": "シマウマ", "giraffe": "キリン", "backpack": "リュック", "umbrella": "傘",
        "handbag": "ハンドバッグ", "tie": "ネクタイ", "suitcase": "スーツケース", "frisbee": "フリスビー", "skis": "スキー板",
        "snowboard": "スノーボード", "sports ball": "ボール", "kite": "凧", "baseball bat": "バット", "baseball glove": "グローブ",
        "skateboard": "スケートボード", "surfboard": "サーフボード", "tennis racket": "テニスラケット", "bottle": "ボトル",
        "wine glass": "ワイングラス", "cup": "カップ", "fork": "フォーク", "knife": "ナイフ", "spoon": "スプーン", "bowl": "ボウル",
        "banana": "バナナ", "apple": "リンゴ", "sandwich": "サンドイッチ", "orange": "オレンジ", "broccoli": "ブロッコリー",
        "carrot": "ニンジン", "hot dog": "ホットドッグ", "pizza": "ピザ", "donut": "ドーナツ", "cake": "ケーキ", "chair": "椅子",
        "couch": "ソファ", "potted plant": "鉢植え", "bed": "ベッド", "dining table": "テーブル", "toilet": "トイレ", "tv": "テレビ",
        "laptop": "ノートパソコン", "mouse": "マウス", "remote": "リモコン", "keyboard": "キーボード", "cell phone": "スマートフォン",
        "microwave": "電子レンジ", "oven": "オーブン", "toaster": "トースター", "sink": "流し台", "refrigerator": "冷蔵庫", "book": "本",
        "clock": "時計", "vase": "花瓶", "scissors": "はさみ", "teddy bear": "ぬいぐるみ", "hair drier": "ドライヤー", "toothbrush": "歯ブラシ",
    ]
}

actor Detector {
    private var model: MLModel?
    private var loaded: URL?
    private var labels: [Int: String] = [:]
    private let context = CIContext()

    func detect(_ pixel: CVPixelBuffer, kind: DetectorKind, yolo: URL, minimum: Float) throws -> [Detection] {
        switch kind {
        case .vision: try vision(pixel, minimum: minimum)
        case .yolo: try yolo26(pixel, url: yolo, minimum: minimum)
        }
    }

    private func vision(_ pixel: CVPixelBuffer, minimum: Float) throws -> [Detection] {
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = true
        let animals = VNRecognizeAnimalsRequest()
        try VNImageRequestHandler(cvPixelBuffer: pixel).perform([humans, animals])
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }
        let people = (humans.results ?? []).map { Detection(label: "person", confidence: $0.confidence, box: flip($0.boundingBox)) }
        let pets = (animals.results ?? []).compactMap { o in
            o.labels.first.map { Detection(label: $0.identifier.lowercased(), confidence: $0.confidence, box: flip(o.boundingBox)) }
        }
        return (people + pets).filter { $0.confidence >= minimum }
    }

    private func yolo26(_ pixel: CVPixelBuffer, url: URL, minimum: Float) throws -> [Detection] {
        if loaded != url || model == nil {
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw AppError(title: "YOLO26nが導入されていません", advice: "設定 > 物体認識 で導入するか、macOS標準の認識を選んでください。", recovery: .openSettings)
            }
            let config = MLModelConfiguration()
            config.computeUnits = .all
            let m = try MLModel(contentsOf: url, configuration: config)
            let meta = m.modelDescription.metadata[.creatorDefinedKey] as? [String: String]
            labels = Self.parseLabels(meta?["names"] ?? "")
            model = m
            loaded = url
        }
        guard let model else { return [] }
        // 縦横比を保って 640x640 に収める。
        let width = CGFloat(CVPixelBufferGetWidth(pixel)), height = CGFloat(CVPixelBufferGetHeight(pixel))
        let scale = 640 / max(width, height)
        let dx = (640 - width * scale) / 2, dy = (640 - height * scale) / 2
        var input: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 640, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &input)
        guard let input else { return [] }
        let canvas = CGRect(x: 0, y: 0, width: 640, height: 640)
        let image = CIImage(cvPixelBuffer: pixel).transformed(by: .init(scaleX: scale, y: scale)).transformed(by: .init(translationX: dx, y: dy))
            .composited(over: CIImage(color: CIColor(red: 0.447, green: 0.447, blue: 0.447)).cropped(to: canvas))
        context.render(image, to: input, bounds: canvas, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))

        let result = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: input)]))
        guard let name = result.featureNames.first, let array = result.featureValue(for: name)?.multiArrayValue,
              array.shape.count == 3, array.shape[2] == 6 else {
            throw AppError(title: "YOLO26nの出力形式が想定と異なります", advice: "設定 > 物体認識 でモデルを削除し、再度導入してください。", recovery: .openSettings)
        }
        // 出力は [x1, y1, x2, y2, 確信度, クラス]。座標は 640 の画素単位。
        var found: [Detection] = []
        for i in 0..<array.shape[1].intValue {
            func value(_ j: Int) -> CGFloat { CGFloat(truncating: array[[0, i as NSNumber, j as NSNumber]]) }
            let confidence = Float(value(4))
            guard confidence >= minimum else { continue }
            let x1 = (value(0) - dx) / (width * scale), y1 = (value(1) - dy) / (height * scale)
            let x2 = (value(2) - dx) / (width * scale), y2 = (value(3) - dy) / (height * scale)
            let box = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !box.isNull, box.width > 0, box.height > 0 else { continue }
            found.append(Detection(label: labels[Int(value(5))] ?? "\(Int(value(5)))", confidence: confidence, box: box))
        }
        return found
    }

    static func parseLabels(_ text: String) -> [Int: String] {
        var out: [Int: String] = [:]
        for match in text.matches(of: /(\d+): ['"]([^'"]+)['"]/) { if let i = Int(match.1) { out[i] = String(match.2) } }
        return out
    }

    static func installPackage(zip: URL, to target: URL) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, temp.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let package = try FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "mlpackage" }) else {
            throw AppError(title: "モデルを展開できません", advice: "再度ダウンロードしてください。")
        }
        let compiled = try await MLModel.compileModel(at: package)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: compiled, to: target)
    }
}

/// 同じ対象を繰り返し通知しないための判定。
struct NotificationGate {
    private var last: [String: Date] = [:]

    mutating func select(_ labels: Set<String>, interval: TimeInterval, scope: NotifyScope, now: Date = Date()) -> [String] {
        let fresh = labels.filter { scope.includes($0) && now.timeIntervalSince(last[$0] ?? .distantPast) >= interval }.sorted()
        fresh.forEach { last[$0] = now }
        return fresh
    }
}
