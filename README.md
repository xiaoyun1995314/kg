# 最小 K 歌 Demo（iOS / SwiftUI + AVFoundation）

一个可直接用 Xcode 打开编译的最小 K 歌应用：选择本地伴奏、麦克风采集、人声与伴奏实时混音、
混响/变调/音量调节、录音保存为 WAV、蓝牙音频路由与麦克风权限处理。

> 本工程在 Linux 云环境中生成，**没有 Xcode / iOS SDK，因此未做实际编译**。
> 请在 macOS + Xcode 15 或更高版本上构建；建议用真机测试麦克风、蓝牙与录音。

## 一、环境要求

- macOS 13（Ventura）或更高版本
- Xcode 15.0 或更高版本（Swift 5.9）
- 部署目标：iOS 15.0
- 真机（推荐）：模拟器可以验证界面与部分播放，但麦克风、蓝牙 HFP/A2DP、路由切换建议用真机

## 二、构建与运行

1. 双击 `KaraokeDemo.xcodeproj` 用 Xcode 打开。
2. 在左侧选择 `KaraokeDemo` Target → `Signing & Capabilities`：
   - 勾选 **Automatically manage signing**；
   - 选择你自己的开发团队（Personal Team 即可）；
   - 如提示 Bundle Identifier 冲突，把 `com.example.karaoke` 改成你自己的唯一标识。
3. 选择目标设备（真机或模拟器），按 `⌘R` 运行。
4. 首次启动会请求麦克风权限，选择「允许」。

命令行构建（可选）：

```bash
xcodebuild -project KaraokeDemo.xcodeproj \
  -scheme KaraokeDemo \
  -configuration Debug \
  -destination 'generic/platform=iOS' \
  build
```

## 三、使用与测试步骤

1. 点「选择本地伴奏音频」，从文件 App 中选择一个音频（mp3/m4a/wav/aac 等系统可解码格式）。
2. （可选）调节人声音量、伴奏音量、混响强度、变调半音。
3. 「实时监听」默认关闭。**戴耳机时再打开**，否则扬声器外放会被麦克风再次采集形成啸叫。
4. 点「开始演唱录音」：
   - 有伴奏：伴奏开始播放，人声与伴奏混合后写入 WAV；
   - 无伴奏：只录制人声。
5. 点「停止并保存」，状态区显示保存路径与文件大小。
6. 点「分享 / 导出录音」，可通过系统分享面板存到文件、微信、邮件等。
7. 蓝牙：先在系统「设置 → 蓝牙」连接耳机，再点「尝试蓝牙路由」；
   「切换扬声器」可强制回到外放。当前输入/输出设备会显示在路由状态行。

录音文件位于 App 沙盒的 `Documents/karaoke_时间戳.wav`。

## 四、代码结构

```
KaraokeDemo.xcodeproj/        Xcode 工程（已配置签名、权限描述、iOS 15）
KaraokeDemo/
├── KaraokeDemoApp.swift      SwiftUI App 入口
├── ContentView.swift         界面：伴奏选择、录音按钮、音量/效果滑块、路由、分享
└── AudioEngineManager.swift  音频引擎：会话、混音、效果、录音 Tap、蓝牙路由
```

### 音频信号链

```
麦克风 inputNode ──> micMixer(人声音量) ──┐
                                          ├──> mixBus ──> reverb(混响) ──> timePitch(变调) ──> monitorMixer ──> 输出
伴奏 playerNode ──> accompMixer(伴奏音量) ┘                         │
                                                                     └──> Tap 写入 WAV
```

- `AVAudioEngine` 负责节点连接与实时渲染；
- `AVAudioPlayerNode` + `AVAudioFile` 调度伴奏；
- `AVAudioUnitReverb` 提供混响（`wetDryMix`），`AVAudioUnitTimePitch` 提供变调（`pitch`，单位音分）；
- 在效果链末端 `installTap`，把最终混音写入 `AVAudioFile`（WAV）；
- `AVAudioSession` 使用 `playAndRecord` 类别，选项包含
  `allowBluetoothHFP`（蓝牙耳机麦克风）、`allowBluetoothA2DP`（高质量立体声）、`defaultToSpeaker`；
- 通过 `AVAudioSession.routeChangeNotification` 监听路由变化。

## 五、权限说明

工程使用 `GENERATE_INFOPLIST_FILE = YES`，权限描述通过 Build Settings 注入：

- `NSMicrophoneUsageDescription`：需要麦克风权限来录制演唱；
- `NSBluetoothAlwaysUsageDescription`：需要蓝牙权限以连接蓝牙耳机。

麦克风权限在运行时通过 `AVAudioSession.requestRecordPermission` 请求；
被拒绝时界面会提示去系统设置开启。

## 六、已知限制与后续优化点

当前版本以「可编译、可跑通主流程」为目标，以下是生产化时建议替换/增强的部分：

1. **录音写盘线程**：Tap 回调运行在实时音频线程，目前直接 `AVAudioFile.write`。
   建议改为环形缓冲 + 独立写盘队列，避免磁盘 I/O 造成爆音/丢帧。
2. **伴奏同步与对齐**：当前在开始录音时同时启动播放器；长歌曲、设备负载高时可能出现
   人声与伴奏轻微漂移。可基于 `AVAudioTime` 精确调度，并记录起始时间戳做对齐。
3. **采样率/格式转换**：引擎会做必要的格式转换；若伴奏为特殊采样率或多声道，
   建议在调度前统一到硬件采样率与声道数。
4. **回声消除 / 降噪**：`playAndRecord` 下系统会提供部分回声消除，但外放监听仍可能啸叫；
   如需强降噪可接入 `AVAudioVoiceProcessingIO`（iOS 14+）或第三方 AEC/NS 算法。
5. **后台录音**：App 退到后台后音频会话可能被系统挂起。需要后台演唱时，应配置
   Background Modes 的 `audio`，并处理 `AVAudioSession.interruptionNotification`。
6. **蓝牙路由精细化**：目前是按系统默认路由 + 强制扬声器。可进一步枚举
   `availableInputs`，用 `setPreferredInput(_:)` 选择蓝牙 HFP 麦克风，并处理
   A2DP 与 HFP 切换（A2DP 不携带麦克风）。
7. **效果算法**：混响/变调已用系统节点实现；若需要自定义音色（如更丰富的混响、
   实时移调、均衡器、压缩器），可替换为 `AVAudioUnitEQ`、`AVAudioUnitDistortion`
   或自研 DSP / 第三方库（如 SoundTouch、Rubber Band）。
8. **录音格式与体积**：当前写为浮点 PCM WAV，体积较大；可改为 16-bit PCM 或 AAC/m4a，
   并在停止后做离线混音/压缩。
9. **长录音与内存**：当前直接写文件，不占内存；但如果改为内存缓冲需做分块落盘。

## 七、常见问题

- **没有声音 / 录音文件为空**：确认已授予麦克风权限；确认 `AVAudioSession` 已 `setActive(true)`；
  真机上检查静音开关与音量。
- **监听时啸叫**：关闭「实时监听」或使用耳机。
- **蓝牙麦克风没声音**：确认耳机支持 HFP 并已在系统蓝牙中连接；A2DP 模式下没有上行麦克风。
- **找不到伴奏文件**：通过系统文件选择器授权后，App 只能访问该文件；若重新选择需再次授权。
- **签名报错**：在 Target 的 Signing & Capabilities 中选择自己的开发团队，或修改 Bundle Identifier。

> （注：部分内容由豆包 AI 生成）