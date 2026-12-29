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

                    // 伴奏选择
                    GroupBox("伴奏") {
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                showPicker = true
                            } label: {
                                Label("选择本地伴奏音频", systemImage: "music.note.list")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)

                            Text(engine.accompanimentName ?? "未选择（将只录制人声）")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }

                    // 录音控制
                    GroupBox("录音") {
                        VStack(spacing: 12) {
                            Button {
                                if engine.isRecording {
                                    engine.stopRecording()
                                } else {
                                    engine.startRecording()
                                }
                            } label: {
                                Label(
                                    engine.isRecording ? "停止并保存" : "开始演唱录音",
                                    systemImage: engine.isRecording ? "stop.fill" : "mic.fill"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(engine.isRecording ? .red : .accentColor)

                            Text(engine.statusText)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    // 音量与效果
                    GroupBox("音量 / 效果") {
                        VStack(spacing: 14) {
                            sliderRow("人声音量", value: $engine.micVolume, range: 0...2)
                            sliderRow("伴奏音量", value: $engine.accompVolume, range: 0...2)
                            sliderRow("混响强度", value: $engine.reverbWet, range: 0...1)
                            sliderRow("变调（半音）", value: $engine.pitchSemitones, range: -12...12)

                            Toggle("实时监听（建议戴耳机，避免啸叫）", isOn: $engine.monitorEnabled)
                        }
                    }

                    // 蓝牙与路由
                    GroupBox("蓝牙 / 音频路由") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(engine.routeDescription)
                                .font(.footnote)
                                .foregroundColor(.secondary)

                            HStack(spacing: 12) {
                                Button("切换扬声器") {
                                    engine.routeToSpeaker()
                                }
                                .buttonStyle(.bordered)

                                Button("尝试蓝牙路由") {
                                    engine.routeToBluetooth()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    // 导出
                    if engine.savedURL != nil {
                        Button {
                            showShare = true
                        } label: {
                            Label("分享 / 导出录音", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    Text("提示：录音文件保存在 App 文档目录，可通过「分享」导出到文件或其他 App。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding()
            }
            .navigationTitle("最小 K 歌 Demo")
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

/// 系统分享面板（兼容 iOS 15，无需 iOS 16 的 ShareLink）。
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
