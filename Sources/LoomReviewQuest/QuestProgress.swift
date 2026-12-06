import Foundation

// Where a reviewer stands in a quest, and what it is worth (ADR-0027).
// Points reward the defects found, weighted by their severity, and a
// confidence that was right — never the number of comments nor the speed.

public enum QuestConfidence: String, Codable, Sendable, CaseIterable, Equatable {
    case bet, fairly, sure

    public var label: String {
        switch self {
        case .bet: "Just a bet"
        case .fairly: "Fairly sure"
        case .sure: "Sure"
        }
    }

    /// The key that picks it in a round.
    public var key: Character {
        switch self {
        case .bet: "p"
        case .fairly: "a"
        case .sure: "s"
        }
    }
}

public struct QuestAnswerRecord: Codable, Equatable, Sendable {
    /// The option picked; nil for a line question or a skip.
    public var choice: String?
    /// The line clicked, for a line question.
    public var line: QuestLineKey?
    public var confidence: QuestConfidence?
    public var correct: Bool
    public var skipped: Bool
    /// A hint was asked of the session before answering: half the points.
    public var hinted: Bool
    /// Hints revealed before answering (0 to 3); nil in records older than hints.
    public var hints: Int?
    public var points: Int
    public var answeredAt: Date

    public init(choice: String?, line: QuestLineKey?, confidence: QuestConfidence?, correct: Bool,
                skipped: Bool, hinted: Bool, hints: Int = 0, points: Int, answeredAt: Date = Date()) {
        self.choice = choice
        self.line = line
        self.confidence = confidence
        self.correct = correct
        self.skipped = skipped
        self.hinted = hinted
        self.hints = hints
        self.points = points
        self.answeredAt = answeredAt
    }
}

/// "I found something else": a line the reviewer flags on their own.
public struct QuestFinding: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var key: QuestLineKey
    public var severity: QuestSeverity
    public var note: String
    /// The analysis had flagged this line already.
    public var inAnalysis: Bool
    /// Kept at the debrief: it becomes a comment, and a sharp eye when the
    /// analysis had missed it.
    public var kept: Bool

    public init(id: UUID = UUID(), key: QuestLineKey, severity: QuestSeverity, note: String,
                inAnalysis: Bool, kept: Bool = true) {
        self.id = id
        self.key = key
        self.severity = severity
        self.note = note
        self.inAnalysis = inAnalysis
        self.kept = kept
    }
}

public struct QuestBossState: Codable, Equatable, Sendable {
    public enum Step: Int, Codable, Sendable, Comparable {
        case find, qualify, fix, analysis
        public static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public var step: Step = .find
    public var tries: Int = 0
    public var found: Bool = false
    public var severity: QuestSeverity?
    public var fix: String = ""

    public init() {}
}

/// A comment of the debrief: the analysis', a finding's, or the boss fix.
public struct QuestDebriefComment: Codable, Equatable, Sendable, Identifiable {
    public enum Origin: String, Codable, Sendable { case analysis, finding, boss, session }
    public var id: String
    public var key: QuestLineKey
    public var kind: QuestCommentKind
    public var body: String
    public var origin: Origin
    public var kept: Bool

    public init(id: String, key: QuestLineKey, kind: QuestCommentKind, body: String,
                origin: Origin, kept: Bool = true) {
        self.id = id
        self.key = key
        self.kind = kind
        self.body = body
        self.origin = origin
        self.kept = kept
    }
}

public struct QuestProgress: Codable, Equatable, Sendable {
    /// The screen on show, an index into `QuestScreen.screens(for:)`.
    public var screen: Int = 0
    /// The furthest screen reached: those before it can be revisited.
    public var reached: Int = 0
    public var prediction: Set<String> = []
    public var predictionConfidence: QuestConfidence?
    public var predictionLocked: Bool = false
    public var answers: [String: QuestAnswerRecord] = [:]
    /// Rounds a hint was asked for, before their answer.
    public var hinted: Set<String> = []
    /// How many of its hints each round revealed, by round id. Optional so
    /// records written before hints still decode.
    public var revealedHints: [String: Int]?
    /// Rounds the session conceded were wrong: they count for nothing.
    public var voided: Set<String> = []
    /// Why the session voided a round, in its words.
    public var voidReasons: [String: String] = [:]
    public var findings: [QuestFinding] = []
    public var boss = QuestBossState()
    public var verdict: QuestRecommendation?
    /// The debrief's comments, built when the debrief first shows.
    public var comments: [QuestDebriefComment] = []
    /// Comments the session added through `loom_quest_note`.
    public var sessionComments: [QuestDebriefComment] = []
    public var published: Bool = false
    public var startedAt: Date?
    public var finishedAt: Date?

    public init() {}

    /// The hints a round revealed so far.
    public func hintCount(_ roundID: String) -> Int { revealedHints?[roundID] ?? 0 }

    /// Reveals the round's next hint, up to `QuestScoring.maxHints`; returns
    /// its number (from 1), or nil when none is left.
    @discardableResult
    public mutating func revealHint(_ roundID: String, available: Int = QuestScoring.maxHints) -> Int? {
        let next = hintCount(roundID) + 1
        guard next <= min(available, QuestScoring.maxHints) else { return nil }
        var revealed = revealedHints ?? [:]
        revealed[roundID] = next
        revealedHints = revealed
        return next
    }
}

// MARK: - Points

public enum QuestScoring {

    /// What a right answer is worth, by the severity of what it is about.
    public static func base(_ severity: QuestSeverity) -> Int {
        switch severity {
        case .info: 10
        case .question, .mineur: 20
        case .important: 40
        case .bloquant: 80
        }
    }

    public static let wrongWhenSure = -10
    public static let sharpEye = 60
    public static let bossFound = 50
    public static let bossQualified = 30
    public static let bossFixWritten = 20
    public static let published = 20
    /// Tries to find the boss's line.
    public static let bossTries = 2

    /// Hints a round can reveal.
    public static let maxHints = 3

    /// The share of a round's gain kept after `hints` hints: each one is more
    /// precise than the last, and costs more (−20 %, −50 %, −80 %).
    public static func hintFactor(_ hints: Int) -> Double {
        switch hints {
        case ..<1: 1
        case 1: 0.8
        case 2: 0.5
        default: 0.2
        }
    }

    /// What a right answer is still worth after `hints` hints, before the
    /// confidence bonus: what the round shows as its stake.
    public static func stake(_ severity: QuestSeverity, hints: Int) -> Int {
        Int((Double(base(severity)) * hintFactor(hints)).rounded())
    }

    /// The points of one answer. A skip is worth nothing; every hint revealed
    /// cuts the gain (`hintFactor`), asking the session halves it. A wrong
    /// answer costs the same, hints or not.
    public static func points(severity: QuestSeverity, correct: Bool, skipped: Bool,
                              confidence: QuestConfidence?, hinted: Bool, hints: Int = 0) -> Int {
        if skipped { return 0 }
        guard correct else { return confidence == .sure ? wrongWhenSure : 0 }
        var gain = Double(base(severity))
        if confidence == .sure { gain *= 1.5 }
        gain *= hintFactor(hints)
        if hinted { gain /= 2 }
        return Int(gain.rounded())
    }

    /// Whether an answer is right: an option id, or a line among the accepted.
    public static func isCorrect(_ question: PlayableQuestion, choice: String?, line: QuestLineKey?) -> Bool {
        if question.type == .line {
            guard let line else { return false }
            return question.lines.contains(line)
        }
        return choice != nil && choice == question.answer
    }

    public struct Tally: Equatable, Sendable {
        public var answers = 0
        public var sharpEyes = 0
        public var boss = 0
        public var publication = 0
        public var total: Int { answers + sharpEyes + boss + publication }
        /// Defects found, by severity: the right answers to defect rounds, the boss, the sharp eyes.
        public var defects: [QuestSeverity: Int] = [:]
    }

    public static func tally(_ quest: PlayableQuest, _ progress: QuestProgress) -> Tally {
        var tally = Tally()
        for round in quest.rounds {
            guard let question = round.question, let answer = progress.answers[round.id],
                  !progress.voided.contains(round.id) else { continue }
            tally.answers += answer.points
            if answer.correct && !answer.skipped && question.severity.isDefect {
                tally.defects[question.severity, default: 0] += 1
            }
        }
        for finding in progress.findings where finding.kept && !finding.inAnalysis {
            tally.sharpEyes += sharpEye
            tally.defects[finding.severity, default: 0] += finding.severity.isDefect ? 1 : 0
        }
        if let boss = quest.boss {
            let state = progress.boss
            if state.found {
                tally.boss += bossFound
                tally.defects[boss.severity, default: 0] += 1
            }
            if state.severity == boss.severity { tally.boss += bossQualified }
            if !state.fix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { tally.boss += bossFixWritten }
        }
        if progress.published { tally.publication = published }
        return tally
    }

    /// Right answers per confidence: how well the reviewer knows what they know.
    public static func calibration(_ quest: PlayableQuest, _ progress: QuestProgress)
        -> [QuestConfidence: (right: Int, total: Int)] {
        var result: [QuestConfidence: (right: Int, total: Int)] = [:]
        for round in quest.rounds where round.question != nil && !progress.voided.contains(round.id) {
            guard let answer = progress.answers[round.id], !answer.skipped,
                  let confidence = answer.confidence else { continue }
            let current = result[confidence] ?? (0, 0)
            result[confidence] = (current.right + (answer.correct ? 1 : 0), current.total + 1)
        }
        return result
    }
}

// MARK: - The screens of a quest

public enum QuestScreen: Equatable, Sendable {
    case mission
    case prediction
    case round(Int)
    case boss
    case quick
    case verdict
    case debrief

    /// The screens of a quest, in the order they are played.
    public static func screens(for quest: PlayableQuest) -> [QuestScreen] {
        var screens: [QuestScreen] = [.mission]
        if quest.prediction != nil { screens.append(.prediction) }
        screens += quest.rounds.indices.map { .round($0) }
        if quest.boss != nil { screens.append(.boss) }
        if !quest.quick.isEmpty { screens.append(.quick) }
        screens += [.verdict, .debrief]
        return screens
    }
}
