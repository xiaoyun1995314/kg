import AVFoundation
import Combine
import SwiftUI

/// 实时 K 歌音频引擎：麦克风与伴奏实时混音输出；录音是独立的可选功能。
@MainActor
final class AudioEngineManager: ObservableObject {
    @Published var isKaraokeRunning = false
    @Published var isRecording = false
    @Published var statusText = "未开始"
    @Published var accompanimentName: String?
    @Published var savedURL: URL?
    @Published var routeDescription = "未知"

    @Published var micVolume: Double = 1.0 {
        didSet { micMixer?.volume = Float(micVolume) }
    }
    @Published var accompVolume: Double = 1.0 {
        didSet { accompMixer?.volume = Float(accompVolume) }
    }
    @Published var reverbWet: Double = 0.25 {
        didSet { reverb?.wetDryMix = Float(reverbWet * 100.0) }
    }
    @Published var pitchSemitones: Double = 0.0 {
        didSet { pitch?.pitch = Float(pitchSemitones * 100.0) }
    }

    private let session = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var micMixer: AVAudioMixerNode?
    private var accompMixer: AVAudioMixerNode?
    private var mixBus: AVAudioMixerNode?
    private var reverb: AVAudioUnitReverb?
    private var pitch: AVAudioUnitTimePitch?

    private var audioFile: AVAudioFile?
    private let fileLock = NSLock()
    private var pendingOutputURL: URL?
    private var accompanimentURL: URL?
    private var didStartAccessing = false
    private var routeObserver: NSObjectProtocol?

    init() {
        observeRouteChanges()
        updateRouteDescription()
    }

    deinit {
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
    }

    func requestPermissionIfNeeded() {
        switch session.recordPermission {
        case .granted:
            statusText = "麦克风权限已授予"
        case .undetermined:
            session.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    self?.statusText = granted ? "麦克风权限已授予" : "麦克风权限被拒绝，请在系统设置中开启"
                }
            }
        case .denied:
            statusText = "麦克风权限被拒绝，请在系统设置中开启"
        @unknown default:
            break
        }
    }

    func setAccompaniment(url: URL, name: String) {
        guard !isKaraokeRunning else {
            statusText = "请先结束 K 歌，再更换伴奏"
            return
        }
        if didStartAccessing {
            accompanimentURL?.stopAccessingSecurityScopedResource()
            didStartAccessing = false
        }
        accompanimentURL = url
        didStartAccessing = url.startAccessingSecurityScopedResource()
        accompanimentName = name
        statusText = "已选择伴奏：\(name)"
    }

    private func observeRouteChanges() {
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            self?.updateRouteDescription()
        }
    }

    func updateRouteDescription() {
        let inputs = session.currentRoute.inputs.map(\.portName).joined(separator: ", ")
        let outputs = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
        routeDescription = "输入：\(inputs.isEmpty ? "无" : inputs)｜输出：\(outputs.isEmpty ? "无" : outputs)"
    }

    private func configureSession() throws {
        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers]
        )
        try session.setActive(true)
        updateRouteDescription()
    }

    func routeToSpeaker() {
        do {
            try session.overrideOutputAudioPort(.speaker)
            updateRouteDescription()
            statusText = "已切换到扬声器"
        } catch {
            statusText = "切换扬声器失败：\(error.localizedDescription)"
        }
    }

    func routeToBluetooth() {
        do {
            try session.overrideOutputAudioPort(.none)
            try session.setActive(true)
            updateRouteDescription()
            statusText = "已取消扬声器强制输出；请确认蓝牙音响已在系统设置中连接"
        } catch {
            statusText = "蓝牙路由失败：\(error.localizedDescription)"
        }
    }

    // MARK: - K 歌引擎生命周期

    func startKaraoke() {
        guard !isKaraokeRunning else { return }
        guard session.recordPermission == .granted else {
            if session.recordPermission == .undetermined {
                session.requestRecordPermission { [weak self] granted in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if granted { self.startKaraoke() }
                        else { self.statusText = "麦克风权限被拒绝，请在系统设置中开启" }
                    }
                }
            } else {
                statusText = "麦克风权限被拒绝，请在系统设置中开启"
            }
            return
        }

        do {
            try configureSession()
            try setupGraph()
            try engine?.start()
            player?.play()
            isKaraokeRunning = true
            statusText = accompanimentURL == nil
                ? "K 歌已开始（当前没有选择伴奏）"
                : "正在实时 K 歌：人声与伴奏已输出到当前音频设备"
        } catch {
            statusText = "启动 K 歌失败：\(error.localizedDescription)"
            teardown()
            isKaraokeRunning = false
        }
    }

    func stopKaraoke() {
        guard isKaraokeRunning else { return }
        if isRecording { stopRecording() }
        player?.stop()
        teardown()
        isKaraokeRunning = false
        statusText = "K 歌已结束"
    }

    // MARK: - 可选录音（不控制 K 歌引擎）

    func startRecording() {
        guard isKaraokeRunning, !isRecording else { return }
        do {
            let url = try makeOutputURL()
            fileLock.lock()
            pendingOutputURL = url
            audioFile = nil
            fileLock.unlock()

            pitch?.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
                guard let self else { return }
                self.fileLock.lock()
                defer { self.fileLock.unlock() }

                if self.audioFile == nil {
                    guard let outputURL = self.pendingOutputURL else { return }
                    do {
                        self.audioFile = try AVAudioFile(
                            forWriting: outputURL,
                            settings: buffer.format.settings
                        )
                    } catch {
                        DispatchQueue.main.async {
                            self.statusText = "创建录音文件失败：\(error.localizedDescription)"
                        }
                        return
                    }
                }
                do {
                    try self.audioFile?.write(from: buffer)
                } catch {
                    DispatchQueue.main.async {
                        self.statusText = "写入录音失败：\(error.localizedDescription)"
                    }
                }
            }
            savedURL = url
            isRecording = true
            statusText = "录音已开始（K 歌继续播放）"
        } catch {
            statusText = "开始录音失败：\(error.localizedDescription)"
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        pitch?.removeTap(onBus: 0)

        fileLock.lock()
        audioFile = nil
        pendingOutputURL = nil
        fileLock.unlock()

        isRecording = false
        if let url = savedURL {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            statusText = "录音已保存：\(url.lastPathComponent)（\(size / 1024) KB），K 歌仍在继续"
        }
    }

    // MARK: - 音频图

    private func setupGraph() throws {
        let engine = AVAudioEngine()
        self.engine = engine

        let input = engine.inputNode
        let micMixer = AVAudioMixerNode()
        let accompMixer = AVAudioMixerNode()
        let mixBus = AVAudioMixerNode()
        let reverb = AVAudioUnitReverb()
        let pitch = AVAudioUnitTimePitch()
        let player = AVAudioPlayerNode()

        self.micMixer = micMixer
        self.accompMixer = accompMixer
        self.mixBus = mixBus
        self.reverb = reverb
        self.pitch = pitch
        self.player = player

        [micMixer, accompMixer, mixBus, reverb, pitch, player].forEach { engine.attach($0) }

        engine.connect(input, to: micMixer, format: input.outputFormat(forBus: 0))
        engine.connect(micMixer, to: mixBus, format: nil)
        engine.connect(accompMixer, to: mixBus, format: nil)
        engine.connect(mixBus, to: reverb, format: nil)
        engine.connect(reverb, to: pitch, format: nil)
        engine.connect(pitch, to: engine.outputNode, format: nil)

        micMixer.volume = Float(micVolume)
        accompMixer.volume = Float(accompVolume)
        reverb.wetDryMix = Float(reverbWet * 100.0)
        pitch.pitch = Float(pitchSemitones * 100.0)

        if let url = accompanimentURL {
            let accompaniment = try AVAudioFile(forReading: url)
            engine.connect(player, to: accompMixer, format: accompaniment.processingFormat)
            player.scheduleFile(accompaniment, at: nil)
        }

        engine.prepare()
    }

    private func teardown() {
        if let engine {
            engine.stop()
            [micMixer, accompMixer, mixBus, reverb, pitch, player].forEach { node in
                if let node { engine.detach(node) }
            }
        }
        engine = nil
        player = nil
        micMixer = nil
        accompMixer = nil
        mixBus = nil
        reverb = nil
        pitch = nil
        try? session.setActive(false)
    }

    private func makeOutputURL() throws -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let url = documents.appendingPathComponent("karaoke_\(formatter.string(from: Date())).wav")
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        return url
    }
}
