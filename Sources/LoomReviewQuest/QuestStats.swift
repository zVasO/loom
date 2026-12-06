import Foundation

// The Quests tab's stats over time (ADR-0027): how often the reviewer is
// right, quest by quest and period by period. Read from the records alone —
// nothing new is kept on disk. A round counts once answered or skipped; a
// skip is a miss, a voided round counts for nothing, as in the points.

public enum QuestStatsPeriod: String, CaseIterable, Sendable, Identifiable {
    case week, month

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .week: "Weeks"
        case .month: "Months"
        }
    }

    /// How many periods the timeline shows.
    public var span: Int {
        switch self {
        case .week: 12
        case .month: 12
        }
    }

    var component: Calendar.Component {
        switch self {
        case .week: .weekOfYear
        case .month: .month
        }
    }

    /// The first instant of the period `date` falls in.
    public func start(of date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: component, for: date)?.start ?? calendar.startOfDay(for: date)
    }
}

/// Rounds right out of rounds played, and what goes with it.
public struct QuestTally: Equatable, Sendable {
    /// Rounds answered right.
    public var right = 0
    /// Rounds answered or skipped (voided ones left out).
    public var played = 0
    public var skipped = 0
    public var hinted = 0
    /// "Sure" answers, and those that were right.
    public var sureRight = 0
    public var sureTotal = 0
    /// Levels finished, their points and the defects they found.
    public var finished = 0
    public var points = 0
    public var defects = 0
    /// Bosses met in a finished level, and those found.
    public var bossFound = 0
    public var bossTotal = 0

    public init() {}

    /// Right out of played, from 0 to 1; nil before any round.
    public var successRate: Double? { played == 0 ? nil : Double(right) / Double(played) }
    /// Right when sure, from 0 to 1; nil before any sure answer.
    public var sureRate: Double? { sureTotal == 0 ? nil : Double(sureRight) / Double(sureTotal) }

    mutating func add(_ answer: QuestAnswerRecord) {
        played += 1
        if answer.skipped {
            skipped += 1
            return
        }
        if answer.correct { right += 1 }
        if answer.hinted { hinted += 1 }
        if answer.confidence == .sure {
            sureTotal += 1
            if answer.correct { sureRight += 1 }
        }
    }

    mutating func add(finished level: QuestLevel) {
        let tally = QuestScoring.tally(level.quest, level.progress)
        finished += 1
        points += tally.total
        defects += tally.defects.values.reduce(0, +)
        if level.quest.boss != nil {
            bossTotal += 1
            if level.progress.boss.found { bossFound += 1 }
        }
    }

    static func + (lhs: QuestTally, rhs: QuestTally) -> QuestTally {
        var sum = lhs
        sum.right += rhs.right
        sum.played += rhs.played
        sum.skipped += rhs.skipped
        sum.hinted += rhs.hinted
        sum.sureRight += rhs.sureRight
        sum.sureTotal += rhs.sureTotal
        sum.finished += rhs.finished
        sum.points += rhs.points
        sum.defects += rhs.defects
        sum.bossFound += rhs.bossFound
        sum.bossTotal += rhs.bossTotal
        return sum
    }
}

public struct QuestStats: Equatable, Sendable {

    /// One review: a PR's quest, every level together.
    public struct Review: Equatable, Sendable, Identifiable {
        public var id: String
        public var number: Int
        public var repo: String
        public var title: String
        public var url: String
        /// The last answer or the last finished level.
        public var lastPlayed: Date
        public var levels: Int
        public var levelsFinished: Int
        public var tally: QuestTally
    }

    /// One week or month of the timeline.
    public struct Bucket: Equatable, Sendable, Identifiable {
        public var id: Date { start }
        public var start: Date
        public var tally: QuestTally
    }

    public var period: QuestStatsPeriod
    /// Reviews with at least one round played, the last played first.
    public var reviews: [Review]
    /// The last `period.span` periods, oldest first, empty ones included.
    public var timeline: [Bucket]
    /// Every round ever played.
    public var overall: QuestTally

    /// The current period against the one before: the change of success
    /// rate, in points of percentage; nil when either has no round.
    public var trend: Double? {
        guard timeline.count >= 2,
              let now = timeline[timeline.count - 1].tally.successRate,
              let before = timeline[timeline.count - 2].tally.successRate else { return nil }
        return (now - before) * 100
    }

    /// Answers fall in the period they were given; points, defects and
    /// bosses in the period their level was finished.
    public static func of(_ records: [QuestRecord], period: QuestStatsPeriod = .week,
                          now: Date = Date(), calendar: Calendar = .current) -> QuestStats {
        let current = period.start(of: now, calendar: calendar)
        var starts: [Date] = []
        for offset in stride(from: period.span - 1, through: 0, by: -1) {
            if let start = calendar.date(byAdding: period.component, value: -offset, to: current) {
                starts.append(period.start(of: start, calendar: calendar))
            }
        }
        var buckets = Dictionary(starts.map { ($0, QuestTally()) }, uniquingKeysWith: { first, _ in first })
        var reviews: [Review] = []
        var overall = QuestTally()

        for record in records {
            var tally = QuestTally()
            var last: Date?
            for level in record.levels {
                let progress = level.progress
                for round in level.quest.rounds where round.question != nil && !progress.voided.contains(round.id) {
                    guard let answer = progress.answers[round.id] else { continue }
                    tally.add(answer)
                    let key = period.start(of: answer.answeredAt, calendar: calendar)
                    buckets[key]?.add(answer)
                    last = max(last ?? answer.answeredAt, answer.answeredAt)
                }
                if let finished = progress.finishedAt {
                    tally.add(finished: level)
                    let key = period.start(of: finished, calendar: calendar)
                    buckets[key]?.add(finished: level)
                    last = max(last ?? finished, finished)
                }
            }
            overall = overall + tally
            guard let last, tally.played > 0 || tally.finished > 0 else { continue }
            reviews.append(Review(id: record.id, number: record.number, repo: record.repo,
                                  title: record.levels.first?.quest.title ?? record.title, url: record.url,
                                  lastPlayed: last, levels: record.levels.count,
                                  levelsFinished: record.levels.filter(\.isFinished).count, tally: tally))
        }
        reviews.sort { $0.lastPlayed > $1.lastPlayed }
        let timeline = starts.map { Bucket(start: $0, tally: buckets[$0] ?? QuestTally()) }
        return QuestStats(period: period, reviews: reviews, timeline: timeline, overall: overall)
    }

    /// A rate as the board shows it: "72 %", or "—" without a round.
    public static func percent(_ rate: Double?) -> String {
        guard let rate else { return "—" }
        return "\(Int((rate * 100).rounded())) %"
    }
}
