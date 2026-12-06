import Foundation
import Testing
@testable import LoomReviewQuest

@Suite("QuestScoring — points for the defects found, never for volume")
struct QuestScoringTests {

    @Test("a right answer is worth its severity; sure and right ×1.5; a hint halves it")
    func answerPoints() {
        #expect(QuestScoring.points(severity: .info, correct: true, skipped: false, confidence: .fairly, hinted: false) == 10)
        #expect(QuestScoring.points(severity: .bloquant, correct: true, skipped: false, confidence: .bet, hinted: false) == 80)
        #expect(QuestScoring.points(severity: .bloquant, correct: true, skipped: false, confidence: .sure, hinted: false) == 120)
        #expect(QuestScoring.points(severity: .important, correct: true, skipped: false, confidence: .sure, hinted: true) == 30)
        #expect(QuestScoring.points(severity: .mineur, correct: false, skipped: false, confidence: .sure, hinted: false) == -10)
        #expect(QuestScoring.points(severity: .mineur, correct: false, skipped: false, confidence: .bet, hinted: false) == 0)
        #expect(QuestScoring.points(severity: .bloquant, correct: true, skipped: true, confidence: .sure, hinted: false) == 0)
    }

    @Test("each hint cuts the gain more: −20 %, −50 %, −80 %; a wrong answer costs the same")
    func hintPoints() {
        #expect(QuestScoring.points(severity: .bloquant, correct: true, skipped: false, confidence: .bet, hinted: false, hints: 1) == 64)
        #expect(QuestScoring.points(severity: .bloquant, correct: true, skipped: false, confidence: .bet, hinted: false, hints: 2) == 40)
        #expect(QuestScoring.points(severity: .bloquant, correct: true, skipped: false, confidence: .bet, hinted: false, hints: 3) == 16)
        #expect(QuestScoring.points(severity: .bloquant, correct: true, skipped: false, confidence: .sure, hinted: true, hints: 2) == 30)
        #expect(QuestScoring.points(severity: .mineur, correct: false, skipped: false, confidence: .sure, hinted: false, hints: 3) == -10)
        #expect(QuestScoring.stake(.important, hints: 0) == 40)
        #expect(QuestScoring.stake(.important, hints: 3) == 8)
    }

    @Test("a round reveals at most three hints, and no more than the quest wrote")
    func revealHints() throws {
        var progress = QuestProgress()
        #expect(progress.hintCount("rule") == 0)
        #expect(progress.revealHint("rule") == 1)
        #expect(progress.revealHint("rule") == 2)
        #expect(progress.revealHint("rule") == 3)
        #expect(progress.revealHint("rule") == nil)
        #expect(progress.hintCount("rule") == 3)
        #expect(progress.revealHint("wiring", available: 1) == 1)
        #expect(progress.revealHint("wiring", available: 1) == nil)
    }

    @Test("records written before hints and archiving still decode")
    func oldRecordsDecode() throws {
        let data = try JSONEncoder().encode(QuestProgress())
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "revealedHints")
        let old = try JSONDecoder().decode(QuestProgress.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.hintCount("rule") == 0)
    }

    func playable() throws -> PlayableQuest {
        try #require(Fixture.validate().1)
    }

    @Test("a line question is right on any accepted line")
    func lineAnswer() throws {
        let question = try #require(try playable().rounds[1].question)
        #expect(QuestScoring.isCorrect(question, choice: nil,
                                       line: QuestLineKey(file: "Sources/Cart/Cart.swift", side: .right, number: 11)))
        #expect(!QuestScoring.isCorrect(question, choice: nil,
                                        line: QuestLineKey(file: "Sources/Cart/Cart.swift", side: .right, number: 12)))
    }

    @Test("the tally: answers, a sharp eye, the boss in three parts, the publication; a voided round counts nothing")
    func tally() throws {
        let quest = try playable()
        var progress = QuestProgress()
        progress.answers["rule"] = QuestAnswerRecord(choice: "a", line: nil, confidence: .sure, correct: true,
                                                     skipped: false, hinted: false, points: 15)
        progress.answers["wiring"] = QuestAnswerRecord(choice: nil, line: nil, confidence: .sure, correct: false,
                                                       skipped: false, hinted: false, points: -10)
        progress.findings = [
            QuestFinding(key: QuestLineKey(file: "Sources/Cart/Discount.swift", side: .right, number: 5),
                         severity: .important, note: "cap 0 means no cap?", inAnalysis: false),
            QuestFinding(key: QuestLineKey(file: "Sources/Cart/Cart.swift", side: .right, number: 15),
                         severity: .bloquant, note: "same as the boss", inAnalysis: true),
        ]
        progress.boss.found = true
        progress.boss.severity = .bloquant
        progress.boss.fix = "cap in update()"
        progress.published = true
        let tally = QuestScoring.tally(quest, progress)
        #expect(tally.answers == 5)
        #expect(tally.sharpEyes == 60, "only the finding the analysis missed")
        #expect(tally.boss == 100)
        #expect(tally.publication == 20)
        #expect(tally.total == 185)
        #expect(tally.defects[.bloquant] == 1)
        #expect(tally.defects[.important] == 1)

        progress.voided = ["wiring"]
        #expect(QuestScoring.tally(quest, progress).answers == 15)
        let calibration = QuestScoring.calibration(quest, progress)
        #expect(calibration[.sure]?.right == 1)
        #expect(calibration[.sure]?.total == 1)
    }

    @Test("the screens: mission, prediction, rounds, boss, verdict, debrief")
    func screens() throws {
        let screens = QuestScreen.screens(for: try playable())
        // The generated lock file lands in the quick read on its own.
        #expect(screens == [.mission, .prediction, .round(0), .round(1), .boss, .quick, .verdict, .debrief])
    }

    @Test("progress survives a round trip through JSON")
    func progressCodable() throws {
        var progress = QuestProgress()
        progress.prediction = ["b"]
        progress.boss.step = .fix
        progress.findings = [QuestFinding(key: QuestLineKey(file: "a", side: .left, number: 3),
                                          severity: .question, note: "n", inAnalysis: false)]
        let data = try JSONEncoder().encode(progress)
        #expect(try JSONDecoder().decode(QuestProgress.self, from: data) == progress)
    }

    @Test("the debrief: the analysis' comments, the findings it lacks, the boss only where nothing sits")
    func debriefComments() throws {
        let quest = try playable()
        var progress = QuestProgress()
        progress.findings = [
            QuestFinding(key: QuestLineKey(file: "Sources/Cart/Discount.swift", side: .right, number: 5),
                         severity: .bloquant, note: "  cap 0 means no cap?  ", inAnalysis: false),
            QuestFinding(key: QuestLineKey(file: "Sources/Cart/Discount.swift", side: .right, number: 6),
                         severity: .mineur, note: "dropped", inAnalysis: false, kept: false),
        ]
        let comments = QuestDebrief.comments(quest, progress)
        #expect(comments.filter { $0.origin == .analysis }.count == quest.comments.count)
        let finding = try #require(comments.first { $0.origin == .finding })
        #expect(finding.body == "cap 0 means no cap?")
        #expect(finding.kind == .bloquant)
        #expect(!comments.contains { $0.body == "dropped" })
        // The analysis already comments the boss's line: no second comment there.
        #expect(!comments.contains { $0.origin == .boss })
        #expect(comments == comments.sorted { $0.key < $1.key })
    }
}
