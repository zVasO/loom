import Foundation

// A review quest (ADR-0027): the content of one game, as the review session
// writes it — the `quest.json` of the user's `review-quest` skill, format 2.
// It carries references (file, hunk, range, extract) and text, never code:
// what is shown comes from the diff or the repository, read by Loom.
// Decoding is lenient on shape (a text is a string or a list of lines,
// a missing field is empty); the validator is strict on meaning.

/// A text field: a string, or a list of lines joined with newlines.
public struct QuestText: Codable, Equatable, Sendable, ExpressibleByStringLiteral {
    public var value: String

    public init(_ value: String) { self.value = value }
    public init(stringLiteral value: String) { self.value = value }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = ""
        } else if let text = try? container.decode(String.self) {
            value = text
        } else if let lines = try? container.decode([String].self) {
            value = lines.joined(separator: "\n")
        } else if let number = try? container.decode(Double.self) {
            value = number == number.rounded() ? String(Int(number)) : String(number)
        } else {
            throw DecodingError.typeMismatch(String.self, .init(
                codingPath: decoder.codingPath, debugDescription: "a text is a string or a list of strings"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    public var isBlank: Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

public enum QuestSide: String, Codable, Sendable, Equatable {
    /// The new version (additions and context).
    case right = "R"
    /// The old version (a deleted line).
    case left = "L"
}

public enum QuestSeverity: String, Codable, Sendable, CaseIterable, Equatable {
    case bloquant, important, mineur, question, info

    /// A defect — what earns points when found.
    public var isDefect: Bool { self == .bloquant || self == .important || self == .mineur }
}

public enum QuestNature: String, Codable, Sendable, CaseIterable, Equatable {
    case fait, risque, gout
}

public enum QuestCoverageStatus: String, Codable, Sendable, CaseIterable, Equatable {
    case couvert, partiel, absent
}

public enum QuestRecommendation: String, Codable, Sendable, CaseIterable, Equatable {
    case approuver, changements, discuter
}

public enum QuestCommentKind: String, Codable, Sendable, CaseIterable, Equatable {
    case bloquant, suggestion, question
    case detail = "détail"
}

public enum QuestQuestionType: String, Codable, Sendable, CaseIterable, Equatable {
    case qcm, output, truefalse, criterion, line
}

public struct Quest: Codable, Equatable, Sendable {
    public var format: Int?
    public var meta: Meta
    public var mission: Mission
    public var prediction: Prediction?
    public var extracts: [Extract]?
    public var rounds: [Round]
    public var boss: Boss?
    public var quick: [QuickFile]?
    public var coverage: [Coverage]?
    public var verdict: Verdict?
    public var comments: [Comment]?

    public struct Meta: Codable, Equatable, Sendable {
        public var title: QuestText?
        public var repo: String?
        public var pr: Int?
        public var url: String?
        public var author: String?
        public var base: String?
        public var head: String?
        public var headSHA: String?
        public var ticket: Ticket?
        public var links: [Link]?
        public var level: Level?

        enum CodingKeys: String, CodingKey {
            case title, repo, pr, url, author, base, head, ticket, links, level
            case headSHA = "head_sha"
        }

        public struct Ticket: Codable, Equatable, Sendable {
            public var key: String?
            public var url: String?
            public var title: String?
        }

        public struct Link: Codable, Equatable, Sendable {
            public var label: String?
            public var url: String?
        }

        public struct Level: Codable, Equatable, Sendable {
            public var index: Int
            public var count: Int
        }
    }

    public struct Mission: Codable, Equatable, Sendable {
        public var need: QuestText?
        public var needInferred: Bool?
        public var criteria: [Criterion]?
        public var minutes: Int?

        enum CodingKeys: String, CodingKey {
            case need, criteria, minutes
            case needInferred = "need_inferred"
        }
    }

    public struct Criterion: Codable, Equatable, Sendable {
        public var id: String?
        public var text: QuestText?
    }

    public struct Option: Codable, Equatable, Sendable {
        public var id: String?
        public var text: QuestText?
    }

    public struct Prediction: Codable, Equatable, Sendable {
        public var question: QuestText?
        public var options: [Option]?
        public var hot: [String]?
        public var reveal: QuestText?
    }

    public struct Extract: Codable, Equatable, Sendable {
        public var id: String?
        public var file: String?
        public var from: Int?
        public var to: Int?
        public var note: QuestText?
    }

    /// One code card to show: a file of the diff (one hunk or all, a range
    /// of the new version), or an extract.
    public struct Show: Codable, Equatable, Sendable {
        public var file: String?
        public var hunk: Int?
        public var range: [Int]?
        public var extract: String?
    }

    public struct LineAnswer: Codable, Equatable, Sendable {
        public var file: String?
        public var lines: [Int]?
        public var side: QuestSide?
    }

    /// The answer of a question: an option id, a criterion id, a boolean
    /// (truefalse) or lines (line).
    public enum Answer: Codable, Equatable, Sendable {
        case id(String)
        case bool(Bool)
        case lines(LineAnswer)

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let flag = try? container.decode(Bool.self) {
                self = .bool(flag)
            } else if let id = try? container.decode(String.self) {
                self = .id(id)
            } else if let lines = try? container.decode(LineAnswer.self) {
                self = .lines(lines)
            } else {
                throw DecodingError.typeMismatch(String.self, .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "an answer is an option id, true/false, or {file, lines, side}"))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .id(let id): try container.encode(id)
            case .bool(let flag): try container.encode(flag)
            case .lines(let lines): try container.encode(lines)
            }
        }
    }

    public struct Question: Codable, Equatable, Sendable {
        public var type: String?
        public var prompt: QuestText?
        public var options: [Option]?
        public var answer: Answer?
        public var explanation: QuestText?
        public var severity: String?
        public var nature: String?
        /// Up to three hints, from the vaguest to the most precise: each one
        /// the reviewer reveals costs part of the round's points.
        public var hints: [QuestText]?
    }

    public struct Round: Codable, Equatable, Sendable {
        public var id: String?
        public var title: QuestText?
        public var hook: QuestText?
        public var intro: QuestText?
        public var show: [Show]?
        public var criteria: [String]?
        public var question: Question?
        public var capsule: String?
    }

    public struct Find: Codable, Equatable, Sendable {
        public var prompt: QuestText?
        public var answer: LineAnswer?
    }

    public struct Boss: Codable, Equatable, Sendable {
        public var title: QuestText?
        public var hook: QuestText?
        public var intro: QuestText?
        public var show: [Show]?
        public var find: Find?
        public var severity: String?
        public var nature: String?
        public var fixPrompt: QuestText?
        public var analysis: QuestText?
        public var fix: QuestText?
        public var capsule: String?

        enum CodingKeys: String, CodingKey {
            case title, hook, intro, show, find, severity, nature, analysis, fix, capsule
            case fixPrompt = "fix_prompt"
        }
    }

    public struct QuickFile: Codable, Equatable, Sendable {
        public var file: String?
        public var reason: QuestText?
    }

    public struct Coverage: Codable, Equatable, Sendable {
        public var criterion: String?
        public var status: String?
        public var proof: QuestText?
    }

    public struct Verdict: Codable, Equatable, Sendable {
        public var recommendation: String?
        public var summary: QuestText?
    }

    public struct Comment: Codable, Equatable, Sendable {
        public var file: String?
        public var line: Int?
        public var side: QuestSide?
        public var kind: String?
        public var body: QuestText?
    }

    /// The format Loom writes and reads; absent in a quest means 1.
    public static let currentFormat = 2
    public static let readableFormats: Set<Int> = [1, 2]

    /// Decodes a quest from its JSON; the decoder's complaint, in one line,
    /// when the shape is wrong.
    public static func decode(_ data: Data) throws -> Quest {
        do {
            return try JSONDecoder().decode(Quest.self, from: data)
        } catch let DecodingError.typeMismatch(_, context),
                let DecodingError.valueNotFound(_, context),
                let DecodingError.dataCorrupted(context) {
            throw QuestDecodingError(path: context.codingPath.map(\.stringValue).joined(separator: "."),
                                     message: context.debugDescription)
        } catch let DecodingError.keyNotFound(key, context) {
            throw QuestDecodingError(path: (context.codingPath.map(\.stringValue) + [key.stringValue])
                                        .joined(separator: "."),
                                     message: "required field missing")
        }
    }
}

public struct QuestDecodingError: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var message: String
    public var description: String { path.isEmpty ? message : "\(path): \(message)" }
}
