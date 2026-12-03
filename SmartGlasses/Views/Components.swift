import AVFoundation
import SwiftUI

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
    }
}

struct Pill: View {
    let text: String
    var icon: String?
    var color: Color = .secondary
    var body: some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon) }
            Text(text)
        }
        .font(.callout)
        .foregroundStyle(color)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(color.opacity(0.13), in: .capsule)
        .fixedSize()
    }
}

/// 外部サービス・実機の接続確認状況。成功するまでは「未検証」と表示する。
struct VerifiedTag: View {
    let key: String
    var body: some View {
        if let date = Verification.date(key) {
            Pill(text: "接続確認 " + date.formatted(date: .numeric, time: .omitted), icon: "checkmark", color: .green)
        } else {
            Pill(text: "未検証", icon: "questionmark", color: .orange)
        }
    }
}

struct ActionButton: View {
    let title: String
    let icon: String
    var active = false
    var tint: Color = .accentColor
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9).padding(.horizontal, 8)
                .foregroundStyle(active ? tint : .primary)
                .background(active ? tint.opacity(0.14) : Color(nsColor: .controlBackgroundColor), in: .capsule)
                .overlay(Capsule().strokeBorder(active ? tint.opacity(0.5) : Color(nsColor: .separatorColor)))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title.bold())
                if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing
        }
    }
}

struct LevelMeter: View {
    let level: Float
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(level > 0.9 ? .red : .green).frame(width: g.size.width * CGFloat(level))
            }
        }
        .frame(height: 6)
        .animation(.linear(duration: 0.08), value: level)
        .accessibilityLabel("入力レベル")
        .accessibilityValue("\(Int(level * 100))%")
    }
}

struct ElapsedTime: View {
    let start: Date
    var body: some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            let s = max(0, Int(context.date.timeIntervalSince(start)))
            Text(String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)).monospacedDigit()
        }
    }
}

struct LanguagePicker: View {
    let label: String
    @Binding var selection: String
    var body: some View {
        Picker(label, selection: $selection) { ForEach(AppLanguage.all) { Text($0.name).tag($0.id) } }
    }
}

struct LanguageBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var settings = model.settings
        HStack(spacing: 8) {
            LanguagePicker(label: "翻訳元", selection: $settings.data.sourceLanguage)
            Button {
                (settings.data.sourceLanguage, settings.data.targetLanguage) = (settings.data.targetLanguage, settings.data.sourceLanguage)
            } label: { Image(systemName: "arrow.left.arrow.right") }
            .buttonStyle(.borderless).help("言語を入れ替える").accessibilityLabel("言語を入れ替える")
            LanguagePicker(label: "翻訳先", selection: $settings.data.targetLanguage)
        }
        .labelsHidden()
        .fixedSize()
    }
}

struct VideoSurface: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    final class Host: NSView {
        var video: CALayer? { didSet { if let video { layer?.addSublayer(video) } } }
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video?.frame = bounds
            CATransaction.commit()
        }
    }
    func makeNSView(context: Context) -> Host { let v = Host(frame: .zero); v.video = layer; return v }
    func updateNSView(_ view: Host, context: Context) {}
}

struct DetectionOverlay: View {
    let detections: [Detection]
    let frame: CGSize
    var body: some View {
        GeometryReader { g in
            let scale = min(g.size.width / frame.width, g.size.height / frame.height)
            let w = frame.width * scale, h = frame.height * scale
            let x = (g.size.width - w) / 2, y = (g.size.height - h) / 2
            ForEach(detections) { d in
                RoundedRectangle(cornerRadius: 4).strokeBorder(.yellow, lineWidth: 2)
                    .overlay(alignment: .topLeading) {
                        Text("\(d.name) \(Int(d.confidence * 100))%").font(.caption.bold()).foregroundStyle(.black)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(.yellow, in: .rect(cornerRadius: 3)).fixedSize()
                    }
                    .frame(width: d.box.width * w, height: d.box.height * h)
                    .offset(x: x + d.box.minX * w, y: y + d.box.minY * h)
            }
        }
        .allowsHitTesting(false)
    }
}
