import Foundation

enum InputKind: String, Codable, Sendable {
    case recording, imported, typed
}

enum PageStage: String, Codable, Sendable {
    case pending, transcribed, draft, ready
}

enum PlanEngine: String, Codable, Sendable {
    case rules, model, manual
}

enum OrganizeMode: String, Codable, CaseIterable, Sendable {
    case automatic, rules
}

enum VoiceLanguage: String, Codable, CaseIterable, Sendable {
    case chinese = "zh"
    case english = "en"
    case automatic = "auto"
}

struct PlanItem: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var title: String
    var isDone: Bool

    init(id: UUID = UUID(), title: String, isDone: Bool = false) {
        self.id = id
        self.title = title
        self.isDone = isDone
    }
}

struct DayPlan: Codable, Equatable, Sendable {
    var summary: String
    private(set) var focus: [PlanItem]
    private(set) var later: [PlanItem]
    var notes: [String]
    var engine: PlanEngine

    var focusCompleted: Bool { focus.allSatisfy(\.isDone) }
    var finishedCount: Int { focus.lazy.filter(\.isDone).count }
    var isEmpty: Bool { focus.isEmpty && later.isEmpty && notes.isEmpty && summary.isEmpty }

    init(
        summary: String = "",
        focus: [PlanItem] = [],
        later: [PlanItem] = [],
        notes: [String] = [],
        engine: PlanEngine = .manual
    ) {
        var seen: Set<UUID> = []
        func clean(_ input: [PlanItem]) -> [PlanItem] {
            input.compactMap { item in
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, seen.insert(item.id).inserted else { return nil }
                return PlanItem(id: item.id, title: title, isDone: item.isDone)
            }
        }
        let priorities = clean(focus)
        self.focus = Array(priorities.prefix(3))
        self.later = Array(priorities.dropFirst(3)) + clean(later)
        self.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        self.notes = notes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.engine = engine
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            summary: try values.decode(String.self, forKey: .summary),
            focus: try values.decode([PlanItem].self, forKey: .focus),
            later: try values.decode([PlanItem].self, forKey: .later),
            notes: try values.decode([String].self, forKey: .notes),
            engine: try values.decode(PlanEngine.self, forKey: .engine)
        )
    }

    /// Reuse progress for unchanged tasks only, including moves between the two sections.
    func carryingProgress(from saved: DayPlan) -> DayPlan {
        var byTitle = Dictionary(grouping: (saved.focus + saved.later).reversed(), by: \.title)
        func carry(_ proposed: PlanItem) -> PlanItem {
            byTitle[proposed.title]?.popLast() ?? proposed
        }
        let priorities = focus.map(carry)
        let rest = later.map(carry)
        return DayPlan(summary: summary, focus: priorities, later: rest, notes: notes, engine: engine)
    }

    @discardableResult
    mutating func toggle(_ id: UUID, strict: Bool) -> Bool {
        if let index = focus.firstIndex(where: { $0.id == id }) {
            focus[index].isDone.toggle()
            return true
        }
        guard let index = later.firstIndex(where: { $0.id == id }),
              !strict || focusCompleted || later[index].isDone else { return false }
        later[index].isDone.toggle()
        return true
    }
}

struct JournalPage: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let createdAt: Date
    var title: String
    let kind: InputKind
    var audioFilename: String?
    var duration: TimeInterval
    var original: String
    var correction: String?
    var plan: DayPlan
    var stage: PageStage

    var text: String { correction ?? original }

    static func suggestedTitle(from raw: String) -> String {
        let sentence = raw.split(whereSeparator: { "。！？\n!?".contains($0) })
            .first.map(String.init) ?? raw
        let clean = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "未命名清单" : String(clean.prefix(24))
    }

    static func recordingTitle(at date: Date) -> String {
        "录音 \(DayFormat.clock(date))"
    }

    mutating func setTranscript(_ transcript: String) {
        guard original.isEmpty else { return }
        original = transcript
        guard stage == .pending || stage == .transcribed else { return }
        stage = .transcribed
        if kind == .recording, title == Self.recordingTitle(at: createdAt) {
            title = Self.suggestedTitle(from: transcript)
        }
    }

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        title: String = "",
        kind: InputKind = .typed,
        audioFilename: String? = nil,
        duration: TimeInterval = 0,
        original: String = "",
        correction: String? = nil,
        plan: DayPlan = DayPlan(),
        stage: PageStage = .pending
    ) {
        self.id = id
        self.createdAt = createdAt
        self.title = title
        self.kind = kind
        self.audioFilename = audioFilename
        self.duration = duration
        self.original = original
        self.correction = correction
        self.plan = plan
        self.stage = stage
    }
}

enum DayFormat {
    static func time(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite ? Int(max(0, min(seconds, 999_999_999))) : 0
        let minutes = String(format: "%02d:%02d", (whole / 60) % 60, whole % 60)
        return whole >= 3600 ? "\(whole / 3600):\(minutes)" : minutes
    }

    static func clock(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}
