import SwiftUI
import UIKit

struct HistoryView: View {
    let pages: [JournalPage]
    let deleted: [JournalPage]
    let selectedID: UUID?
    let onClose: () -> Void
    let onNew: () -> Void
    let onOpen: (UUID) -> Void
    let onRename: (UUID, String) -> Void
    let onRemove: (UUID) -> Void
    let onRestore: (UUID) -> Void
    let onDeletePermanently: (UUID) -> Void

    @State private var path: [HistoryFolder] = []
    @State private var editing: JournalPage?
    @State private var newTitle = ""
    @State private var removing: JournalPage?
    @State private var deletingPermanently: JournalPage?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if pages.isEmpty && deleted.isEmpty {
                    ContentUnavailableView {
                        Label("暂无记录", systemImage: "doc.text")
                    } actions: {
                        Button("新建记录", action: onNew)
                    }
                } else {
                    HistoryList(pages: pages, deletedCount: deleted.count, row: pageRow)
                }
            }
            .navigationTitle("历史记录")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark", action: onClose)
                        .accessibilityIdentifier("history.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("新建记录", systemImage: "square.and.pencil", action: onNew)
                }
            }
            .navigationDestination(for: HistoryFolder.self) { _ in
                HistoryList(pages: deleted, deletedCount: 0, row: deletedRow)
                    .navigationTitle("最近删除")
                    .navigationBarTitleDisplayMode(.large)
                    .alert(
                        "永久删除这条记录？",
                        isPresented: isPresenting($deletingPermanently),
                        presenting: deletingPermanently
                    ) { page in
                        Button("取消", role: .cancel) {}
                            .accessibilityIdentifier("history.cancelDelete")
                        Button("永久删除", role: .destructive) {
                            guard deleted.contains(where: { $0.id == page.id }) else { return }
                            onDeletePermanently(page.id)
                        }
                        .accessibilityIdentifier("history.confirmDelete")
                    } message: { page in
                        Text(page.permanentDeletionMessage)
                    }
            }
        }
        .onChange(of: deleted.isEmpty) {
            if deleted.isEmpty { path.removeAll() }
        }
        .alert("重命名", isPresented: isPresenting($editing), presenting: editing) { page in
            TextField("记录标题", text: $newTitle).accessibilityIdentifier("history.renameField")
            Button("取消", role: .cancel) {}
            Button("保存") {
                onRename(page.id, newTitle.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("移到“最近删除”？", isPresented: isPresenting($removing), presenting: removing) { page in
            Button("取消", role: .cancel) {}
            Button("移到“最近删除”", role: .destructive) { onRemove(page.id) }
        } message: { page in
            Text("可在“最近删除”中恢复“\(page.historyTitle)”。")
        }
    }

    private func isPresenting(_ selection: Binding<JournalPage?>) -> Binding<Bool> {
        Binding(get: { selection.wrappedValue != nil }, set: { if !$0 { selection.wrappedValue = nil } })
    }

    private func pageRow(_ page: JournalPage, details: String) -> some View {
        let selected = selectedID == page.id
        return Button { onOpen(page.id) } label: {
            LabeledContent {
                if let status = page.historyProgress {
                    Text(status).font(.subheadline).monospacedDigit()
                } else {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            } label: {
                Text(page.historyTitle).fontWeight(selected ? .semibold : nil)
                Text(details)
            }
            .foregroundStyle(.primary)
        }
        .accessibilityLabel(page.historyTitle)
        .accessibilityValue("\(details)，\(page.spokenProgress)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("history.open.\(page.id)")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { actions(page) }
        .contextMenu { actions(page) }
        .accessibilityActions { actions(page) }
    }

    private func deletedRow(_ page: JournalPage, details: String) -> some View {
        LabeledContent {
            Button("恢复") { onRestore(page.id) }
                .accessibilityLabel("恢复“\(page.historyTitle)”")
                .accessibilityValue(details)
                .accessibilityActions { permanentDeleteAction(page) }
                .accessibilityIdentifier("history.restore.\(page.id)")
        } label: {
            Text(page.historyTitle)
            Text(details)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            permanentDeleteAction(page)
        }
        .contextMenu {
            Button("恢复", systemImage: "arrow.uturn.backward") { onRestore(page.id) }
            permanentDeleteAction(page)
        }
    }

    private func permanentDeleteAction(_ page: JournalPage) -> some View {
        Button(role: .destructive) { deletingPermanently = page } label: {
            Label("永久删除", systemImage: "trash")
        }
        .accessibilityHint("确认后将永久删除“\(page.historyTitle)”。")
        .accessibilityIdentifier("history.deletePermanently.\(page.id)")
    }

    @ViewBuilder
    private func actions(_ page: JournalPage) -> some View {
        Button(role: .destructive) { removing = page } label: {
            Label("移到“最近删除”", systemImage: "trash")
        }
        Button {
            newTitle = page.historyTitle
            editing = page
        } label: {
            Label("重命名", systemImage: "pencil")
        }
    }
}

private enum HistoryFolder: Hashable { case trash }

private struct HistoryList<Row: View>: View {
    let pages: [JournalPage]
    let deletedCount: Int
    let row: (JournalPage, String) -> Row
    @Environment(\.calendar) private var calendar
    @State private var query = ""
    @State private var results: (query: String, ids: Set<UUID>)?

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = HistorySearch(text: term, pages: pages)
        let searching = !term.isEmpty && results?.query != term
        let matches = pages.filter { term.isEmpty || (!searching && results?.ids.contains($0.id) == true) }
        let groups = Dictionary(grouping: matches.sorted { $0.createdAt > $1.createdAt }) {
            period(for: $0.createdAt)
        }
        List {
            ForEach(Period.allCases, id: \.self) { period in
                if let group = groups[period] {
                    Section(period.rawValue) {
                        ForEach(group) { page in
                            row(page, metadata(page, period: period))
                        }
                    }
                }
            }
            if deletedCount > 0 && term.isEmpty {
                Section {
                    NavigationLink(value: HistoryFolder.trash) {
                        Label("最近删除", systemImage: "trash")
                    }
                    .badge(deletedCount)
                    .accessibilityIdentifier("history.trash")
                }
            }
        }
        .searchable(text: $query, prompt: "搜索记录")
        .background(HistorySearchIdentifier())
        .overlay {
            if searching {
                ProgressView("正在搜索")
            } else if !term.isEmpty && matches.isEmpty {
                ContentUnavailableView {
                    Label("未找到相关记录", systemImage: "magnifyingglass")
                } actions: {
                    Button("清除搜索") { query = "" }
                }
            }
        }
        .task(id: search) {
            guard !search.text.isEmpty else {
                results = nil
                return
            }
            if let ids = try? await search.matchingIDs(), !Task.isCancelled {
                results = (search.text, ids)
            }
        }
        .onChange(of: pages.isEmpty) {
            if pages.isEmpty { query = "" }
        }
    }

    private enum Period: String, CaseIterable { case today = "今天", yesterday = "昨天", older = "更早" }

    private func period(for date: Date) -> Period {
        if calendar.isDateInToday(date) { return .today }
        if calendar.isDateInYesterday(date) { return .yesterday }
        return .older
    }

    private func metadata(_ page: JournalPage, period: Period) -> String {
        let date = page.createdAt
        let day = calendar.isDate(date, equalTo: .now, toGranularity: .year)
            ? date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
            : date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))
        let stamp = period == .older ? day : DayFormat.clock(date)
        if page.kind == .typed { return "\(stamp)　文字" }
        let source = page.kind == .imported ? "导入的录音" : "录音"
        let duration = page.duration > 0 ? " \(DayFormat.time(page.duration))" : ""
        return "\(stamp)　\(source)\(duration)"
    }
}

// SwiftUI's searchable modifier doesn't expose the search field's accessibility identifier.
private struct HistorySearchIdentifier: UIViewControllerRepresentable {
    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            let item = navigationController?.topViewController?.navigationItem
            item?.searchController?.searchBar.searchTextField.accessibilityIdentifier = "history.search"
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
}

private extension JournalPage {
    var historyTitle: String {
        title.isEmpty ? (kind == .typed ? "未命名记录" : "未命名录音") : title
    }

    var permanentDeletionMessage: String {
        let contents = kind == .typed && audioFilename == nil ? "文字和清单" : "录音、文字和清单"
        return "“\(historyTitle)”中的\(contents)将一并删除，无法恢复。"
    }

    var historyProgress: String? {
        switch stage {
        case .pending: return "待转写"
        case .transcribed: return "待整理"
        case .draft: return "待确认"
        case .ready:
            if !plan.focusCompleted { return "\(plan.finishedCount)/\(plan.focus.count)" }
            let remaining = plan.later.lazy.filter { !$0.isDone }.count
            if remaining > 0 { return "剩余 \(remaining) 项" }
            if !plan.focus.isEmpty || !plan.later.isEmpty { return nil }
            if !plan.notes.isEmpty { return "备注" }
            return plan.summary.isEmpty ? "无待办事项" : "摘要"
        }
    }

    var spokenProgress: String {
        guard let status = historyProgress else { return "已完成" }
        guard stage == .ready else { return status }
        if !plan.focusCompleted { return "优先事项已完成 \(status)" }
        if !plan.later.isEmpty { return "其他事项\(status)" }
        return status
    }
}

private struct HistorySearch: Equatable, Sendable {
    let text: String
    let pages: [JournalPage]

    @concurrent
    func matchingIDs() async throws -> Set<UUID> {
        let transform = StringTransform("Traditional-Simplified")
        let variants = Set([
            text,
            text.applyingTransform(transform, reverse: true),
            text.applyingTransform(transform, reverse: false)
        ].compactMap { $0 })
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        func matches(_ value: String) -> Bool {
            variants.contains { value.range(of: $0, options: options, locale: .current) != nil }
        }
        var ids: Set<UUID> = []
        for page in pages {
            try Task.checkCancellation()
            if matches(page.historyTitle) || matches(page.plan.summary) ||
                page.plan.focus.contains(where: { matches($0.title) }) ||
                page.plan.later.contains(where: { matches($0.title) }) ||
                page.plan.notes.contains(where: matches) ||
                matches(page.correction ?? "") || matches(page.original) {
                ids.insert(page.id)
            }
        }
        return ids
    }
}
