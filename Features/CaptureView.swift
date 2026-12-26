import AVFAudio
import SwiftUI
import UIKit

struct CaptureView: View {
    let onFinish: (TimeInterval) -> Void
    let onDiscard: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var recorder: Recorder
    @State private var confirmingDiscard = false

    init(url: URL, onFinish: @escaping (TimeInterval) -> Void, onDiscard: @escaping () -> Void) {
        self.init(recorder: Recorder(url: url), onFinish: onFinish, onDiscard: onDiscard)
    }

    init(recorder: Recorder, onFinish: @escaping (TimeInterval) -> Void, onDiscard: @escaping () -> Void) {
        _recorder = State(initialValue: recorder)
        self.onFinish = onFinish
        self.onDiscard = onDiscard
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(status)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭录音", systemImage: "xmark", action: requestClose)
                            .labelStyle(.iconOnly)
                            .accessibilityHint(hasRecording ? "保存录音或将其移到“最近删除”。" : "")
                            .accessibilityIdentifier("capture.cancel")
                    }
                    if hasRecording {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成", action: finish)
                                .accessibilityHint("保存录音并开始转写。")
                                .accessibilityIdentifier("capture.finish")
                        }
                    }
                }
        }
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
        .onChange(of: scenePhase, initial: true) { _, current in
            recorder.isForeground = current == .active
            guard current == .active else { return }
            guard recorder.phase == .idle ||
                    (recorder.phase == .denied && AVAudioApplication.shared.recordPermission == .granted)
            else { return }
            Task { await recorder.begin() }
        }
        .onDisappear { recorder.close() }
        .confirmationDialog("如何处理这段录音？", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("保存并转写", action: finish)
            Button("移到“最近删除”", role: .destructive, action: discard)
            Button("取消", role: .cancel) {}
        } message: {
            Text("稍后可在“历史记录”的“最近删除”中恢复录音。")
        }
    }

    @ViewBuilder private var content: some View {
        switch recorder.phase {
        case .idle, .requesting, .closed:
            ProgressView("正在准备录音")
        case .denied:
            ContentUnavailableView {
                Label("未开启麦克风权限", systemImage: "mic.slash")
            } description: {
                Text("请在“设置”中允许早页访问麦克风。返回早页后将开始录音。")
            } actions: {
                Button("前往设置") {
                    if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("capture.settings")
            }
        case .unavailable(let reason):
            ContentUnavailableView {
                Label("无法录音", systemImage: "mic.slash")
            } description: {
                Text(reason)
            } actions: {
                Button("关闭", action: discard)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("capture.back")
            }
        case .recording:
            panel(message: "")
        case .paused(let reason):
            panel(message: reason)
        case .retained(let reason):
            panel(message: reason, stopped: true)
        }
    }

    private func panel(message: String, stopped: Bool = false) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                if !message.isEmpty {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                HStack(spacing: 0) {
                    DayWaveform(samples: recorder.samples, active: recording)
                    DayWaveform(samples: [], progress: 0, active: false)
                }
                .overlay { Rectangle().fill(.red).frame(width: 2) }
                .containerRelativeFrame(.vertical) { height, _ in
                    min(210, max(72, height * 0.48))
                }
                .accessibilityHidden(true)

                let time = DayFormat.time(recorder.duration)
                Text(time)
                    .font(.title.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityLabel("录音时长")
                    .accessibilityValue(Text(
                        Duration.seconds(recorder.duration.rounded(.down)),
                        format: .units(allowed: [.hours, .minutes, .seconds], width: .wide)
                            .locale(Locale(identifier: "zh_CN"))
                    ))
                    .accessibilityIdentifier("capture.timer")
            }
            .padding(.vertical, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !stopped {
                pauseButton.padding(.bottom, 16)
            }
        }
    }

    @ViewBuilder private var pauseButton: some View {
        let button = Button {
            if recording { recorder.pause() } else { recorder.resume() }
        } label: {
            Image(systemName: recording ? "pause.fill" : "play.fill")
                .font(.title2.weight(.semibold))
                .frame(minWidth: 34, minHeight: 34)
        }
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .tint(.red)
        .accessibilityLabel(recording ? "暂停录音" : "继续录音")
        .accessibilityIdentifier(recording ? "capture.pause" : "capture.resume")

        if #available(iOS 26, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private var recording: Bool { recorder.phase == .recording }

    private var status: String {
        switch recorder.phase {
        case .recording: "正在录音"
        case .paused: "已暂停"
        case .retained: "录音已停止"
        default: "录音"
        }
    }

    private var hasRecording: Bool {
        switch recorder.phase {
        case .recording, .paused, .retained: true
        default: false
        }
    }

    private func requestClose() {
        if hasRecording {
            recorder.pause()
            confirmingDiscard = true
        } else {
            discard()
        }
    }

    private func finish() {
        if let seconds = recorder.finish() { onFinish(seconds) }
    }

    private func discard() {
        guard recorder.phase != .closed else { return }
        recorder.close()
        onDiscard()
    }
}
