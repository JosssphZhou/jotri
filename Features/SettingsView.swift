import FoundationModels
import SwiftUI

struct SettingsView: View {
    @Binding var language: VoiceLanguage
    @Binding var mode: OrganizeMode
    @Binding var strict: Bool
    let onBack: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("录音与转写") {
                    Picker("转写语言", selection: $language) {
                        Text("中文").tag(VoiceLanguage.chinese)
                        Text("英语").tag(VoiceLanguage.english)
                        Text("自动识别").tag(VoiceLanguage.automatic)
                    }
                    .accessibilityIdentifier("settings.language")
                    LabeledContent("转写方式", value: "离线转写")
                }

                Section {
                    Picker("整理方式", selection: $mode) {
                        Text("自动").tag(OrganizeMode.automatic)
                        Text("规则整理").tag(OrganizeMode.rules)
                    }
                    .accessibilityIdentifier("settings.mode")
                } header: {
                    Text("清单")
                } footer: {
                    Text(modelStatus)
                }

                Section {
                    Toggle("按优先级完成", isOn: $strict)
                        .accessibilityIdentifier("settings.strict")
                } footer: {
                    Text("完成所有优先事项后，才能将其他事项标记为已完成。")
                }

                Section("关于") {
                    NavigationLink("数据与隐私") { PrivacyView() }
                        .accessibilityIdentifier("settings.privacy")
                    NavigationLink("开源许可") { LicensesView() }
                        .accessibilityIdentifier("settings.licenses")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark", action: onBack)
                        .accessibilityIdentifier("settings.done")
                }
            }
        }
    }

    private var modelStatus: String {
        guard mode == .automatic else { return "按关键词和时间整理清单。" }
        let fallback = "将按规则整理清单。"
        guard #available(iOS 26, *) else { return "使用本机模型需要 iOS 26 或更高版本。\(fallback)" }
        switch SystemLanguageModel.default.availability {
        case .available:
            return "优先使用本机模型。无法处理时，自动按规则整理。"
        case .unavailable(.appleIntelligenceNotEnabled):
            return "未开启 Apple 智能。\(fallback)"
        case .unavailable(.modelNotReady):
            return "本机模型尚未就绪。\(fallback)"
        case .unavailable(.deviceNotEligible):
            return "此 iPhone 不支持本机模型。\(fallback)"
        case .unavailable:
            return "本机模型暂不可用。\(fallback)"
        }
    }
}

private struct PrivacyView: View {
    var body: some View {
        List {
            Section("本机处理") {
                Text("录音转写和清单整理均在此 iPhone 上完成。早页不会自动上传记录。")
            }
            Section("记录与恢复") {
                Text("录音、原文、校对稿和清单分别保存在本机。移到“最近删除”的记录仍占用储存空间，可在“历史记录”中恢复或永久删除。")
            }
            Section("备份与分享") {
                Text("记录不包含在 iCloud 云备份中。更换设备或删除 App 前，请在原文页面轻点“分享”，分别保存需要保留的录音、文字和清单。分享或打印时，内容会发送到你选择的位置。")
            }
        }
        .textSelection(.enabled)
        .navigationTitle("数据与隐私")
    }
}

private struct LicensesView: View {
    var body: some View {
        List {
            license("Whisper", resource: "LICENSE-Whisper")
            license("whisper.cpp", resource: "LICENSE-whisper.cpp")
            license("Silero VAD", resource: "LICENSE-Silero")
        }
        .textSelection(.enabled)
        .navigationTitle("开源许可")
    }

    private func license(_ name: String, resource: String) -> some View {
        let text = Bundle.main.url(forResource: resource, withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return Section(name) {
            Text(verbatim: text ?? "无法载入许可文本。")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
