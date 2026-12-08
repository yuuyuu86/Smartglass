import AVFoundation
import CoreAudio

enum AudioOutputDevices {
    /// 画面録画ソフトなどの仮想デバイスかどうか。音が実際には鳴らないことがある。
    static func isVirtual(uid: String) -> Bool {
        guard let id = uid.isEmpty ? defaultOutput() : self.id(uid: uid) else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeVirtual
    }

    static func defaultOutput() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr && id != 0 ? id : nil
    }

    static func defaultOutputName() -> String? {
        guard let id = defaultOutput() else { return nil }
        return list().first { AudioOutputDevices.id(uid: $0.id) == id }?.name
    }

    static func list() -> [DeviceInfo] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var n: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &n) == noErr, n > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            return DeviceInfo(id: uid, name: name)
        }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func id(uid: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf = uid as CFString
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cf) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return status == noErr && id != 0 ? id : nil
    }
}

/// 選択した出力先へPCMを再生する。読み上げ・テスト音・GPT-Liveで共用する。
@MainActor
final class AudioOutput {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var converter: AVAudioConverter?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    private(set) var pending = 0
    /// 予約した音声がすべて鳴り終わるはずの時刻。
    private(set) var scheduledEnd = Date.distantPast
    private var generation = 0
    var onIdle: (() -> Void)?
    private var deviceUID = ""
    private var running = false

    func prepare(deviceUID: String) throws {
        if running, engine.isRunning, deviceUID == self.deviceUID { return }
        stop()
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        if !deviceUID.isEmpty {
            guard var id = AudioOutputDevices.id(uid: deviceUID), let unit = engine.outputNode.audioUnit else {
                throw AppError(title: "音声出力先が見つかりません", advice: "イヤホンやスピーカーを接続するか、設定で出力先を選び直してください。", recovery: .openSettings)
            }
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioObjectID>.size))
            guard status == noErr else {
                throw AppError(title: "音声出力先を使用できません", advice: "設定で別の出力先を選んでください。(コード \(status))", recovery: .openSettings)
            }
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        player.play()
        self.deviceUID = deviceUID
        running = true
    }

    func enqueue(_ buffer: AVAudioPCMBuffer) {
        guard running, buffer.frameLength > 0, let out = convert(buffer) else { return }
        pending += 1
        scheduledEnd = max(scheduledEnd, Date()).addingTimeInterval(Double(out.frameLength) / format.sampleRate)
        let current = generation
        player.scheduleBuffer(out, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.pending -= 1
                if self.pending == 0 { self.onIdle?() }
            }
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: format) }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 256
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var used = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if used { status.pointee = .noDataNow; return nil }
            used = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }

    /// 出力先が再生完了を知らせない場合(仮想デバイスや切断時)に、待ちを打ち切る。
    func forceIdle() {
        generation += 1
        pending = 0
    }

    func stop() {
        generation += 1
        pending = 0
        guard running else { return }
        player.stop()
        engine.stop()
        running = false
    }

    func playTone() {
        let count = AVAudioFrameCount(format.sampleRate * 0.6)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        for i in 0..<Int(count) {
            let t = Double(i) / format.sampleRate
            buffer.floatChannelData![0][i] = Float(sin(2 * .pi * 660 * t) * 0.2 * min(1, min(t, 0.6 - t) * 50))
        }
        enqueue(buffer)
    }
}
