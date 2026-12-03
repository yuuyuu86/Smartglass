import AVFoundation
import Accelerate
import CoreImage

/// どの映像・音声入力でも同じ経路に流す。表示・録画・認識・文字起こしはここから受け取る。
/// 複数のスレッドから呼ばれるため、状態はロックで守る。
final class MediaHub: @unchecked Sendable {
    private let lock = NSLock()
    private var _latest: CVPixelBuffer?
    private var _lastFrameAt: Date?
    private var _recorder: MediaRecorder?
    private var _onFrame: ((CVPixelBuffer) -> Void)?
    private var _onAudio: (([Float]) -> Void)?
    private let resampler = Resampler()
    let displayLayer = AVSampleBufferDisplayLayer()

    init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
    }

    private func sync<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    var latest: CVPixelBuffer? { sync { _latest } }
    var lastFrameAt: Date? { sync { _lastFrameAt } }
    var recorder: MediaRecorder? {
        get { sync { _recorder } }
        set { sync { _recorder = newValue } }
    }
    var onFrame: ((CVPixelBuffer) -> Void)? {
        get { sync { _onFrame } }
        set { sync { _onFrame = newValue } }
    }
    /// 16kHz・モノラルに変換した音声。
    var onAudio: (([Float]) -> Void)? {
        get { sync { _onAudio } }
        set { sync { _onAudio = newValue } }
    }

    func video(_ pixel: CVPixelBuffer, time: CMTime) {
        let (recorder, onFrame) = sync { () -> (MediaRecorder?, ((CVPixelBuffer) -> Void)?) in
            _latest = pixel
            _lastFrameAt = Date()
            return (_recorder, _onFrame)
        }
        recorder?.append(pixel: pixel, time: time)
        onFrame?(pixel)
        if let sample = Self.sampleBuffer(pixel, time: time) {
            let renderer = displayLayer.sampleBufferRenderer
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
            if renderer.isReadyForMoreMediaData { renderer.enqueue(sample) }
        }
    }

    func audio(_ sample: CMSampleBuffer) {
        let (recorder, onAudio) = sync { (_recorder, _onAudio) }
        recorder?.append(audio: sample)
        if let onAudio, let floats = resampler.convert(sample), !floats.isEmpty { onAudio(floats) }
    }

    func clearVideo() {
        sync { _latest = nil; _lastFrameAt = nil }
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    private static func sampleBuffer(_ pixel: CVPixelBuffer, time: CMTime) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel, formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        if let sample, let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            list.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}

/// 任意のPCMを16kHz・モノラル・Floatに変換する。呼び出しは音声キューからのみ。
final class Resampler {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?

    func convert(_ sample: CMSampleBuffer) -> [Float]? {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let count = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
        buffer.frameLength = count
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList) == noErr else { return nil }
        return convert(buffer)
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: Self.format) }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return nil }
        var used = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if used { status.pointee = .noDataNow; return nil }
            used = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.floatChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }
}

enum AudioLevel {
    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var v: Float = 0
        vDSP_rmsqv(samples, 1, &v, vDSP_Length(samples.count))
        return v
    }
    /// 表示用に -60dB〜0dB を 0〜1 にする。
    static func meter(_ rms: Float) -> Float { max(0, min(1, (20 * log10(max(rms, 1e-6)) + 60) / 60)) }
}

enum ImageTools {
    private static let context = CIContext()

    static func cgImage(_ pixel: CVPixelBuffer) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixel)
        return context.createCGImage(image, from: image.extent)
    }

    static func jpeg(_ image: CGImage, maxSide: CGFloat? = nil, quality: Double = 0.9) -> Data? {
        var ci = CIImage(cgImage: image)
        let side = max(ci.extent.width, ci.extent.height)
        if let maxSide, side > maxSide { ci = ci.transformed(by: .init(scaleX: maxSide / side, y: maxSide / side)) }
        return context.jpegRepresentation(of: ci, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          options: [.init(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
    }
}
