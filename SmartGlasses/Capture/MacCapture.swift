import AVFoundation
import Observation

struct DeviceInfo: Identifiable, Hashable { let id: String; let name: String }

/// Macに接続されたカメラとマイク。
@MainActor @Observable
final class MacCapture {
    private(set) var cameras: [DeviceInfo] = []
    private(set) var microphones: [DeviceInfo] = []
    private(set) var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    private(set) var microphoneAccess = AVCaptureDevice.authorizationStatus(for: .audio)
    private(set) var activeCamera: DeviceInfo?
    private(set) var activeMicrophone: DeviceInfo?

    @ObservationIgnored var onDeviceLost: ((_ isVideo: Bool, _ name: String) -> Void)?
    @ObservationIgnored var onDevicesChanged: (() -> Void)?
    @ObservationIgnored private let video: CaptureWorker
    @ObservationIgnored private let audio: CaptureWorker
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(hub: MediaHub) {
        video = CaptureWorker(hub: hub, media: .video)
        audio = CaptureWorker(hub: hub, media: .audio)
        refresh()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(); self?.onDevicesChanged?() }
        })
        observers.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.object as? AVCaptureDevice)?.uniqueID
            MainActor.assumeIsolated { self?.disconnected(id) }
        })
    }

    private func disconnected(_ id: String?) {
        refresh()
        if let camera = activeCamera, camera.id == id { stopCamera(); onDeviceLost?(true, camera.name) }
        if let mic = activeMicrophone, mic.id == id { stopMicrophone(); onDeviceLost?(false, mic.name) }
        onDevicesChanged?()
    }

    func refresh() {
        func list(_ types: [AVCaptureDevice.DeviceType], _ media: AVMediaType) -> [DeviceInfo] {
            AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: media, position: .unspecified).devices
                .map { DeviceInfo(id: $0.uniqueID, name: $0.localizedName) }
        }
        cameras = list([.builtInWideAngleCamera, .external, .continuityCamera], .video)
        // macOSが内部で作る一時的なデバイスは、選ばせない。
        microphones = list([.microphone, .external], .audio).filter { !$0.id.hasPrefix("CADefaultDeviceAggregate") }
        cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
        microphoneAccess = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    func startCamera(id: String) async throws {
        if cameraAccess == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .video) }
        refresh()
        guard cameraAccess == .authorized else {
            throw AppError(title: "カメラの使用が許可されていません", advice: "システム設定 > プライバシーとセキュリティ > カメラ で Smart Glasses をオンにしてください。", recovery: .cameraPrivacy)
        }
        guard let device = AVCaptureDevice(uniqueID: id) ?? AVCaptureDevice.default(for: .video) else {
            throw AppError(title: "カメラが見つかりません", advice: "カメラを接続するか、設定で別のカメラを選んでください。", recovery: .openSettings)
        }
        try await video.start(device)
        activeCamera = DeviceInfo(id: device.uniqueID, name: device.localizedName)
    }

    func stopCamera() { video.stop(); activeCamera = nil }

    func startMicrophone(id: String) async throws {
        if microphoneAccess == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        refresh()
        guard microphoneAccess == .authorized else {
            throw AppError(title: "マイクの使用が許可されていません", advice: "システム設定 > プライバシーとセキュリティ > マイク で Smart Glasses をオンにしてください。", recovery: .microphonePrivacy)
        }
        guard let device = AVCaptureDevice(uniqueID: id) ?? AVCaptureDevice.default(for: .audio) else {
            throw AppError(title: "マイクが見つかりません", advice: "マイクを接続するか、設定で別のマイクを選んでください。", recovery: .openSettings)
        }
        if activeMicrophone?.id == device.uniqueID { return }
        try await audio.start(device)
        activeMicrophone = DeviceInfo(id: device.uniqueID, name: device.localizedName)
    }

    func stopMicrophone() { audio.stop(); activeMicrophone = nil }
}

private final class CaptureWorker: NSObject, @unchecked Sendable,
    AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let hub: MediaHub
    private let media: AVMediaType
    private let session = AVCaptureSession()
    private let control: DispatchQueue
    private let samples: DispatchQueue

    init(hub: MediaHub, media: AVMediaType) {
        self.hub = hub
        self.media = media
        control = DispatchQueue(label: "capture.control.\(media.rawValue)")
        samples = DispatchQueue(label: "capture.samples.\(media.rawValue)", qos: .userInteractive)
        super.init()
    }

    func start(_ device: AVCaptureDevice) async throws {
        let id = device.uniqueID
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            control.async { [self] in
                do {
                    guard let device = AVCaptureDevice(uniqueID: id) else {
                        throw AppError(title: "デバイスが見つかりません", advice: "接続を確認してください。")
                    }
                    try configure(device)
                    if !session.isRunning { session.startRunning() }
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }

    private func configure(_ device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach(session.removeInput)
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch {
            throw AppError(title: "\(device.localizedName) を開けません", advice: "ほかのアプリが使用していないか確認してください。(\(error.localizedDescription))")
        }
        guard session.canAddInput(input) else {
            throw AppError(title: "\(device.localizedName) を使用できません", advice: "別の入力を選んでください。")
        }
        session.addInput(input)
        guard session.outputs.isEmpty else { return }
        if media == .video {
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: samples)
            session.addOutput(output)
        } else {
            let output = AVCaptureAudioDataOutput()
            output.audioSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ]
            output.setSampleBufferDelegate(self, queue: samples)
            session.addOutput(output)
        }
    }

    func stop() { control.async { [session] in if session.isRunning { session.stopRunning() } } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        // カメラとマイクは別セッションなので、時刻をホスト時計にそろえて同期させる。
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let host = CMClockGetHostTimeClock()
        let time = session.synchronizationClock.map { CMSyncConvertTime(pts, from: $0, to: host) } ?? pts
        if media == .video {
            if let pixel = CMSampleBufferGetImageBuffer(sample) { hub.video(pixel, time: time) }
        } else {
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: time, decodeTimeStamp: .invalid)
            var copy: CMSampleBuffer?
            CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy)
            hub.audio(copy ?? sample)
        }
    }
}
