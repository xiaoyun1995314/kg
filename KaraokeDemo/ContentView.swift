import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var engine = AudioEngineManager()
    @State private var showPicker = false
    @State private var showShare = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    GroupBox("伴奏") {
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                showPicker = true
                            } label: {
                                Label("选择本地伴奏音频", systemImage: "music.note.list")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(engine.isKaraokeRunning)

                            Text(engine.accompanimentName ?? "未选择伴奏")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }

                    GroupBox("实时 K 歌") {
                        VStack(spacing: 12) {
                            Button {
                                if engine.isKaraokeRunning {
                                    engine.stopKaraoke()
                                } else {
                                    engine.startKaraoke()
                                }
                            } label: {
                                Label(
                                    engine.isKaraokeRunning ? "结束 K 歌" : "开始 K 歌",
                                    systemImage: engine.isKaraokeRunning ? "stop.fill" : "mic.fill"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(engine.isKaraokeRunning ? .red : .accentColor)

                            Text(engine.statusText)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Text("开始后，麦克风人声与伴奏会实时混合并输出到当前音频设备。连接蓝牙音响后可通过下方按钮切换路由。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    GroupBox("可选录音") {
                        VStack(spacing: 10) {
                            Button {
                                if engine.isRecording {
                                    engine.stopRecording()
                                } else {
                                    engine.startRecording()
                                }
                            } label: {
                                Label(
                                    engine.isRecording ? "停止录音并保存" : "开始录音",
                                    systemImage: engine.isRecording ? "stop.circle.fill" : "record.circle"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!engine.isKaraokeRunning)
                            Text("录音可随时单独开始或停止，不会中断 K 歌。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    GroupBox("音量 / 效果") {
                        VStack(spacing: 14) {
                            sliderRow("人声音量", value: $engine.micVolume, range: 0...2)
                            sliderRow("伴奏音量", value: $engine.accompVolume, range: 0...2)
                            sliderRow("混响强度", value: $engine.reverbWet, range: 0...1)
                            sliderRow("变调（半音）", value: $engine.pitchSemitones, range: -12...12)
                        }
                    }

                    GroupBox("蓝牙音响 / 音频路由") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(engine.routeDescription)
                                .font(.footnote)
                                .foregroundColor(.secondary)

                            HStack(spacing: 12) {
                                Button("切换扬声器") { engine.routeToSpeaker() }
                                    .buttonStyle(.bordered)
                                Button("使用蓝牙音响") { engine.routeToBluetooth() }
                                    .buttonStyle(.bordered)
                            }
                            Text("请先在 iPhone「设置 - 蓝牙」中连接音响，再点击「使用蓝牙音响」。蓝牙播放可能有可感知延迟；建议实际试听确认同步效果。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    if engine.savedURL != nil {
                        Button {
                            showShare = true
                        } label: {
                            Label("分享 / 导出录音", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding()
            }
            .navigationTitle("实时 K 歌")
        }
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    engine.setAccompaniment(url: url, name: url.lastPathComponent)
                }
            case .failure(let error):
                engine.statusText = "选择伴奏失败：\(error.localizedDescription)"
            }
        }
        .sheet(isPresented: $showShare) {
            if let url = engine.savedURL {
                ShareSheet(url: url)
            }
        }
        .onAppear {
            engine.requestPermissionIfNeeded()
            engine.updateRouteDescription()
        }
    }

    private func sliderRow(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Slider(value: value, in: range)
        }
    }
}

/// 系统分享面板（兼容 iOS 15）。
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
