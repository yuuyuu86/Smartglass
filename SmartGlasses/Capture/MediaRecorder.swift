import AVFoundation

/// 動画(音声つき)または音声のみをファイルに書き出す。
final class MediaRecorder: @unchecked Sendable {
    let url: URL
    let hasVideo: Bool
    var onFailure: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "recorder")
    private let writer: AVAssetWriter
    private var videoInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private let audioInput: AVAssetWriterInput?
    private var started = false
    private var finished = false
    private var failureReported = false
    private var lastVideo = CMTime.invalid
    private var lastAudio = CMTime.invalid

    /// videoSize が nil のときは音声のみ。
    init(url: URL, videoSize: CGSize?, includeAudio: Bool) throws {
        self.url = url
        hasVideo = videoSize != nil
        writer = try AVAssetWriter(outputURL: url, fileType: videoSize == nil ? .m4a : .mp4)
        if let size = videoSize {
            let width = Int(size.width) & ~1, height = Int(size.height) & ~1
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
                AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
            ])
            input.expectsMediaDataInRealTime = true
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
            writer.add(input)
            videoInput = input
            // 途中で強制終了しても、それまでの映像を読めるようにする。
            writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
        }
        if includeAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000,
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            audioInput = input
        } else {
            audioInput = nil
        }
        guard writer.startWriting() else { throw writer.error ?? AppError(title: "記録を開始できません", advice: "保存先を確認してください。") }
    }

    func append(pixel: CVPixelBuffer, time: CMTime) {
        queue.async { [self] in
            guard !finished, let videoInput, let adaptor, check() else { return }
            if !started { writer.startSession(atSourceTime: time); started = true }
            // Wi-Fi映像はまとめて届くことがある。時刻がほぼ同じフレームは書き込みエラーになるため間引く。
            guard videoInput.isReadyForMoreMediaData, !lastVideo.isValid || (time - lastVideo).seconds >= 0.008 else { return }
            if adaptor.append(pixel, withPresentationTime: time) { lastVideo = time } else { _ = check() }
        }
    }

    func append(audio sample: CMSampleBuffer) {
        queue.async { [self] in
            guard !finished, let audioInput, check() else { return }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            if !started {
                if hasVideo { return } // 映像の先頭に合わせる
                writer.startSession(atSourceTime: time)
                started = true
            }
            guard audioInput.isReadyForMoreMediaData, !lastAudio.isValid || time > lastAudio else { return }
            if audioInput.append(sample) { lastAudio = time } else { _ = check() }
        }
    }

    private func check() -> Bool {
        if writer.status == .writing { return true }
        if writer.status == .failed, !failureReported {
            failureReported = true
            onFailure?(writer.error ?? AppError(title: "記録に失敗しました", advice: "保存先と空き容量を確認してください。"))
        }
        return false
    }

    func finish() async throws -> URL {
        let captured = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            queue.async { [self] in
                finished = true
                let usable = started && (lastVideo.isValid || (!hasVideo && lastAudio.isValid)) && writer.status == .writing
                if usable {
                    videoInput?.markAsFinished()
                    audioInput?.markAsFinished()
                }
                c.resume(returning: usable)
            }
        }
        guard captured else {
            let error = writer.error
            if writer.status == .writing { writer.cancelWriting() }
            if let error { throw error }
            throw AppError(title: "記録できる映像・音声がありませんでした",
                           advice: "カメラまたはマイクから信号が届いていません。接続テストで入力を確認してください。")
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? AppError(title: "保存に失敗しました", advice: "保存先と空き容量を確認してください。") }
        return url
    }
}
