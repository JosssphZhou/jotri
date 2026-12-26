import SwiftUI

private enum PlanSection: String, CaseIterable, Identifiable {
    case focus = "优先事项"
    case later = "其他事项"
    case notes = "备注"

    var id: Self { self }
}

private struct PlanDraft: Equatable {
    private var groups: [PlanSection: [PlanItem]]

    init(_ plan: DayPlan) {
        groups = [
            .focus: plan.focus,
            .later: plan.later,
            .notes: plan.notes.map { PlanItem(title: $0) }
        ]
    }

    subscript(_ group: PlanSection) -> [PlanItem] { groups[group] ?? [] }

    func output(from plan: DayPlan) -> DayPlan {
        DayPlan(
            summary: plan.summary, focus: self[.focus], later: self[.later],
            notes: self[.notes].map(\.title), engine: plan.engine
        )
    }

    func position(of id: UUID) -> (group: PlanSection, index: Int)? {
        for group in PlanSection.allCases {
            if let index = self[group].firstIndex(where: { $0.id == id }) { return (group, index) }
        }
        return nil
    }

    mutating func remove(_ id: UUID) {
        guard let source = position(of: id) else { return }
        groups[source.group]?.remove(at: source.index)
    }

    mutating func move(in group: PlanSection, from indices: IndexSet, to offset: Int) {
        groups[group]?.move(fromOffsets: indices, toOffset: offset)
    }

    mutating func put(_ item: PlanItem, in target: PlanSection, at offset: Int? = nil, replacing id: UUID? = nil) {
        let source = position(of: item.id)
        if target == .focus && source?.group != .focus && self[.focus].count >= 3 {
            guard let displaced = self[.focus].firstIndex(where: { $0.id == id }) else { return }
            let old = self[.focus][displaced]
            if let source, source.group == .later {
                groups[.later]?[source.index] = old
            } else {
                remove(item.id)
                groups[.later]?.insert(old, at: 0)
            }
            groups[.focus]?[displaced] = item
            return
        }
        remove(item.id)
        let count = self[target].count
        let destination = offset ?? (source?.group == target ? source?.index : nil) ?? count
        groups[target]?.insert(item, at: min(count, max(0, destination)))
    }
}

private struct EntryRequest: Identifiable {
    let item: PlanItem
    let initialGroup: PlanSection
    let isNew: Bool
    var id: UUID { item.id }
}

struct PlanEditorView: View {
    let page: JournalPage
    let onCancel: () -> Void
    let onSave: (DayPlan) -> Void

    @State private var draft: PlanDraft
    @State private var undo: [PlanDraft] = []
    @State private var entry: EntryRequest?
    @State private var promotion: PlanItem?
    @State private var discard = false
    @State private var editMode = EditMode.inactive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(page: JournalPage, onCancel: @escaping () -> Void, onSave: @escaping (DayPlan) -> Void) {
        self.page = page
        self.onCancel = onCancel
        self.onSave = onSave
        _draft = State(initialValue: PlanDraft(page.plan))
    }

    private var plan: DayPlan { draft.output(from: page.plan) }
    private var isDirty: Bool { plan != page.plan }

    var body: some View {
        NavigationStack {
            List {
                ForEach(PlanSection.allCases) { group in
                    if group == .focus || !draft[group].isEmpty {
                        section(group)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(page.stage == .draft ? "确认清单" : "编辑清单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if isDirty { discard = true } else { onCancel() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(page.stage == .draft ? "生成清单" : "保存") { onSave(plan) }
                        .disabled(plan.isEmpty)
                        .accessibilityIdentifier("editor.save")
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    EditButton()
                    Spacer()
                    Button("撤销", systemImage: "arrow.uturn.backward") {
                        guard let previous = undo.popLast() else { return }
                        withAnimation(animation) { draft = previous }
                    }
                    .disabled(undo.isEmpty)
                    .keyboardShortcut("z", modifiers: .command)
                    .accessibilityIdentifier("editor.undo")
                    Spacer()
                    Button("添加事项", systemImage: "plus") {
                        add(in: draft[.focus].count < 3 ? .focus : .later)
                    }
                    .keyboardShortcut("n", modifiers: .command)
                    .accessibilityIdentifier("editor.add")
                }
            }
            .environment(\.editMode, $editMode)
        }
        .interactiveDismissDisabled(isDirty)
        .sheet(item: $entry) { request in
            EntrySheet(request: request, focus: draft[.focus]) { updated, group, replacement in
                change { $0.put(updated, in: group, replacing: replacement) }
                entry = nil
            } onDelete: {
                change { $0.remove(request.id) }
                entry = nil
            }
        }
        .confirmationDialog("放弃对清单的更改？", isPresented: $discard, titleVisibility: .visible) {
            Button("放弃更改", role: .destructive, action: onCancel)
            Button("继续编辑", role: .cancel) {}
        }
        .confirmationDialog(
            "替换优先事项",
            isPresented: Binding(get: { promotion != nil }, set: { if !$0 { promotion = nil } }),
            titleVisibility: .visible, presenting: promotion
        ) { item in
            ForEach(draft[.focus]) { displaced in
                Button(displaced.title) { change { $0.put(item, in: .focus, replacing: displaced.id) } }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("最多可设置 3 项优先事项。所选事项将移至“其他事项”。")
        }
    }

    private var animation: Animation? { reduceMotion ? nil : .default }

    private func add(in group: PlanSection) {
        entry = EntryRequest(item: PlanItem(title: ""), initialGroup: group, isNew: true)
    }

    private func change(_ edit: (inout PlanDraft) -> Void) {
        var updated = draft
        edit(&updated)
        guard updated != draft else { return }
        if undo.count >= 50 { undo.removeFirst() }
        undo.append(draft)
        withAnimation(animation) { draft = updated }
    }

    private func move(_ item: PlanItem, to group: PlanSection) {
        if group == .focus, draft[.focus].count >= 3 {
            promotion = item
        } else {
            change { $0.put(item, in: group) }
        }
    }

    private func section(_ group: PlanSection) -> some View {
        let items = draft[group]
        return Section {
            if items.isEmpty {
                Button("添加优先事项", systemImage: "plus.circle") { add(in: group) }
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                row(item, in: group, index: index)
            }
            .onMove { offsets, destination in
                change { $0.move(in: group, from: offsets, to: destination) }
            }
            .onDelete { offsets in
                change { draft in
                    for index in offsets { draft.remove(items[index].id) }
                }
            }
        } header: {
            HStack {
                Text(group.rawValue)
                if group == .focus {
                    Spacer()
                    Text("\(items.count)/3")
                        .monospacedDigit()
                        .accessibilityLabel("已选 \(items.count) 项，最多 3 项")
                }
            }
        }
    }

    private func row(_ item: PlanItem, in group: PlanSection, index: Int) -> some View {
        let priority = group == .focus
        return HStack {
            if group != .notes && !editMode.isEditing {
                Button {
                    move(item, to: priority ? .later : .focus)
                } label: {
                    Image(systemName: priority ? "\(index + 1).circle.fill" : "plus.circle")
                        .font(.title2)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(priority ? "第 \(index + 1) 项，移至“其他事项”" : "移至“优先事项”")
                .accessibilityValue(item.title)
                .accessibilityIdentifier("editor.priority.\(priority ? "focus" : "later").\(index)")
            }
            Button {
                entry = EntryRequest(item: item, initialGroup: group, isNew: false)
            } label: {
                Text(item.title)
                    .foregroundStyle(item.isDone && group != .notes ? .secondary : .primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑“\(item.title)”")
        }
        .contextMenu {
            ForEach(PlanSection.allCases.filter { $0 != group }) { destination in
                Button("移至“\(destination.rawValue)”") { move(item, to: destination) }
            }
            Button("删除", systemImage: "trash", role: .destructive) { change { $0.remove(item.id) } }
        }
    }
}

private struct EntrySheet: View {
    let request: EntryRequest
    let focus: [PlanItem]
    let onApply: (PlanItem, PlanSection, UUID?) -> Void
    let onDelete: () -> Void
    @State private var title: String
    @State private var group: PlanSection
    @State private var replacement: UUID?
    @State private var discard = false
    @State private var deleting = false
    @FocusState private var writing: Bool
    @Environment(\.dismiss) private var dismiss

    init(
        request: EntryRequest, focus: [PlanItem],
        onApply: @escaping (PlanItem, PlanSection, UUID?) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.request = request
        self.focus = focus
        self.onApply = onApply
        self.onDelete = onDelete
        _title = State(initialValue: request.item.title)
        _group = State(initialValue: request.initialGroup)
    }

    private var requiresSwap: Bool {
        group == .focus && focus.count == 3 && request.initialGroup != .focus
    }

    private var cleaned: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var modified: Bool { title != request.item.title || group != request.initialGroup }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(group == .notes ? "备注内容" : "事项名称", text: $title, axis: .vertical)
                        .lineLimit(1...8)
                        .focused($writing)
                        .accessibilityIdentifier("editor.text")
                    Picker("分组", selection: $group) {
                        ForEach(PlanSection.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .onChange(of: group) { _, _ in writing = false }
                }
                if requiresSwap {
                    Section("选择要移至“其他事项”的优先事项") {
                        ForEach(focus) { item in
                            Button {
                                replacement = item.id
                            } label: {
                                HStack {
                                    Text(item.title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                    Spacer()
                                    if replacement == item.id { Image(systemName: "checkmark") }
                                }
                            }
                            .accessibilityAddTraits(replacement == item.id ? .isSelected : [])
                        }
                    }
                }
                if !request.isNew {
                    Button(request.initialGroup == .notes ? "删除备注" : "删除事项", role: .destructive) { deleting = true }
                        .confirmationDialog(
                            request.initialGroup == .notes ? "删除此备注？" : "删除此事项？",
                            isPresented: $deleting, titleVisibility: .visible
                        ) {
                            Button("删除", role: .destructive, action: onDelete)
                            Button("取消", role: .cancel) {}
                        }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(group == .notes
                ? (request.isNew ? "添加备注" : "编辑备注")
                : (request.isNew ? "添加事项" : "编辑事项"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if modified { discard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(request.isNew ? "添加" : "完成") {
                        var item = request.item
                        item.title = cleaned
                        onApply(item, group, requiresSwap ? replacement : nil)
                    }
                    .disabled(cleaned.isEmpty || (requiresSwap && replacement == nil))
                    .accessibilityIdentifier("editor.apply")
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(modified)
        .onAppear { writing = true }
        .confirmationDialog("放弃未保存的更改？", isPresented: $discard, titleVisibility: .visible) {
            Button("放弃更改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
    }
}
