import SwiftUI

struct FocusView: View {
    let page: JournalPage
    let strict: Bool
    let onSource: () -> Void
    let onEdit: () -> Void
    let onToggle: (UUID) -> Void

    @State private var showLock = false

    private var plan: DayPlan { page.plan }
    private var remaining: Int { plan.focus.count - plan.finishedCount }
    private var locked: Bool { strict && !plan.focusCompleted }
    private var allDone: Bool {
        (!plan.focus.isEmpty || !plan.later.isEmpty) && plan.focusCompleted && plan.later.allSatisfy(\.isDone)
    }

    var body: some View {
        List {
            Section {
                if plan.focus.isEmpty {
                    Text(plan.isEmpty ? "暂无事项" : "暂无优先事项")
                        .foregroundStyle(.secondary)
                } else {
                    tasks(plan.focus, priority: true)
                }
            } header: {
                HStack {
                    Text("优先事项")
                    if !plan.focus.isEmpty {
                        Text("\(plan.finishedCount)/\(plan.focus.count)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("已完成 \(plan.finishedCount) 项，共 \(plan.focus.count) 项")
                    }
                    Spacer()
                    Button("编辑", action: onEdit)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .font(.subheadline)
                        .accessibilityIdentifier("focus.edit")
                }
            }
            if !plan.later.isEmpty {
                Section {
                    tasks(plan.later, priority: false)
                } header: {
                    HStack {
                        Text("其他事项")
                        if locked && plan.later.contains(where: { !$0.isDone }) {
                            Image(systemName: "lock")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("需先完成所有优先事项")
                        }
                    }
                }
            }
            if !plan.notes.isEmpty {
                Section("备注") {
                    ForEach(plan.notes.indices, id: \.self) { index in
                        Text(plan.notes[index]).textSelection(.enabled)
                    }
                }
            } else if plan.focus.isEmpty && plan.later.isEmpty && !plan.summary.isEmpty {
                Section("摘要") { Text(plan.summary).textSelection(.enabled) }
            }
            Section {
                Button(action: onSource) {
                    HStack {
                        if page.audioFilename != nil {
                            Label("录音与原文", systemImage: "waveform")
                            Spacer()
                            if page.duration > 0 {
                                Text(DayFormat.time(page.duration))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Label("查看原文", systemImage: "doc.text")
                        }
                    }
                }
                .accessibilityIdentifier("focus.source")
            }
        }
        .listStyle(.plain)
        .alert("优先事项尚未完成", isPresented: $showLock) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请先完成剩余的 \(remaining) 项优先事项。")
        }
        .sensoryFeedback(.success, trigger: remaining) { old, new in old > 0 && new == 0 && !allDone }
        .sensoryFeedback(.success, trigger: allDone) { old, new in !old && new }
    }

    private func tasks(_ items: [PlanItem], priority: Bool) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            let blocked = !priority && locked && !item.isDone
            Button {
                if blocked { showLock = true } else { onToggle(item.id) }
            } label: {
                Label {
                    Text(item.title)
                        .font(.body)
                        .foregroundStyle(item.isDone || blocked ? .secondary : .primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(Color(uiColor: item.isDone ? .systemBlue : .tertiaryLabel))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.title)
            .accessibilityValue(blocked ? "受限" : (item.isDone ? "已完成" : "未完成"))
            .accessibilityHint(blocked ? "需先完成所有优先事项" : (item.isDone ? "标记为未完成" : "标记为已完成"))
            .accessibilityIdentifier("\(priority ? "focus" : "later").task.\(index)")
        }
    }
}
