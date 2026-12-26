import Foundation
import Observation

@MainActor @Observable
final class DayBook {
    enum Panel: Equatable {
        case history, settings, entry, record(URL), processing, editor, source(URL?), print
    }

    enum Step: String {
        case copying = "正在导入音频"
        case transcribing = "正在转写"
        case organizing = "正在整理清单"
    }

    var panel: Panel?
    var message: String?
    private(set) var errorTitle = "操作失败"
    var language: VoiceLanguage { didSet { preferences.set(language.rawValue, forKey: "voiceLanguage") } }
    var mode: OrganizeMode { didSet { preferences.set(mode.rawValue, forKey: "organizeMode") } }
    var strict: Bool { didSet { preferences.set(strict, forKey: "strict") } }
    var writing = "" { didSet { if loaded, draftLoaded, oldValue != writing { scheduleDraftSave() } } }
    private(set) var loaded = false
    private var draftLoaded = false
    private(set) var saving = false
    private(set) var pages: [JournalPage] = []
    private(set) var deleted: [JournalPage] = []
    private(set) var selectedID: UUID? {
        didSet { preferences.set(selectedID?.uuidString ?? "", forKey: "selectedPage") }
    }
    private(set) var step: Step = .organizing
    private(set) var progress: Double = 0
    private(set) var proposal: JournalPage?
    private(set) var recording: JournalPage?
    let isolation: String?
    private let store: PageStore
    private let preferences: UserDefaults
    private let transcriber: WhisperTranscriber
    private let organizer = PlanOrganizer()
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var generation: UUID?
    @ObservationIgnored private var changes: Task<Void, Never>?
    @ObservationIgnored private var draftUpdate: Task<Void, Never>?

    var current: JournalPage? { pages.first { $0.id == selectedID } }
    var canSaveEntry: Bool { !writing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    init(store: PageStore = PageStore(), preferences: UserDefaults = .standard,
         transcriber: WhisperTranscriber = WhisperTranscriber(), isolation: String? = nil) {
        self.store = store
        self.preferences = preferences
        self.transcriber = transcriber
        self.isolation = isolation
        language = VoiceLanguage(rawValue: preferences.string(forKey: "voiceLanguage") ?? "") ?? .chinese
        mode = OrganizeMode(rawValue: preferences.string(forKey: "organizeMode") ?? "") ??
            (isolation == nil ? .automatic : .rules)
        strict = preferences.object(forKey: "strict") as? Bool ?? true
    }

    static func make() -> DayBook {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-DayPageUITest"), index + 1 < args.count,
           let id = UUID(uuidString: args[index + 1]) {
            let key = "DayPageUITest-\(id.uuidString)"
            guard let prefs = UserDefaults(suiteName: key) else { preconditionFailure("无法创建独立测试目录") }
            return DayBook(store: PageStore(root: URL.applicationSupportDirectory.appending(path: key)),
                           preferences: prefs, isolation: key)
        }
        #endif
        return DayBook()
    }

    func start() async {
        guard !loaded else { return }
        await loadDraft()
        do {
            pages = try await store.load()
            let last = preferences.string(forKey: "selectedPage")
            if let id = last.flatMap(UUID.init(uuidString:)),
               let item = find(id), Calendar.current.isDateInToday(item.createdAt) {
                selectedID = id
            } else if last != "" {
                selectedID = pages.first(where: { Calendar.current.isDateInToday($0.createdAt) })?.id
            }
            // A partial recording may have survived termination before a selection was saved.
            if let page = pages.first, page.stage != .ready, Calendar.current.isDateInToday(page.createdAt),
               page.id.uuidString == preferences.string(forKey: "inProgress") {
                selectedID = page.id
            }
        } catch { report(error, title: "无法加载记录") }
        do { deleted = try await store.trashed() }
        catch { report(error, title: "无法加载“最近删除”") }
        loaded = true
    }

    private func loadDraft() async {
        do {
            writing = try await store.unfinishedText()
            draftLoaded = true
        } catch { report(error, title: "无法读取草稿") }
    }

    func openEntry() async {
        if !draftLoaded { await loadDraft() }
        guard draftLoaded, panel == nil, !saving, generation == nil else { return }
        panel = .entry
    }

    func closePanel() {
        if panel == .editor { proposal = nil }
        panel = nil
    }

    func select(_ id: UUID?) {
        if generation != nil { cancelProcessing() }
        selectedID = id
        proposal = nil
        panel = nil
        preferences.removeObject(forKey: "inProgress")
    }

    func submitText() async {
        guard draftLoaded, canSaveEntry, !saving, generation == nil else { return }
        let page = JournalPage(title: JournalPage.suggestedTitle(from: writing), kind: .typed,
                               original: writing, stage: .transcribed)
        saving = true
        defer { saving = false }
        do {
            try await store.save(page)
            writing = ""
            await flushDraft()
            insert(page)
            selectedID = page.id
            process()
        } catch { report(error, title: "无法保存文字") }
    }

    func prepareRecording() async {
        guard !saving, generation == nil, recording == nil else { return }
        saving = true
        defer { saving = false }
        do {
            let result = try await store.createRecording()
            recording = result.page
            preferences.set(result.page.id.uuidString, forKey: "inProgress")
            panel = .record(result.url)
        } catch { report(error, title: "无法开始录音") }
    }

    func finishRecording(duration: TimeInterval) async {
        guard var page = recording, !saving else { return }
        recording = nil
        saving = true
        defer { saving = false }
        page.duration = duration
        insert(page)
        selectedID = page.id
        preferences.removeObject(forKey: "inProgress")
        do {
            try await store.save(page)
            process()
        } catch {
            panel = nil
            report(error, title: "无法保存录音")
        }
    }

    func discardRecording() async {
        guard let page = recording else { return }
        recording = nil
        preferences.removeObject(forKey: "inProgress")
        panel = nil
        do {
            try await store.remove(page)
            deleted = try await store.trashed()
        } catch { report(error, title: "无法删除录音") }
    }

    func importAudio(_ url: URL) {
        guard generation == nil, !saving else { return }
        let token = begin(.copying)
        worker = Task { [weak self, store] in
            do {
                let page = try await store.importAudio(from: url)
                guard let self else { return }
                self.insert(page)
                guard self.generation == token else { return }
                self.selectedID = page.id
                try await self.makePlan(page, token: token)
            } catch { self?.failed(error, token: token) }
        }
    }

    func process() {
        guard let page = current, generation == nil else { return }
        let token = begin(page.text.isEmpty ? .transcribing : .organizing)
        worker = Task { [weak self] in
            do {
                await self?.changes?.value
                guard let self, self.generation == token else { return }
                guard let active = self.current, active.id == page.id else {
                    self.cancelProcessing()
                    return
                }
                try await self.makePlan(active, token: token)
            } catch { self?.failed(error, token: token) }
        }
    }

    func cancelProcessing() {
        generation = nil
        worker?.cancel()
        worker = nil
        panel = nil
    }

    func showSource() async {
        guard let page = current else { return }
        let url = await store.audioURL(for: page)
        guard selectedID == page.id else { return }
        panel = .source(url)
    }

    func edit() {
        proposal = current
        panel = .editor
    }

    func accept(_ plan: DayPlan) async {
        guard panel == .editor, var page = proposal, page.id == selectedID, !saving, !plan.isEmpty else { return }
        saving = true
        defer { saving = false }
        await changes?.value
        page.plan = plan
        page.stage = .ready
        do {
            try await store.save(page)
            insert(page)
            select(page.id)
        } catch { report(error, title: "无法保存清单") }
    }

    func toggle(_ item: UUID) {
        guard var page = current, page.stage == .ready, page.plan.toggle(item, strict: strict) else { return }
        update(page)
    }

    func correct(_ text: String?) {
        guard var page = current else { return }
        page.correction = text == page.original ? nil : text
        if page.stage == .pending && !page.text.isEmpty { page.stage = .transcribed }
        if page.stage == .transcribed && page.text.isEmpty { page.stage = .pending }
        update(page)
    }

    func rename(_ id: UUID, _ title: String) {
        guard var page = find(id), !title.isEmpty else { return }
        page.title = title
        update(page)
    }

    func move(_ id: UUID, toTrash: Bool) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        await changes?.value
        do {
            if toTrash, let page = find(id) {
                try await store.remove(page)
                pages.removeAll { $0.id == id }
                if selectedID == id { selectedID = nil }
                deleted.insert(page, at: 0)
            } else if !toTrash, let page = deleted.first(where: { $0.id == id }) {
                try await store.restore(page)
                deleted.removeAll { $0.id == id }
                insert(page)
            }
        } catch { report(error, title: toTrash ? "无法移到“最近删除”" : "无法恢复记录") }
    }

    func deletePermanently(_ id: UUID) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        await changes?.value
        guard let page = deleted.first(where: { $0.id == id }) else { return }
        do {
            try await store.deletePermanently(page)
            deleted.removeAll { $0.id == id }
        } catch { report(error, title: "无法永久删除记录") }
    }

    private func scheduleDraftSave() {
        draftUpdate?.cancel()
        let text = writing
        draftUpdate = Task { [weak self, store] in
            do {
                if !text.isEmpty { try await Task.sleep(for: .milliseconds(420)) }
                try Task.checkCancellation()
                try await store.saveUnfinishedText(text)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.report(error, title: "无法保存草稿")
            }
        }
    }

    func flushDraft() async {
        guard loaded, draftUpdate != nil else { return }
        draftUpdate?.cancel()
        draftUpdate = nil
        do { try await store.saveUnfinishedText(writing) }
        catch { report(error, title: "无法保存草稿") }
    }

    func waitForChanges() async { await changes?.value }
    func waitForProcessing() async { await worker?.value }

    private func begin(_ stage: Step) -> UUID {
        let token = UUID()
        generation = token
        progress = 0
        step = stage
        panel = .processing
        return token
    }

    private func makePlan(_ input: JournalPage, token: UUID) async throws {
        var page = input
        if page.text.isEmpty {
            step = .transcribing
            guard let audio = await store.audioURL(for: page) else { throw DayBookError.missingAudio }
            try Task.checkCancellation()
            let output = try await transcriber.transcribe(url: audio, language: language) { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.progress = max(self.progress, min(1, fraction))
                }
            }
            try Task.checkCancellation()
            page.setTranscript(output)
            try await checkpoint(page)
        }
        try Task.checkCancellation()
        step = .organizing
        let plan = try await organizer.organize(page.text, mode: mode)
        try Task.checkCancellation()
        guard !plan.isEmpty else { throw DayBookError.emptyResult }
        page.plan = plan.carryingProgress(from: input.plan)
        // Persist the first draft only. A reorganization is provisional until confirmation.
        if input.stage == .pending || input.stage == .transcribed {
            page.stage = .draft
            try await checkpoint(page)
        }
        guard generation == token else { return }
        proposal = page
        generation = nil
        worker = nil
        panel = .editor
    }

    private func checkpoint(_ page: JournalPage) async throws {
        try Task.checkCancellation()
        try await store.save(page)
        if let old = find(page.id),
           old.original.isEmpty || (old.stage != .ready && old.title == page.title) {
            insert(page)
        }
        try Task.checkCancellation()
    }

    private func failed(_ error: Error, token: UUID) {
        guard generation == token else { return }
        generation = nil
        worker = nil
        panel = nil
        guard !(error is CancellationError) else { return }
        switch step {
        case .copying: report(error, title: "无法导入音频")
        case .transcribing: report(error, title: "无法转写录音")
        case .organizing: report(error, title: "无法生成清单")
        }
    }

    func report(_ error: Error, title: String) {
        errorTitle = title
        switch error {
        case let error as PageStore.StoreError: message = error.errorDescription
        case let error as WhisperFailure: message = error.errorDescription
        case let error as DayBookError: message = error.errorDescription
        case let error as CocoaError where error.code == .fileWriteOutOfSpace:
            message = "iPhone 储存空间不足。请释放空间后重试。"
        case let error as CocoaError where error.code == .fileReadNoPermission || error.code == .fileWriteNoPermission:
            message = "无权访问此文件。请检查文件权限后重试。"
        case let error as CocoaError where error.code == .fileReadNoSuchFile:
            message = "找不到文件。请确认文件位置后重试。"
        default: message = "请稍后重试。"
        }
    }

    private func insert(_ page: JournalPage) {
        if let index = pages.firstIndex(where: { $0.id == page.id }) { pages[index] = page }
        else {
            let index = pages.firstIndex { $0.createdAt < page.createdAt } ?? pages.endIndex
            pages.insert(page, at: index)
        }
    }

    private func find(_ id: UUID) -> JournalPage? { pages.first { $0.id == id } }

    // Display a tap immediately and commit in the same order, even during rapid toggles.
    private func update(_ page: JournalPage) {
        guard let original = find(page.id) else { return }
        insert(page)
        let previous = changes
        changes = Task { [weak self, store] in
            await previous?.value
            do { try await store.save(page) }
            catch {
                guard let self else { return }
                if self.find(page.id) == page {
                    let saved = try? await store.load().first { $0.id == page.id }
                    if self.find(page.id) == page { self.insert(saved ?? original) }
                }
                self.report(error, title: "无法保存更改")
            }
        }
    }
}

private enum DayBookError: LocalizedError {
    case missingAudio, emptyResult

    var errorDescription: String? {
        switch self {
        case .missingAudio: "找不到录音文件。请重新导入音频，或手动输入文字。"
        case .emptyResult: "未识别到有效内容。请检查原文后重试。"
        }
    }
}
