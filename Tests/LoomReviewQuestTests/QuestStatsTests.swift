import Foundation
import Testing
@testable import LoomReviewQuest

@Suite("QuestStats — success rate over time and by review")
struct QuestStatsTests {

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text + "T12:00:00Z")!
    }

    func answer(_ correct: Bool, on day: String, confidence: QuestConfidence = .fairly,
                skipped: Bool = false, hinted: Bool = false) -> QuestAnswerRecord {
        QuestAnswerRecord(choice: "a", line: nil, confidence: skipped ? nil : confidence, correct: correct,
                          skipped: skipped, hinted: hinted, points: 0, answeredAt: date(day))
    }

    func record(_ number: Int, _ answers: [String: QuestAnswerRecord], finished: String? = nil,
                voided: Set<String> = []) throws -> QuestRecord {
        var record = QuestRecord(projectID: UUID(), number: number, title: "PR \(number)", repo: "acme/shop",
                                 url: "", baseBranch: "main")
        record.accept(try #require(Fixture.validate().1), warnings: [])
        record.levels[0].progress.answers = answers
        record.levels[0].progress.voided = voided
        record.levels[0].progress.finishedAt = finished.map(date)
        return record
    }

    @Test("by review: right out of played, a skip is a miss, a voided round is left out")
    func byReview() throws {
        let first = try record(1, ["rule": answer(true, on: "2026-12-01", confidence: .sure),
                                   "wiring": answer(false, on: "2026-12-01", skipped: true)])
        let second = try record(2, ["rule": answer(true, on: "2026-12-03"),
                                    "wiring": answer(false, on: "2026-12-03", confidence: .sure)],
                                voided: ["wiring"])
        let stats = QuestStats.of([first, second], now: date("2026-12-04"), calendar: calendar)
        #expect(stats.reviews.map(\.number) == [2, 1], "the last played first")
        #expect(stats.reviews[1].tally.played == 2)
        #expect(stats.reviews[1].tally.right == 1)
        #expect(stats.reviews[1].tally.skipped == 1)
        #expect(stats.reviews[1].tally.successRate == 0.5)
        #expect(stats.reviews[0].tally.played == 1, "the voided round counts for nothing")
        #expect(stats.reviews[0].tally.sureTotal == 0)
        #expect(stats.overall.right == 2)
        #expect(stats.overall.played == 3)
        #expect(stats.overall.sureRate == 1)
    }

    @Test("the timeline: one bucket per week, oldest first, answers in the week they were given")
    func timeline() throws {
        let old = try record(1, ["rule": answer(false, on: "2026-11-24"),
                                 "wiring": answer(true, on: "2026-11-25")])
        let recent = try record(2, ["rule": answer(true, on: "2026-12-01"),
                                    "wiring": answer(true, on: "2026-12-02")],
                                finished: "2026-12-02")
        let stats = QuestStats.of([old, recent], period: .week, now: date("2026-12-04"), calendar: calendar)
        #expect(stats.timeline.count == QuestStatsPeriod.week.span)
        #expect(stats.timeline.last?.start == date("2026-11-30").addingTimeInterval(-12 * 3600))
        #expect(stats.timeline.last?.tally.successRate == 1)
        #expect(stats.timeline.last?.tally.finished == 1)
        #expect(stats.timeline[stats.timeline.count - 2].tally.successRate == 0.5)
        #expect(stats.timeline.first?.tally.played == 0, "empty weeks are kept")
        #expect(stats.trend == 50)
    }

    @Test("by month; a review played outside the window still counts overall")
    func months() throws {
        let ancient = try record(1, ["rule": answer(true, on: "2024-01-10")])
        let stats = QuestStats.of([ancient], period: .month, now: date("2026-12-04"), calendar: calendar)
        #expect(stats.timeline.count == 12)
        #expect(stats.timeline.allSatisfy { $0.tally.played == 0 })
        #expect(stats.overall.played == 1)
        #expect(stats.reviews.count == 1)
        #expect(stats.trend == nil)
    }

    @Test("a quest never played is not a review of the stats")
    func unplayed() throws {
        let stats = QuestStats.of([try record(1, [:])], now: date("2026-12-04"), calendar: calendar)
        #expect(stats.reviews.isEmpty)
        #expect(QuestStats.percent(stats.overall.successRate) == "—")
        #expect(QuestStats.percent(2.0 / 3.0) == "67 %")
    }
}
