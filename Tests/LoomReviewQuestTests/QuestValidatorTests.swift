import Foundation
import Testing
@testable import LoomReviewQuest

// The quest a review session hands to Loom is checked against its diff
// (ADR-0027): the same rules as the skill's `quest.py build`.

enum Fixture {
    static let diff = """
    diff --git a/Sources/Cart/Discount.swift b/Sources/Cart/Discount.swift
    new file mode 100644
    index 0000000..1111111
    --- /dev/null
    +++ b/Sources/Cart/Discount.swift
    @@ -0,0 +1,8 @@
    +struct Discount {
    +    let cap: Int
    +
    +    func apply(_ percent: Int) -> Int {
    +        guard cap > 0 else { return percent }
    +        return min(percent, cap)
    +    }
    +}
    diff --git a/Sources/Cart/Cart.swift b/Sources/Cart/Cart.swift
    index 2222222..3333333 100644
    --- a/Sources/Cart/Cart.swift
    +++ b/Sources/Cart/Cart.swift
    @@ -10,5 +10,6 @@ final class Cart {
         func add(_ line: Line) {
    -        lines.append(line)
    +        let capped = Discount(cap: settings.cap).apply(line.discount)
    +        lines.append(line.with(discount: capped))
         }
         func update(_ line: Line) {
    @@ -30,3 +31,3 @@ final class Cart {
         func total() -> Int {
    -        lines.reduce(0) { $0 + $1.price }
    +        lines.reduce(0) { $0 + $1.netPrice }
         }
    diff --git a/package-lock.json b/package-lock.json
    index 4444444..5555555 100644
    --- a/package-lock.json
    +++ b/package-lock.json
    @@ -1,3 +1,3 @@
     {
    -  "version": "1.0.0"
    +  "version": "1.0.1"
     }

    """

    /// The head version of Cart.swift: `update` is lines 14-16, untouched.
    static func source(_ path: String) -> String? {
        guard path == "Sources/Cart/Cart.swift" else { return nil }
        var lines = (1...40).map { "    // line \($0)" }
        lines[13] = "    func update(_ line: Line) {"
        lines[14] = "        lines[line.id] = line"
        lines[15] = "    }"
        return lines.joined(separator: "\n") + "\n"
    }

    static let head = "9d1334a0f00d"

    static func json(_ edit: (inout [String: Any]) -> Void = { _ in }) -> Data {
        var quest = try! JSONSerialization.jsonObject(with: Data(questJSON.utf8)) as! [String: Any]
        edit(&quest)
        return try! JSONSerialization.data(withJSONObject: quest)
    }

    static let questJSON = #"""
    {
      "format": 2,
      "meta": {"title": "Cap the discount per cart line", "repo": "acme/shop", "pr": 12,
               "url": "https://github.com/acme/shop/pull/12", "author": "camille",
               "base": "main", "head": "feat/cap", "head_sha": "9d1334a"},
      "mission": {"need": ["Discounts push some lines below cost.", "", "Cap them per line."],
                  "criteria": [{"id": "C1", "text": "A discount above the cap is brought back to it."},
                               {"id": "C2", "text": "The cap applies when a line is **updated** too."}]},
      "prediction": {"question": "Where may this PR break?",
                     "options": [{"id": "a", "text": "The rule"}, {"id": "b", "text": "Updating a line"},
                                 {"id": "c", "text": "The total"}],
                     "hot": ["b"], "reveal": "The update path [line 16](#Sources/Cart/Cart.swift:15) skips the cap."},
      "extracts": [{"id": "update", "file": "Sources/Cart/Cart.swift", "from": 14, "to": 16, "note": "Unchanged"}],
      "rounds": [
        {"id": "rule", "title": "The rule", "hook": "A small struct.",
         "show": [{"file": "Sources/Cart/Discount.swift"}], "criteria": ["C1"],
         "question": {"type": "output", "prompt": "With a cap of 30, what does `apply(45)` return?",
                      "options": [{"id": "a", "text": "30"}, {"id": "b", "text": "45"}], "answer": "a",
                      "explanation": "See [line 6](#Sources/Cart/Discount.swift:6).", "severity": "info",
                      "hints": ["Look at what `apply` compares.", "`min` keeps the smaller of two values.",
                                "[Line 6](#Sources/Cart/Discount.swift:6) returns `min(value, cap)`."]},
         "capsule": "retour-immediat"},
        {"id": "wiring", "title": "The wiring", "hook": "Where is the rule called?",
         "show": [{"file": "Sources/Cart/Cart.swift"}],
         "question": {"type": "line", "prompt": "Click the line that caps the discount.",
                      "answer": {"file": "Sources/Cart/Cart.swift", "lines": [11]},
                      "explanation": "Line 11.", "severity": "info"}}
      ],
      "boss": {"title": "The back door", "show": [{"extract": "update"}],
               "find": {"prompt": "Click the line through which an 80% discount still gets in.",
                        "answer": {"file": "Sources/Cart/Cart.swift", "lines": [15]}},
               "severity": "bloquant", "nature": "fait", "analysis": "update() writes the line as given.",
               "fix": "Apply the cap there too."},
      "quick": [],
      "coverage": [{"criterion": "C1", "status": "couvert", "proof": "Discount.apply"},
                   {"criterion": "C2", "status": "absent", "proof": "update() is untouched"}],
      "verdict": {"recommendation": "changements", "summary": "The update path skips the cap."},
      "comments": [{"file": "Sources/Cart/Cart.swift", "line": 15, "kind": "bloquant",
                    "body": "`update()` stores the discount without the cap."}]
    }
    """#

    static func validate(_ edit: (inout [String: Any]) -> Void = { _ in }, head: String? = head)
        -> (QuestReport, PlayableQuest?) {
        let (report, _, playable) = QuestValidator.validate(json: json(edit), diff: diff, headSHA: head,
                                                            source: source)
        return (report, playable)
    }

    static func round(_ quest: inout [String: Any], _ index: Int, _ edit: (inout [String: Any]) -> Void) {
        var rounds = quest["rounds"] as! [[String: Any]]
        edit(&rounds[index])
        quest["rounds"] = rounds
    }
}

@Suite("QuestValidator — a quest checked against its diff")
struct QuestValidatorTests {

    @Test("a sound quest is playable: its cards are the real lines, the lock file is a quick read")
    func soundQuest() throws {
        let (report, playable) = Fixture.validate()
        #expect(report.errors == [])
        let quest = try #require(playable)
        #expect(quest.rounds.map(\.id) == ["rule", "wiring"], "every changed line is in a round: no rest")
        #expect(quest.rounds[0].cards.first?.lines.count == 8)
        #expect(quest.rounds[1].cards.count == 2, "no hunk named: every hunk of the file")
        #expect(quest.rounds[0].capsule?.source == "Hattie & Timperley, 2007")
        #expect(quest.boss?.cards.first?.isExtract == true)
        #expect(quest.boss?.cards.first?.lines.map(\.text).first == "    func update(_ line: Line) {")
        #expect(quest.boss?.lines == [QuestLineKey(file: "Sources/Cart/Cart.swift", side: .right, number: 15)])
        #expect(quest.quick.map(\.file) == ["package-lock.json"], "a generated file is read quickly")
        #expect(quest.need == "Discounts push some lines below cost.\n\nCap them per line.")
        #expect(quest.recommendation == .changements)
        #expect(quest.known.contains(QuestLineKey(file: "Sources/Cart/Cart.swift", side: .right, number: 15)))
        #expect(quest.rounds[1].question?.lines == [QuestLineKey(file: "Sources/Cart/Cart.swift", side: .right, number: 11)])
        #expect(quest.minutes == 16, "4 minutes a question round, plus 8")
    }

    @Test("the hunks of the diff are numbered from 1 per file, with the new version's lines")
    func diffNumbering() {
        let files = QuestDiff.parse(Fixture.diff)
        #expect(files.map(\.path) == ["Sources/Cart/Discount.swift", "Sources/Cart/Cart.swift", "package-lock.json"])
        #expect(files[1].hunks.count == 2)
        #expect(files[1].hunks[0].newStart == 10)
        #expect(files[1].hunks[1].lines.last?.new == 33, "no phantom line from the trailing newline")
        #expect(files[2].isGenerated)
    }

    @Test("a range keeps the new version's lines and the deleted lines between them")
    func rangeSlice() {
        let hunk = QuestDiff.parse(Fixture.diff)[1].hunks[0]
        // new: 10 add, 11 capped(+), 12 append(+), 13 }, 14 update; the deletion sits before 11.
        let kept = Checker.slice(hunk, range: [11, 12]).map { hunk.lines[$0] }
        #expect(kept.map(\.kind) == [.deletion, .addition, .addition])
        #expect(Checker.slice(hunk, range: nil).count == hunk.lines.count)
        #expect(Checker.slice(hunk, range: [90, 95]).isEmpty)
    }

    enum Broken: String, CaseIterable, Sendable {
        case unknownFile, hunkOutOfRange, answerLineNotShown, badLink, linkToAbsentLine, unknownCapsule
        case unknownFormat, duplicateRoundID, criterionWithoutCoverage, answerNotAnOption, titleTooLong
        case extractOutsideTheFile, invalidVerdict

        var expected: String {
            switch self {
            case .unknownFile: "is not in the diff"
            case .hunkOutOfRange: "has no hunk 5"
            case .answerLineNotShown: "is not shown in this round"
            case .badLink: "is invalid"
            case .linkToAbsentLine: "absent from the diff"
            case .unknownCapsule: "not in the facts bank"
            case .unknownFormat: "format 3 is unknown"
            case .duplicateRoundID: "duplicate round id"
            case .criterionWithoutCoverage: "no status for C2"
            case .answerNotAnOption: "not one of the options"
            case .titleTooLong: "130 characters long"
            case .extractOutsideTheFile: "outside the file"
            case .invalidVerdict: "recommendation \"merge\""
            }
        }

        func apply(_ q: inout [String: Any]) {
            switch self {
            case .unknownFile:
                Fixture.round(&q, 0) { $0["show"] = [["file": "nope.swift"]] }
            case .hunkOutOfRange:
                Fixture.round(&q, 1) { $0["show"] = [["file": "Sources/Cart/Cart.swift", "hunk": 5]] }
            case .answerLineNotShown:
                Fixture.round(&q, 1) { round in
                    var question = round["question"] as! [String: Any]
                    question["answer"] = ["file": "Sources/Cart/Cart.swift", "lines": [16]]
                    round["question"] = question
                }
            case .badLink:
                Fixture.round(&q, 0) { $0["hook"] = "See [it](javascript:alert(1))." }
            case .linkToAbsentLine:
                Fixture.round(&q, 0) { $0["hook"] = "See [it](#Sources/Cart/Cart.swift:99)." }
            case .unknownCapsule:
                Fixture.round(&q, 0) { $0["capsule"] = "dopamine-boost" }
            case .unknownFormat:
                q["format"] = 3
            case .duplicateRoundID:
                Fixture.round(&q, 1) { $0["id"] = "rule" }
            case .criterionWithoutCoverage:
                q["coverage"] = [["criterion": "C1", "status": "couvert", "proof": "x"]]
            case .answerNotAnOption:
                Fixture.round(&q, 0) { round in
                    var question = round["question"] as! [String: Any]
                    question["answer"] = "z"
                    round["question"] = question
                }
            case .titleTooLong:
                var meta = q["meta"] as! [String: Any]
                meta["title"] = String(repeating: "x", count: 130)
                q["meta"] = meta
            case .extractOutsideTheFile:
                q["extracts"] = [["id": "update", "file": "Sources/Cart/Cart.swift", "from": 38, "to": 45]]
            case .invalidVerdict:
                q["verdict"] = ["recommendation": "merge", "summary": "x"]
            }
        }
    }

    @Test("every reference must name a real thing", arguments: Broken.allCases)
    func referencesAreChecked(_ broken: Broken) {
        let (report, playable) = Fixture.validate { broken.apply(&$0) }
        #expect(playable == nil, "\(broken.rawValue): not playable")
        #expect(report.errors.contains { $0.contains(broken.expected) }, "\(broken.rawValue): \(report.errors)")
    }

    @Test("the quest must be written on the head Loom reviews")
    func headMustMatch() {
        #expect(Fixture.validate(head: "9d1334a0f00d").0.errors == [])
        let (report, _) = Fixture.validate(head: "abcdef123456")
        #expect(report.errors.contains { $0.contains("another version of the PR") })
        #expect(Fixture.validate(head: nil).0.errors == [], "no head known: nothing to compare")
    }

    @Test("more than 12 rounds is refused: the PR comes in levels")
    func tooManyRounds() {
        let (report, _) = Fixture.validate { quest in
            let rounds = quest["rounds"] as! [[String: Any]]
            quest["rounds"] = (0..<13).map { index -> [String: Any] in
                var round = rounds[0]
                round["id"] = "r\(index)"
                return round
            }
        }
        #expect(report.errors.contains { $0.contains("13 rounds") })
    }

    @Test("a changed line shown nowhere goes to the rest of the diff, with a warning")
    func restOfTheDiff() throws {
        let (report, playable) = Fixture.validate { quest in
            Fixture.round(&quest, 1) { $0["show"] = [["file": "Sources/Cart/Cart.swift", "hunk": 1]] }
        }
        #expect(report.errors == [])
        #expect(report.warnings.contains { $0.contains("hunk 2 of Sources/Cart/Cart.swift") })
        let quest = try #require(playable)
        #expect(quest.rounds.last?.id == "rest")
        #expect(quest.rounds.last?.question == nil)
    }

    @Test("hints: up to three, vaguest first, carried to the playable question; none is a warning")
    func hints() throws {
        let quest = try #require(Fixture.validate().1)
        #expect(quest.rounds[0].question?.hints?.count == 3)
        #expect(quest.rounds[0].question?.hints?.first == "Look at what `apply` compares.")
        #expect(quest.rounds[1].question?.hints == nil)
        #expect(Fixture.validate().0.warnings.contains { $0.contains("(wiring)") && $0.contains("no hints") })

        let (tooMany, _) = Fixture.validate { quest in
            Fixture.round(&quest, 0) { round in
                var question = round["question"] as! [String: Any]
                question["hints"] = ["a", "b", "c", "d"]
                round["question"] = question
            }
        }
        #expect(tooMany.errors.contains { $0.contains("4 hints") })

        let (blank, _) = Fixture.validate { quest in
            Fixture.round(&quest, 0) { round in
                var question = round["question"] as! [String: Any]
                question["hints"] = ["a", " "]
                round["question"] = question
            }
        }
        #expect(blank.errors.contains { $0.contains("hint 2") })
    }

    @Test("a JSON of the wrong shape is reported, not thrown")
    func wrongShape() {
        let (report, quest, _) = QuestValidator.validate(json: Data(#"{"meta": {}, "mission": {}}"#.utf8),
                                                         diff: Fixture.diff, source: Fixture.source)
        #expect(quest == nil)
        #expect(report.errors.first?.contains("rounds") == true)
        let (garbage, _, _) = QuestValidator.validate(json: Data("not json".utf8), diff: Fixture.diff,
                                                      source: Fixture.source)
        #expect(garbage.errors.count == 1)
    }

    @Test("generated files are recognised by name and by folder")
    func generated() {
        #expect(QuestDiff.isGenerated("web/package-lock.json"))
        #expect(QuestDiff.isGenerated("Package.resolved"))
        #expect(QuestDiff.isGenerated("public/dist/app.js"))
        #expect(QuestDiff.isGenerated("assets/app.min.js"))
        #expect(!QuestDiff.isGenerated("Sources/Cart/Cart.swift"))
        #expect(!QuestDiff.isGenerated("distance/Map.swift"))
    }

    @Test("the review command names the diff, the head and the tool")
    func command() {
        let text = ReviewQuestCommand.render(.init(number: 12, title: "Cap \"it\"", url: "https://x", base: "main",
                                                   head: "feat/cap", headSHA: "9d1334a"))
        #expect(text.contains(ReviewQuestCommand.diffRelativePath))
        #expect(text.contains("9d1334a"))
        #expect(text.contains("loom_quest_submit"))
        #expect(text.contains("\"hints\""))
        #expect(text.contains("Cap 'it'"))
        #expect(ReviewQuestCommand.invocation(number: 12) == "/review-quest 12")
    }
}
