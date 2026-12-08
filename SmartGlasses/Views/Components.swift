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
    enum Style { case plain, tinted, prominent }
    let title: String
    let icon: String
    var active = false
    var style: Style?
    var tint: Color = .accentColor
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let style = self.style ?? (active ? .tinted : .plain)
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.body.weight(style == .plain ? .regular : .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 40)
                .padding(.horizontal, 10)
                .foregroundStyle(foreground(style))
                .background(background(style), in: .capsule)
                .overlay(Capsule().strokeBorder(border(style)))
                .contentShape(.capsule)
                .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func foreground(_ s: Style) -> Color { s == .prominent ? .white : s == .tinted ? tint : .primary }
    private func background(_ s: Style) -> Color {
        switch s {
        case .plain: Color(nsColor: .controlBackgroundColor)
        case .tinted: tint.opacity(0.14)
        case .prominent: tint
        }
    }
    private func border(_ s: Style) -> Color {
        switch s {
        case .plain: Color(nsColor: .separatorColor)
        case .tinted: tint.opacity(0.45)
        case .prominent: .clear
        }
    }
}

/// 押したときに少し沈む。
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.05 : 0)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// A案のマイクの丸ボタン。
struct CircleButton: View {
    let icon: String
    var active = false
    var tint: Color = .red
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(active ? .white : Color.primary)
                .frame(width: 44, height: 44)
                .background(active ? tint : Color(nsColor: .controlBackgroundColor), in: .circle)
                .overlay(Circle().strokeBorder(active ? .clear : Color(nsColor: .separatorColor)))
                .contentShape(.circle)
                .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// 補助の操作に使う小さなボタン。
struct ToolButton: View {
    let title: String
    let icon: String
    var active = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.callout)
                .lineLimit(1)
                .padding(.horizontal, 12).frame(height: 30)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .background(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05), in: .capsule)
                .overlay(Capsule().strokeBorder(active ? Color.accentColor.opacity(0.45) : .clear))
                .contentShape(.capsule)
                .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// 「英語 → 日本語」の形で翻訳言語を選ぶ。
struct LanguageMenu: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var settings = model.settings
        Menu {
            Picker("翻訳元", selection: $settings.data.sourceLanguage) { ForEach(AppLanguage.all) { Text($0.name).tag($0.id) } }
            Picker("翻訳先", selection: $settings.data.targetLanguage) { ForEach(AppLanguage.all) { Text($0.name).tag($0.id) } }
            Divider()
            Button("言語を入れ替える", systemImage: "arrow.left.arrow.right") {
                (settings.data.sourceLanguage, settings.data.targetLanguage) = (settings.data.targetLanguage, settings.data.sourceLanguage)
            }
        } label: {
            Text("\(AppLanguage.name(settings.data.sourceLanguage)) → \(AppLanguage.name(settings.data.targetLanguage))")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help("翻訳元と翻訳先の言語を選ぶ")
        .accessibilityLabel("翻訳言語")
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
            if settings.data.sourceLanguage == settings.data.targetLanguage {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("翻訳元と翻訳先が同じです")
            }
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
