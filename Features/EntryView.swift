import SwiftUI

struct EntryView: View {
    @Binding var text: String
    let onCancel: () -> Void
    let onSubmit: () -> Void
    @FocusState private var focused: Bool
    @State private var discard = false

    private var hasContent: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .focused($focused)
                .accessibilityLabel("文字内容")
                .accessibilityIdentifier("entry.text")
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("输入或粘贴文字")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .navigationTitle("输入文字")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", systemImage: "xmark") {
                            if hasContent { discard = true } else { onCancel() }
                        }
                        .accessibilityIdentifier("entry.cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("整理清单", action: onSubmit)
                            .disabled(!hasContent)
                            .accessibilityIdentifier("entry.organize")
                    }
                }
        }
        .task { focused = true }
        .interactiveDismissDisabled(hasContent)
        .confirmationDialog("删除草稿？", isPresented: $discard, titleVisibility: .visible) {
            Button("删除草稿", role: .destructive, action: onCancel)
            Button("继续编辑", role: .cancel) {}
        }
    }
}

struct ProcessingView: View {
    let step: DayBook.Step
    let progress: Double
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if step == .transcribing, progress > 0 {
                    ProgressView(value: progress)
                        .frame(maxWidth: 240)
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.large)
                }
                if step == .transcribing {
                    Text("录音已保存")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .font(.subheadline)
                }
            }
            .padding()
            .navigationTitle(step.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                        .accessibilityIdentifier("process.cancel")
                }
            }
        }
    }
}

struct ResumeView: View {
    let page: JournalPage
    let onResume: () -> Void
    let onSource: () -> Void

    private var action: String {
        switch page.stage {
        case .draft: "确认清单"
        case .pending: "继续转写"
        case .transcribed, .ready: "继续整理"
        }
    }

    var body: some View {
        List {
            Section {
                Button(action, systemImage: page.stage == .draft ? "checklist" : "text.line.first.and.arrowtriangle.forward",
                       action: onResume)
                    .accessibilityIdentifier("resume.continue")
                Button(page.audioFilename == nil ? "查看原文" : "录音与原文",
                       systemImage: page.audioFilename == nil ? "doc.text" : "waveform", action: onSource)
                    .accessibilityIdentifier("resume.source")
            } header: {
                Text(page.title)
                    .textCase(nil)
            } footer: {
                if page.stage == .pending {
                    Text("也可在“录音与原文”中输入文字。")
                }
            }
        }
    }
}
