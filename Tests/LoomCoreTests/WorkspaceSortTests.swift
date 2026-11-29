import Testing
import Foundation
import LoomCore

// The Sessions tab's sort menu: the user's dragged order, or a computed one
// (creation date both ways, name) that leaves the dragged order untouched.

@Suite("WorkspaceSort — the order of the workspace cards")
struct WorkspaceSortTests {

    private struct Card: Equatable {
        let id: SessionID
        let title: String
        let createdAt: Date
    }

    private let a = SessionID(), b = SessionID(), c = SessionID()

    /// a oldest … c newest; names out of creation order.
    private var cards: [Card] {
        [Card(id: a, title: "zeta", createdAt: Date(timeIntervalSince1970: 1)),
         Card(id: b, title: "Alpha", createdAt: Date(timeIntervalSince1970: 2)),
         Card(id: c, title: "item 10", createdAt: Date(timeIntervalSince1970: 3))]
    }

    private func order(_ sort: WorkspaceSort, _ items: [Card], manual: SessionOrder = SessionOrder()) -> [SessionID] {
        sort.sorted(items, manual: manual, id: \.id, createdAt: \.createdAt, title: \.title).map(\.id)
    }

    @Test("by creation date, both ways, whatever the input order")
    func creation() {
        #expect(order(.newest, cards) == [c, b, a])
        #expect(order(.newest, cards.reversed()) == [c, b, a])
        #expect(order(.oldest, cards) == [a, b, c])
        #expect(order(.oldest, cards.reversed()) == [a, b, c])
    }

    @Test("by name: case-insensitive, numbers read as numbers")
    func name() {
        #expect(order(.name, cards) == [b, c, a])
        let nine = Card(id: SessionID(), title: "item 9", createdAt: Date(timeIntervalSince1970: 0))
        #expect(order(.name, cards + [nine]) == [b, nine.id, c, a], "item 9 before item 10")
    }

    @Test("same name: the newest first")
    func nameTie() {
        let twins = [Card(id: a, title: "same", createdAt: Date(timeIntervalSince1970: 1)),
                     Card(id: b, title: "same", createdAt: Date(timeIntervalSince1970: 2))]
        #expect(order(.name, twins) == [b, a])
    }

    @Test("manual: the dragged order, as SessionOrder gives it")
    func manual() {
        var dragged = SessionOrder()
        dragged.move(a, onto: c, within: [c, b, a])
        #expect(order(.manual, cards, manual: dragged) == [a, c, b])
        #expect(order(.newest, cards, manual: dragged) == [c, b, a], "a computed sort ignores it")
    }

    @Test("only the manual order can be dragged")
    func dragging() {
        #expect(WorkspaceSort.manual.allowsDragging)
        #expect(!WorkspaceSort.newest.allowsDragging)
        #expect(!WorkspaceSort.name.allowsDragging)
    }
}
