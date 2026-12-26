import SwiftUI
import UniformTypeIdentifiers

@main
struct DayPageApp: App {
    @State private var book = DayBook.make()

    var body: some Scene {
        WindowGroup {
            DayPageRoot(book: book)
        }
    }
}

struct DayPageRoot: View {
    @Bindable var book: DayBook
    var makeRecorder: @MainActor (URL) -> Recorder = { Recorder(url: $0) }
    @Environment(\.scenePhase) private var scenePhase
    @State private var pickingAudio = false
    @State private var today = Date()
    @State private var incomingAudio: URL?
    private let recordingRequests = RecordingRequests.shared

    private var active: Bool { book.loaded && scenePhase == .active }
    private var readyForShortcut: Bool { active && recordingRequests.pending }
    private var showImport: Binding<Bool> {
        Binding(
            get: { active && incomingAudio != nil && book.panel == nil && !book.saving && book.message == nil },
            set: { if !$0 { incomingAudio = nil } }
        )
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { book.panel != nil }, set: { if !$0 { close() } })
    }

    private var pageDate: Date { book.current?.createdAt ?? today }
    private var dateTitle: String {
        if Calendar.current.isDate(pageDate, inSameDayAs: today) { return "今天" }
        if Calendar.current.isDateInYesterday(pageDate) { return "昨天" }
        return pageDate.formatted(.dateTime.month(.defaultDigits).day().locale(Locale(identifier: "zh_CN")))
    }

    private var subtitle: String {
        let local = Locale(identifier: "zh_CN")
        if !Calendar.current.isDate(pageDate, inSameDayAs: today) && !Calendar.current.isDateInYesterday(pageDate) {
            return pageDate.formatted(.dateTime.year().weekday(.wide).hour().minute().locale(local))
        }
        return pageDate.formatted(.dateTime.month(.defaultDigits).day().weekday(.wide).locale(local))
    }

    var body: some View {
        NavigationStack {
            home
                .navigationTitle(dateTitle)
                .navigationBarTitleDisplayMode(.large)
                .daySubtitle(subtitle)
                .toolbar { actions }
                .disabled(!book.loaded || book.saving)
        }
        .task { await book.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { today = Date() }
            else if book.panel == .entry { Task { await book.flushDraft() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = Date() }
        .onChange(of: readyForShortcut, initial: true) { _, ready in
            guard ready, recordingRequests.consume(), book.panel == nil, !book.saving,
                  !pickingAudio, incomingAudio == nil, book.message == nil else { return }
            Task { await book.prepareRecording() }
        }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            incomingAudio = url
        }
        .alert("导入音频？", isPresented: showImport, presenting: incomingAudio) { url in
            Button("导入") { book.importAudio(url) }
            Button("取消", role: .cancel) {}
        } message: { url in
            Text(url.lastPathComponent)
        }
        .fileImporter(isPresented: $pickingAudio, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): book.importAudio(url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { book.report(error, title: "无法导入音频") }
            }
        }
        .sheet(isPresented: isPresented) {
            panel
                .disabled(book.saving)
                .dayError(book, inPanel: true)
        }
        .dayError(book, inPanel: false)
    }

    @ViewBuilder
    private var home: some View {
        if !book.loaded {
            ProgressView()
        } else if let page = book.current {
            if page.stage == .ready {
                FocusView(page: page, strict: book.strict, onSource: showSource, onEdit: book.edit, onToggle: book.toggle)
            } else {
                ResumeView(page: page, onResume: page.stage == .draft ? book.edit : book.process,
                           onSource: showSource)
            }
        } else {
            ContentUnavailableView {
                Label(book.canSaveEntry ? "未完成的草稿" : "暂无事项",
                      systemImage: book.canSaveEntry ? "square.and.pencil" : "checklist")
            } description: {
                if !book.canSaveEntry { Text("录音或输入文字，生成今日清单。") }
            } actions: {
                if book.canSaveEntry {
                    Button("继续编辑") { Task { await book.openEntry() } }
                        .accessibilityIdentifier("home.resumeText")
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var actions: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("历史记录", systemImage: "clock.arrow.circlepath") { book.panel = .history }
                .accessibilityIdentifier("home.history")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if book.current?.stage == .ready {
                Button("打印", systemImage: "printer") { book.panel = .print }
                    .accessibilityIdentifier("home.print")
            }
            Button("设置", systemImage: "gearshape") { book.panel = .settings }
                .accessibilityIdentifier("home.settings")
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button(book.canSaveEntry ? "继续编辑" : "输入文字", systemImage: "square.and.pencil") { Task { await book.openEntry() } }
                .accessibilityIdentifier("home.write")
                .accessibilityValue(book.isolation ?? "")
            Button("导入音频", systemImage: "folder") { pickingAudio = true }
                .accessibilityIdentifier("home.import")
            Spacer()
            recordButton
        }
    }

    private var recordButton: some View {
        Button("录音", systemImage: "waveform") {
            Task { await book.prepareRecording() }
        }
        .labelStyle(.titleAndIcon)
        .fontWeight(.semibold)
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .accessibilityLabel("开始录音")
        .accessibilityIdentifier("home.record")
    }

    @ViewBuilder
    private var panel: some View {
        switch book.panel {
        case .history:
            HistoryView(pages: book.pages, deleted: book.deleted, selectedID: book.selectedID,
                        onClose: close, onNew: { book.select(nil) }, onOpen: { book.select($0) },
                        onRename: book.rename, onRemove: { id in Task { await book.move(id, toTrash: true) } },
                        onRestore: { id in Task { await book.move(id, toTrash: false) } },
                        onDeletePermanently: { id in Task { await book.deletePermanently(id) } })
        case .settings:
            SettingsView(language: $book.language, mode: $book.mode, strict: $book.strict, onBack: close)
        case .entry:
            EntryView(text: $book.writing, onCancel: {
                book.writing = ""
                close()
            }, onSubmit: { Task { await book.submitText() } })
        case .record(let url):
            CaptureView(recorder: makeRecorder(url), onFinish: { duration in
                Task { await book.finishRecording(duration: duration) }
            }, onDiscard: { Task { await book.discardRecording() } })
        case .processing:
            ProcessingView(step: book.step, progress: book.progress, onCancel: book.cancelProcessing)
                .presentationDetents([.medium, .large])
                .interactiveDismissDisabled()
        case .editor:
            if let draft = book.proposal {
                PlanEditorView(page: draft, onCancel: close,
                               onSave: { result in Task { await book.accept(result) } })
            }
        case .source(let url):
            if let page = book.current {
                SourceView(page: page, audioURL: url, onBack: close, onCorrect: book.correct,
                           onReorganize: book.process)
            }
        case .print:
            if let page = book.current { PrintView(page: page, onBack: close) }
        case nil:
            EmptyView()
        }
    }

    private func close() { book.closePanel() }
    private func showSource() { Task { await book.showSource() } }
}

private extension View {
    @ViewBuilder
    func daySubtitle(_ text: String) -> some View {
        if #available(iOS 26, *) { navigationSubtitle(text) } else { self }
    }

    func dayError(_ book: DayBook, inPanel: Bool) -> some View {
        let show = Binding(get: { book.message != nil && (book.panel != nil) == inPanel },
                           set: { if !$0 { book.message = nil } })
        return alert(book.errorTitle, isPresented: show) {
            Button("好", role: .cancel) {}
        } message: {
            Text(book.message ?? "")
        }
    }
}
