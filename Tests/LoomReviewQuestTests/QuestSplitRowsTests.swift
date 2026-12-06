import Testing
@testable import LoomReviewQuest

@Suite("QuestCodeCard.splitRows — a card side by side, aligned like the PR diff")
struct QuestSplitRowsTests {

    private func card(_ lines: [QuestCodeLine]) -> QuestCodeCard {
        QuestCodeCard(id: "c", file: "A.swift", hunk: 1, caption: "@@", isExtract: false,
                      cutBefore: false, cutAfter: false, lines: lines)
    }

    @Test("deletions pair with the additions that follow; the longer run overflows")
    func pairing() {
        let context = QuestCodeLine(kind: .context, old: 1, new: 1, text: "a")
        let gone1 = QuestCodeLine(kind: .deletion, old: 2, new: nil, text: "b")
        let gone2 = QuestCodeLine(kind: .deletion, old: 3, new: nil, text: "c")
        let added = QuestCodeLine(kind: .addition, old: nil, new: 2, text: "B")
        let tail = QuestCodeLine(kind: .context, old: 4, new: 3, text: "d")
        let rows = card([context, gone1, gone2, added, tail]).splitRows
        #expect(rows == [
            QuestSplitRow(left: context, right: context),
            QuestSplitRow(left: gone1, right: added),
            QuestSplitRow(left: gone2, right: nil),
            QuestSplitRow(left: tail, right: tail),
        ])
    }

    @Test("additions alone sit on the right only")
    func additionsOnly() {
        let added1 = QuestCodeLine(kind: .addition, old: nil, new: 1, text: "x")
        let added2 = QuestCodeLine(kind: .addition, old: nil, new: 2, text: "y")
        #expect(card([added1, added2]).splitRows == [
            QuestSplitRow(left: nil, right: added1),
            QuestSplitRow(left: nil, right: added2),
        ])
    }
}
