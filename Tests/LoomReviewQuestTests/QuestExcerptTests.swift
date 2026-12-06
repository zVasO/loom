import Foundation
import Testing
@testable import LoomReviewQuest

@Suite("QuestExcerpt — the lines of a round the reviewer asks about")
struct QuestExcerptTests {

    let card = QuestCodeCard(
        id: "c1", file: "Sources/Cart/Cart.swift", hunk: 1, caption: "@@ -10,4 +10,4 @@",
        isExtract: false, cutBefore: false, cutAfter: false,
        lines: [
            QuestCodeLine(kind: .context, old: 10, new: 10, text: "let a = 1"),
            QuestCodeLine(kind: .deletion, old: 11, new: nil, text: "let b = 2"),
            QuestCodeLine(kind: .addition, old: nil, new: 11, text: "let b = 3"),
            QuestCodeLine(kind: .context, old: 12, new: 12, text: "return a + b"),
        ])

    func key(_ side: QuestSide, _ number: Int) -> QuestLineKey {
        QuestLineKey(file: "Sources/Cart/Cart.swift", side: side, number: number)
    }

    @Test("a click then a shift-click, in either order, covers the lines between")
    func range() throws {
        let down = try #require(QuestExcerpt(card: card, from: key(.right, 10), to: key(.right, 12)))
        let up = try #require(QuestExcerpt(card: card, from: key(.right, 12), to: key(.right, 10)))
        #expect(down == up)
        #expect(down.lines.count == 4)
        #expect(down.label == "Sources/Cart/Cart.swift L10–L12")
        #expect(down.code == "  let a = 1\n- let b = 2\n+ let b = 3\n  return a + b")
        #expect(down.keys.contains(key(.left, 11)))
    }

    @Test("one line alone; a deletion alone names its old number")
    func single() throws {
        #expect(try #require(QuestExcerpt(card: card, from: key(.right, 11))).label == "Sources/Cart/Cart.swift L11")
        #expect(try #require(QuestExcerpt(card: card, from: key(.left, 11))).label == "Sources/Cart/Cart.swift old L11")
    }

    @Test("a key from another card selects nothing")
    func elsewhere() {
        #expect(QuestExcerpt(card: card, from: key(.right, 40)) == nil)
        #expect(QuestExcerpt(card: card, from: key(.right, 10), to: key(.right, 40)) == nil)
    }
}
