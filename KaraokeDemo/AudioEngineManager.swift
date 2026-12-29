import AVFoundation
import Combine
import SwiftUI

/// 最小 K 歌音频引擎。
///
/// 信号链：
///   麦克风 inputNode ──> micMixer(人声音量) ──┐
///                                            ├──> mixBus ──> reverb(混响) ──> timePitch(变调) ──> monitorMixer ──> 扬声器
///   伴奏 playerNode ──> accompMixer(伴奏音量) ┘                         │
///                                                                       └──> 录音 Tap（写入 WAV）
///
/// 说明：
/// - 录音文件在 Tap 回调里写入。Tap 运行在实时音频线程，文件 I/O 仅为 Demo 简化实现；
///   生产环境建议把 PCM 放入环形缓冲，由独立写盘线程落盘（见 README「后续优化」）。
/// - 混响/变调使用系统自带 AVAudioUnit，已可直接调节；若要自定义算法，替换 reverb/pitch 节点即可。
@MainActor
final class AudioEngineManager: ObservableObject {

    // MARK: - 对外状态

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
    @Published var monitorEnabled = false {
        didSet { monitorMixer?.volume = monitorEnabled ? 1.0 : 0.0 }
    }

    // MARK: - 内部对象

    private let session = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var micMixer: AVAudioMixerNode?
    private var accompMixer: AVAudioMixerNode?
    private var mixBus: AVAudioMixerNode?
    private var reverb: AVAudioUnitReverb?
    private var pitch: AVAudioUnitTimePitch?
    private var monitorMixer: AVAudioMixerNode?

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

    // MARK: - 权限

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

    // MARK: - 伴奏选择

    func setAccompaniment(url: URL, name: String) {
        if didStartAccessing {
            accompanimentURL?.stopAccessingSecurityScopedResource()
            didStartAccessing = false
        }
        accompanimentURL = url
        didStartAccessing = url.startAccessingSecurityScopedResource()
        accompanimentName = name
        statusText = "已选择伴奏：\(name)"
    }

    // MARK: - 蓝牙 / 音频路由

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
        // playAndRecord 同时支持录音与播放；allowBluetoothHFP 用于蓝牙耳机麦克风，
        // allowBluetoothA2DP 用于高质量立体声播放；defaultToSpeaker 在无蓝牙时走扬声器。
        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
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
        // 蓝牙设备需先在系统「设置-蓝牙」中连接；这里取消扬声器强制覆盖并重新激活会话，
        // 系统会按当前连接的蓝牙设备（HFP/A2DP）路由。
        do {
            try session.overrideOutputAudioPort(.none)
            try session.setActive(true)
            updateRouteDescription()
            statusText = "已尝试使用蓝牙路由（请确认耳机已连接）"
        } catch {
            statusText = "蓝牙路由失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 录音开始 / 停止

    func startRecording() {
        guard !isRecording else { return }

        if session.recordPermission == .undetermined {
            session.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.startRecording()
                    } else {
                        self.statusText = "麦克风权限被拒绝，请在设置中开启"
                    }
                }
            }
            return
        }

        guard session.recordPermission == .granted else {
            statusText = "麦克风权限被拒绝，请在系统设置中开启"
            return
        }

        do {
            try configureSession()
            let url = try makeOutputURL()
            pendingOutputURL = url
            savedURL = url
            try setupGraph(outputURL: url)
            try engine?.start()
            player?.play()
            isRecording = true
            statusText = accompanimentURL == nil
                ? "录音中（仅人声）…"
                : "录音中（人声 + 伴奏）…"
        } catch {
            statusText = "启动失败：\(error.localizedDescription)"
            savedURL = nil
            pendingOutputURL = nil
            teardown()
        }
    }

    func stopRecording() {
        guard isRecording else { return }

        player?.stop()
        engine?.stop()
        pitch?.removeTap(onBus: 0)

        fileLock.lock()
        audioFile = nil // 关闭文件
        fileLock.unlock()

        teardown()
        isRecording = false

        if let url = savedURL {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            statusText = "已保存：\(url.lastPathComponent)（\(size / 1024) KB）"
        }
    }

    // MARK: - 音频图搭建

    private func setupGraph(outputURL: URL) throws {
        let engine = AVAudioEngine()
        self.engine = engine

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)

        let micMixer = AVAudioMixerNode()
        let accompMixer = AVAudioMixerNode()
        let mixBus = AVAudioMixerNode()
        let reverb = AVAudioUnitReverb()
        let pitch = AVAudioUnitTimePitch()
        let monitorMixer = AVAudioMixerNode()
        let player = AVAudioPlayerNode()

        self.micMixer = micMixer
        self.accompMixer = accompMixer
        self.mixBus = mixBus
        self.reverb = reverb
        self.pitch = pitch
        self.monitorMixer = monitorMixer
        self.player = player

        [micMixer, accompMixer, mixBus, reverb, pitch, monitorMixer, player].forEach {
            engine.attach($0)
        }

        // 人声与伴奏分别进入各自的音量节点，再汇入混音总线。
        engine.connect(input, to: micMixer, format: inputFormat)
        engine.connect(micMixer, to: mixBus, format: nil)
        engine.connect(accompMixer, to: mixBus, format: nil)

        // 效果链：混响 -> 变调 -> 监听音量 -> 输出。
        engine.connect(mixBus, to: reverb, format: nil)
        engine.connect(reverb, to: pitch, format: nil)
        engine.connect(pitch, to: monitorMixer, format: nil)
        engine.connect(monitorMixer, to: engine.outputNode, format: nil)

        micMixer.volume = Float(micVolume)
        accompMixer.volume = Float(accompVolume)
        reverb.wetDryMix = Float(reverbWet * 100.0)
        pitch.pitch = Float(pitchSemitones * 100.0)
        monitorMixer.volume = monitorEnabled ? 1.0 : 0.0

        // 录音 Tap 挂在效果链末端：保存的是带混响/变调的最终混音。
        // format 传 nil，使用节点实际输出格式；文件在首帧回调时按该格式创建。
        pitch.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            self.fileLock.lock()
            defer { self.fileLock.unlock() }

            if self.audioFile == nil {
                guard let url = self.pendingOutputURL else { return }
                do {
                    self.audioFile = try AVAudioFile(
                        forWriting: url,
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

        // 伴奏：解码并调度播放。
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
            [micMixer, accompMixer, mixBus, reverb, pitch, monitorMixer, player].forEach { node in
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
        monitorMixer = nil
        try? session.setActive(false)
    }

    // MARK: - 文件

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
