import SwiftUI

private extension JournalPage {
    var sourceEditorTitle: String { text.isEmpty ? "输入文字" : "校对" }
}

struct SourceView: View {
    let page: JournalPage
    let audioURL: URL?
    let onBack: () -> Void
    let onCorrect: (String?) -> Void
    let onReorganize: () -> Void

    @State private var player = SourceAudioPlayer()
    @State private var showingOriginal = false
    @State private var isEditing = false
    @State private var isSharing = false
    @State private var confirmingRemoval = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var hasAudio: Bool { page.kind != .typed }
    private var hasText: Bool { !page.text.isEmpty }
    private var removalAction: String { page.original.isEmpty ? "删除校对稿" : "恢复原文" }
    private var engine: String {
        switch page.plan.engine {
        case .model: "本机模型"
        case .rules: "规则整理"
        case .manual: "手动编辑"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    heading
                    if hasAudio {
                        PlaybackStrip(player: player)
                        Divider()
                    }
                    if !page.plan.summary.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("摘要")
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                            Text(page.plan.summary)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    transcript
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical)
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .navigationTitle(hasAudio ? "录音与原文" : "原文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark", action: onBack)
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("关闭")
                        .accessibilityIdentifier("source.close")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if hasText || !page.plan.isEmpty || player.url != nil {
                        Button("分享", systemImage: "square.and.arrow.up") {
                            player.pause()
                            isSharing = true
                        }
                    }
                    if hasText {
                        options
                    }
                }
            }
        }
        .task(id: audioURL) {
            if hasAudio { await player.load(audioURL, duration: page.duration) }
        }
        .onDisappear { player.pause() }
        .onChange(of: page.correction) { showingOriginal = false }
        .sheet(isPresented: $isEditing) {
            CorrectionEditor(page: page, onSave: onCorrect)
        }
        .sheet(isPresented: $isSharing) {
            ShareSourceSheet(page: page, audioURL: player.url)
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !page.title.isEmpty {
                Text(page.title)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            HStack {
                Text(page.createdAt, format: .dateTime.year().month().day().hour().minute())
                if !page.plan.isEmpty {
                    Text(engine)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    private func process() {
        player.pause()
        onReorganize()
    }

    private var options: some View {
        Menu("更多操作", systemImage: "ellipsis") {
            Button("重新整理", systemImage: "arrow.triangle.2.circlepath", action: process)
                .accessibilityIdentifier("source.reorganize")
            if page.correction != nil {
                Button(removalAction, systemImage: page.original.isEmpty ? "trash" : "arrow.uturn.backward", role: .destructive) {
                    confirmingRemoval = true
                }
                .accessibilityIdentifier("source.restore")
            }
        }
        .confirmationDialog("\(removalAction)？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button(removalAction, role: .destructive) { onCorrect(nil) }
            Button("取消", role: .cancel) {}
        } message: {
            if page.original.isEmpty {
                Text(page.plan.isEmpty ? "删除后，手动输入的文字将无法恢复。" : "手动输入的文字将无法恢复，现有清单将保留。")
            } else {
                Text(page.plan.isEmpty ? "恢复后将删除校对稿。" : "恢复后将删除校对稿，保留现有清单。")
            }
        }
    }

    private var actionLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    private var editButton: some View {
        Button(page.sourceEditorTitle) {
            player.pause()
            isEditing = true
        }
        .accessibilityIdentifier("source.correct")
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 6) {
            if hasText {
                actionLayout {
                    if page.correction != nil && !page.original.isEmpty {
                        versionButton(original: false)
                        versionButton(original: true)
                    } else {
                        Text(page.original.isEmpty ? "校对稿" : "原文")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    editButton
                }
                .frame(minHeight: 44)
                Text(showingOriginal ? page.original : page.text)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("source.text")
            } else {
                Text("暂无原文")
                    .foregroundStyle(.secondary)
                actionLayout {
                    if hasAudio && audioURL != nil {
                        Button("转写录音", action: process)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("source.transcribe")
                    }
                    editButton.buttonStyle(.bordered)
                }
                .controlSize(.large)
            }
        }
    }

    private func versionButton(original: Bool) -> some View {
        let selected = showingOriginal == original
        return Button {
            showingOriginal = original
        } label: {
            Text(original ? "原文" : "校对稿")
                .font(selected ? .headline : .body)
                .foregroundStyle(selected ? Color.primary : Color.accentColor)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(original ? "source.showOriginal" : "source.showCorrection")
    }
}

private struct PlaybackStrip: View {
    let player: SourceAudioPlayer
    @GestureState private var scrub: Double?

    private var progress: Double {
        scrub ?? (player.duration > 0 ? player.position / player.duration : 0)
    }
    private var elapsedSeconds: TimeInterval { scrub.map { $0 * player.duration } ?? player.position }
    private var elapsed: String { DayFormat.time(elapsedSeconds) }
    private var total: String { DayFormat.time(player.duration) }

    private func spokenTime(_ seconds: TimeInterval) -> String {
        let whole = Int64(exactly: seconds.rounded(.down)) ?? 0
        return Duration.seconds(max(0, whole)).formatted(.units(width: .wide).locale(Locale(identifier: "zh_CN")))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if player.url != nil {
                HStack(alignment: .top, spacing: 12) {
                    Button(action: player.toggle) {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.largeTitle)
                            .imageScale(.large)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(player.isPlaying ? "暂停播放" : "播放录音")
                    .accessibilityIdentifier("source.play")
                    VStack(spacing: 2) {
                        waveform
                        HStack {
                            Text(elapsed)
                            Spacer()
                            Text(total)
                        }
                        .foregroundStyle(.secondary)
                        .font(.caption.monospacedDigit())
                        .accessibilityHidden(true)
                    }
                }
            }
            if let message = player.message {
                Text(message).foregroundStyle(.secondary).font(.subheadline)
            }
        }
    }

    private var waveform: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            DayWaveform(samples: player.samples, progress: progress, active: player.isPlaying || scrub != nil)
                .frame(height: 44)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($scrub) { drag, value, _ in
                        value = min(1, max(0, drag.location.x / width))
                    }
                    .onEnded { drag in
                        player.seek(to: player.duration * (drag.location.x / width))
                    }
                )
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("已播放 \(spokenTime(elapsedSeconds))，总时长 \(spokenTime(player.duration))")
        .accessibilityIdentifier("source.progress")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.seek(to: player.position + 10)
            case .decrement: player.seek(to: player.position - 10)
            @unknown default: break
            }
        }
    }
}

private struct CorrectionEditor: View {
    let page: JournalPage
    let onSave: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var draft: String
    @State private var confirmingDiscard = false

    init(page: JournalPage, onSave: @escaping (String?) -> Void) {
        self.page = page
        self.onSave = onSave
        _draft = State(initialValue: page.text)
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $draft)
                .font(.body)
                .lineSpacing(4)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .focused($focused)
                .accessibilityLabel(page.text.isEmpty ? "输入文字" : "校对稿")
                .accessibilityIdentifier("source.editor")
                .navigationTitle(page.sourceEditorTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            if draft != page.text { confirmingDiscard = true } else { dismiss() }
                        }
                        .accessibilityIdentifier("source.cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            onSave(draft == page.original ? nil : draft)
                            dismiss()
                        }
                        .disabled(draft == page.text || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("source.save")
                    }
                }
                .confirmationDialog("放弃未保存的更改？", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                    Button("放弃更改", role: .destructive) { dismiss() }
                    Button(page.text.isEmpty ? "继续输入" : "继续校对", role: .cancel) {}
                }
                .onAppear { focused = true }
        }
        .interactiveDismissDisabled(draft != page.text)
    }
}

private struct ShareSourceSheet: View {
    let page: JournalPage
    let audioURL: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !page.original.isEmpty {
                    ShareLink(item: page.original) { Label("原文", systemImage: "doc.plaintext") }
                }
                if let correction = page.correction {
                    ShareLink(item: correction) { Label("校对稿", systemImage: "pencil") }
                }
                if !page.plan.isEmpty {
                    ShareLink(item: checklist) { Label("清单", systemImage: "checklist") }
                }
                if let audioURL {
                    ShareLink(item: audioURL) { Label("录音", systemImage: "waveform") }
                }
            }
            .navigationTitle("分享")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var checklist: String {
        func task(_ item: PlanItem) -> String { "\(item.isDone ? "☑" : "☐") \(item.title)" }
        var sections = [page.title]
        let plan = page.plan
        if !plan.focus.isEmpty { sections.append("优先事项\n" + plan.focus.map(task).joined(separator: "\n")) }
        if !plan.later.isEmpty { sections.append("其他事项\n" + plan.later.map(task).joined(separator: "\n")) }
        if !plan.notes.isEmpty { sections.append("备注\n" + plan.notes.joined(separator: "\n")) }
        if !plan.summary.isEmpty { sections.append("摘要\n" + plan.summary) }
        return sections.joined(separator: "\n\n")
    }
}
