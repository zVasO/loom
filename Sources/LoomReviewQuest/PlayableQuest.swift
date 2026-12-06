import Foundation

// What the Quests tab plays: a quest checked against its diff, every code
// card resolved to the real lines (ADR-0027). Built by `QuestValidator`, never
// by hand — no line of code here comes from the quest's JSON.

/// One line of the diff or of an extract, the way the game names it:
/// `file`, the side (R new version, L deleted line) and its number there.
public struct QuestLineKey: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public var file: String
    public var side: QuestSide
    public var number: Int

    public init(file: String, side: QuestSide, number: Int) {
        self.file = file
        self.side = side
        self.number = number
    }

    public static func < (lhs: QuestLineKey, rhs: QuestLineKey) -> Bool {
        (lhs.file, lhs.side.rawValue, lhs.number) < (rhs.file, rhs.side.rawValue, rhs.number)
    }

    public var description: String { "\(file):\(side == .left ? "L" : "")\(number)" }
}

public struct QuestCodeLine: Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case context, addition, deletion }
    public var kind: Kind
    public var old: Int?
    public var new: Int?
    public var text: String

    public init(kind: Kind, old: Int?, new: Int?, text: String) {
        self.kind = kind
        self.old = old
        self.new = new
        self.text = text
    }

    /// The key a click on this line names.
    public func key(file: String) -> QuestLineKey? {
        if let new { return QuestLineKey(file: file, side: .right, number: new) }
        if let old { return QuestLineKey(file: file, side: .left, number: old) }
        return nil
    }
}

/// A card of code: part of a hunk, or an extract of unchanged code.
public struct QuestCodeCard: Equatable, Codable, Sendable, Identifiable {
    public var id: String
    public var file: String
    /// The hunk's number in its file (from 1); nil for an extract.
    public var hunk: Int?
    /// The hunk header (`@@ -6,29 +6,33 @@ …`), or the extract's note.
    public var caption: String
    public var isExtract: Bool
    public var cutBefore: Bool
    public var cutAfter: Bool
    public var lines: [QuestCodeLine]

    public var keys: Set<QuestLineKey> { Set(lines.compactMap { $0.key(file: file) }) }
    public var additions: Int { lines.filter { $0.kind == .addition }.count }
    public var deletions: Int { lines.filter { $0.kind == .deletion }.count }

    /// The card side by side, aligned like the PR diff: a run of deletions
    /// pairs with the run of additions that follows it, row by row (the
    /// longer run overflows one-sided); a context line sits on both sides.
    public var splitRows: [QuestSplitRow] {
        var rows: [QuestSplitRow] = []
        var deletions: [QuestCodeLine] = []
        var additions: [QuestCodeLine] = []

        func flush() {
            for index in 0..<max(deletions.count, additions.count) {
                rows.append(QuestSplitRow(left: index < deletions.count ? deletions[index] : nil,
                                          right: index < additions.count ? additions[index] : nil))
            }
            deletions = []
            additions = []
        }

        for line in lines {
            switch line.kind {
            case .deletion: deletions.append(line)
            case .addition: additions.append(line)
            case .context:
                flush()
                rows.append(QuestSplitRow(left: line, right: line))
            }
        }
        flush()
        return rows
    }
}

/// One row of a card shown side by side: the old line on the left, the new
/// one on the right; nil where a side has nothing to pair.
public struct QuestSplitRow: Equatable, Sendable {
    public var left: QuestCodeLine?
    public var right: QuestCodeLine?

    public init(left: QuestCodeLine?, right: QuestCodeLine?) {
        self.left = left
        self.right = right
    }
}

public struct QuestChoice: Equatable, Codable, Sendable, Identifiable {
    public var id: String
    public var text: String
}

public struct PlayableQuestion: Equatable, Codable, Sendable {
    public var type: QuestQuestionType
    public var prompt: String
    /// The options to pick from; empty for a `line` question.
    public var options: [QuestChoice]
    /// The right option id, for every type but `line`.
    public var answer: String?
    /// The accepted lines, for a `line` question.
    public var lines: Set<QuestLineKey>
    public var explanation: String
    public var severity: QuestSeverity
    public var nature: QuestNature
    /// The quest's hints, vaguest first (at most `QuestScoring.maxHints`);
    /// nil or empty when the quest wrote none — the session is asked then.
    public var hints: [String]? = nil
}

public struct QuestCapsule: Equatable, Codable, Sendable {
    public var id: String
    public var title: String
    public var fact: String
    public var source: String
}

public struct PlayableRound: Equatable, Codable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var hook: String
    public var intro: String
    public var criteria: [String]
    public var cards: [QuestCodeCard]
    /// nil for the "rest of the diff" round, which is read, not answered.
    public var question: PlayableQuestion?
    public var capsule: QuestCapsule?
}

public struct PlayableBoss: Equatable, Codable, Sendable {
    public var title: String
    public var hook: String
    public var intro: String
    public var cards: [QuestCodeCard]
    public var findPrompt: String
    public var lines: Set<QuestLineKey>
    public var severity: QuestSeverity
    public var nature: QuestNature
    public var fixPrompt: String
    public var analysis: String
    public var fix: String
    public var capsule: QuestCapsule?
}

public struct PlayableQuest: Equatable, Codable, Sendable {
    public struct Criterion: Equatable, Codable, Sendable, Identifiable {
        public var id: String
        public var text: String
    }

    public struct Prediction: Equatable, Codable, Sendable {
        public var question: String
        public var options: [QuestChoice]
        public var hot: Set<String>
        public var reveal: String
    }

    public struct QuickItem: Equatable, Codable, Sendable {
        public var file: String
        public var reason: String
        public var additions: Int
        public var deletions: Int
    }

    public struct CoverageItem: Equatable, Codable, Sendable {
        public var criterion: String
        public var status: QuestCoverageStatus
        public var proof: String
    }

    public struct Comment: Equatable, Codable, Sendable, Identifiable {
        public var id: String { "\(key)|\(kind.rawValue)|\(body.hashValue)" }
        public var key: QuestLineKey
        public var kind: QuestCommentKind
        public var body: String
    }

    public var title: String
    public var repo: String
    public var pr: Int?
    public var url: String
    public var author: String
    public var headSHA: String
    public var level: Quest.Meta.Level?
    public var ticketKey: String
    public var ticketURL: String
    public var need: String
    public var needInferred: Bool
    public var criteria: [Criterion]
    public var minutes: Int
    public var prediction: Prediction?
    public var rounds: [PlayableRound]
    public var boss: PlayableBoss?
    public var quick: [QuickItem]
    public var coverage: [CoverageItem]
    public var recommendation: QuestRecommendation
    public var verdictSummary: String
    public var comments: [Comment]
    /// The lines the analysis already flagged: a finding elsewhere is a
    /// "sharp eye" (a defect the analysis missed).
    public var known: Set<QuestLineKey>
    /// Every hunk of the diff, whole, and every extract: what a link to a
    /// line opens when the line is not on screen.
    public var library: [QuestCodeCard]
    public var additions: Int
    public var deletions: Int

    /// The rounds that ask a question, in order.
    public var questionRounds: [PlayableRound] { rounds.filter { $0.question != nil } }
}
