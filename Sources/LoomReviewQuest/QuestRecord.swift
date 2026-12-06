import Foundation

// What Loom keeps of a PR's quest (ADR-0027): its state, the session that
// prepared it, the levels it was handed and where the reviewer stands in
// each. One record per pull request; kept on disk by `QuestStore`.

public struct QuestLevel: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { index }
    /// From 1; a PR under ~400 changed lines has one level.
    public var index: Int
    public var quest: PlayableQuest
    public var progress: QuestProgress
    public var warnings: [String]

    public init(index: Int, quest: PlayableQuest, progress: QuestProgress = QuestProgress(), warnings: [String] = []) {
        self.index = index
        self.quest = quest
        self.progress = progress
        self.warnings = warnings
    }

    public var isFinished: Bool { progress.finishedAt != nil }
    public var points: Int { QuestScoring.tally(quest, progress).total }
}

public struct QuestRecord: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// The session studies the PR and writes the quest.
        case preparing
        /// At least one level is playable.
        case ready
        /// The reviewer published the review.
        case published
        /// The PR moved past the head the quest was written on.
        case stale
        /// The preparation could not start (the reason is in `problem`).
        case failed
    }

    /// `<project uuid>#<number>`.
    public var id: String
    public var projectID: UUID
    public var number: Int
    public var title: String
    public var repo: String
    public var url: String
    public var baseBranch: String
    /// The head the diff below ends at.
    public var headSHA: String
    /// The diff every level is numbered against.
    public var diff: String
    public var sessionID: UUID?
    public var state: State
    public var problem: String?
    /// The last refusal, as the session read it.
    public var lastReport: QuestReport?
    public var levels: [QuestLevel]
    public var createdAt: Date
    public var updatedAt: Date
    /// When the reviewer closed the quest: it leaves the board's list, its
    /// points stay in the season. nil while it is in play.
    public var archivedAt: Date?

    public var isArchived: Bool { archivedAt != nil }

    public init(projectID: UUID, number: Int, title: String, repo: String, url: String, baseBranch: String,
                headSHA: String = "", diff: String = "", sessionID: UUID? = nil, state: State = .preparing,
                now: Date = Date()) {
        self.id = Self.key(projectID, number)
        self.projectID = projectID
        self.number = number
        self.title = title
        self.repo = repo
        self.url = url
        self.baseBranch = baseBranch
        self.headSHA = headSHA
        self.diff = diff
        self.sessionID = sessionID
        self.state = state
        self.levels = []
        self.createdAt = now
        self.updatedAt = now
    }

    public static func key(_ projectID: UUID, _ number: Int) -> String { "\(projectID.uuidString)#\(number)" }

    /// The level to play: the first not finished, else the last.
    public var currentLevel: QuestLevel? {
        levels.first { !$0.isFinished } ?? levels.last
    }

    public var points: Int { levels.reduce(0) { $0 + $1.points } }

    /// A level handed again replaces the one of the same index, progress reset.
    public mutating func accept(_ quest: PlayableQuest, warnings: [String], now: Date = Date()) {
        let index = quest.level?.index ?? 1
        levels.removeAll { $0.index == index }
        levels.append(QuestLevel(index: index, quest: quest, warnings: warnings))
        levels.sort { $0.index < $1.index }
        state = .ready
        lastReport = nil
        problem = nil
        updatedAt = now
    }
}

/// The records on disk: one JSON file, rewritten whole. Disposable — a lost
/// file costs the progress of games, never a review on GitHub.
public struct QuestStore: Sendable {
    public let url: URL

    public init(directory: URL) {
        url = directory.appendingPathComponent("review-quests.json")
    }

    public func load() -> [String: QuestRecord] {
        guard let data = try? Data(contentsOf: url),
              let records = try? Self.decoder.decode([QuestRecord].self, from: data) else { return [:] }
        return Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func save(_ records: [String: QuestRecord]) {
        let sorted = records.values.sorted { $0.createdAt < $1.createdAt }
        guard let data = try? Self.encoder.encode(sorted) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// The month's points, across every quest: the season of the Quests tab.
public struct QuestSeason: Equatable, Sendable {
    public var month: String
    public var points: Int
    public var defects: Int
    public var sharpEyes: Int
    public var finished: Int
    public var sureRight: Int
    public var sureTotal: Int

    public static func month(of date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// The season of `now`'s month: levels finished in it.
    public static func of(_ records: [QuestRecord], now: Date = Date(), calendar: Calendar = .current) -> QuestSeason {
        let current = month(of: now, calendar: calendar)
        var season = QuestSeason(month: current, points: 0, defects: 0, sharpEyes: 0, finished: 0,
                                 sureRight: 0, sureTotal: 0)
        for record in records {
            for level in record.levels {
                guard let finished = level.progress.finishedAt, month(of: finished, calendar: calendar) == current
                else { continue }
                let tally = QuestScoring.tally(level.quest, level.progress)
                season.points += tally.total
                season.defects += tally.defects.values.reduce(0, +)
                season.sharpEyes += tally.sharpEyes / QuestScoring.sharpEye
                season.finished += 1
                if let sure = QuestScoring.calibration(level.quest, level.progress)[.sure] {
                    season.sureRight += sure.right
                    season.sureTotal += sure.total
                }
            }
        }
        return season
    }
}
