import Testing
import Foundation
import LoomCore

// The sidebar's sections: CODE REVIEW and the user's own. A workspace shows
// where it was filed, else where the rules put it, else with its project.

@Suite("WorkspaceSections — where a workspace is filed")
struct WorkspaceSectionsTests {

    private let a = SessionID(), b = SessionID()

    @Test("create, rename, delete: names are one short unique line; Code review is Loom's")
    func cycleDeVie() throws {
        var sections = WorkspaceSections()
        let perso = try sections.create(name: "  Perso\n side  ", id: "s1")
        #expect(perso.name == "Perso side")
        #expect(sections.all.map(\.id) == ["s1", WorkspaceSections.codeReviewID])
        #expect(throws: WorkspaceSections.Problem.nameTaken("Perso side")) { try sections.create(name: "perso SIDE") }
        #expect(throws: WorkspaceSections.Problem.nameTaken("Code review")) { try sections.create(name: "code review") }
        #expect(throws: WorkspaceSections.Problem.emptyName) { try sections.create(name: " \n ") }
        #expect(throws: WorkspaceSections.Problem.nameTooLong) {
            try sections.create(name: String(repeating: "x", count: WorkspaceSections.nameMaxLength + 1))
        }
        #expect(throws: (any Error).self) { try sections.create(name: "project") }
        #expect(try sections.rename("perso side", to: "Side").name == "Side")
        #expect(try sections.rename("s1", to: "side").name == "side", "a change of case is no conflict")
        #expect(throws: WorkspaceSections.Problem.builtIn) { try sections.rename("Code review", to: "PRs") }
        #expect(throws: WorkspaceSections.Problem.builtIn) { try sections.delete(WorkspaceSections.codeReviewID) }
        #expect(throws: WorkspaceSections.Problem.notFound("nope")) { try sections.delete("nope") }
        try sections.delete("side")
        #expect(sections.custom.isEmpty)
    }

    @Test("filed explicitly beats the rules; with its project beats CODE REVIEW's rule")
    func placement() throws {
        var sections = WorkspaceSections()
        let side = try sections.create(name: "Side", id: "s1")
        #expect(sections.placement(of: a, automatic: nil) == nil)
        #expect(sections.placement(of: a, automatic: WorkspaceSections.codeReviewID) == WorkspaceSections.codeReviewID)

        sections.file(a, in: WorkspaceSections.codeReviewID, automatic: nil)
        #expect(sections.placement(of: a, automatic: nil) == WorkspaceSections.codeReviewID)

        sections.file(b, in: nil, automatic: WorkspaceSections.codeReviewID)
        #expect(sections.placement(of: b, automatic: WorkspaceSections.codeReviewID) == nil)

        sections.file(b, in: side.id, automatic: WorkspaceSections.codeReviewID)
        #expect(sections.placement(of: b, automatic: WorkspaceSections.codeReviewID) == "s1")

        // Back to what the rules say: nothing stored.
        sections.file(b, in: WorkspaceSections.codeReviewID, automatic: WorkspaceSections.codeReviewID)
        #expect(sections.assignments[b.rawValue.uuidString] == nil)
    }

    @Test("a deleted section sends its workspaces back where the rules put them")
    func suppression() throws {
        var sections = WorkspaceSections()
        try sections.create(name: "Side", id: "s1")
        sections.file(a, in: "s1", automatic: nil)
        try sections.delete("s1")
        #expect(sections.placement(of: a, automatic: nil) == nil)
        #expect(sections.assignments.isEmpty)
        // An assignment to a section that is gone (written elsewhere) is ignored.
        let stale = WorkspaceSections(assignments: [a.rawValue.uuidString: "gone"])
        #expect(stale.placement(of: a, automatic: WorkspaceSections.codeReviewID) == WorkspaceSections.codeReviewID)
    }

    @Test("reorder moves the user's sections, clamped; Code review stays last")
    func ordre() throws {
        var sections = WorkspaceSections()
        try sections.create(name: "One", id: "1")
        try sections.create(name: "Two", id: "2")
        try sections.create(name: "Three", id: "3")
        try sections.reorder("3", by: -1)
        #expect(sections.all.map(\.id) == ["1", "3", "2", WorkspaceSections.codeReviewID])
        try sections.reorder("1", by: -5)
        #expect(sections.custom.map(\.id) == ["1", "3", "2"])
        #expect(throws: WorkspaceSections.Problem.builtIn) { try sections.reorder("Code review", by: -1) }
    }

    @Test("project and none mean back with its project; prune forgets the gone")
    func divers() throws {
        #expect(WorkspaceSections.meansProject("project"))
        #expect(WorkspaceSections.meansProject(" None "))
        #expect(WorkspaceSections.meansProject(nil))
        #expect(!WorkspaceSections.meansProject("code-review"))
        var sections = WorkspaceSections()
        sections.file(a, in: WorkspaceSections.codeReviewID, automatic: nil)
        sections.file(b, in: WorkspaceSections.codeReviewID, automatic: nil)
        sections.prune(keeping: [a])
        #expect(sections.assignments.keys.sorted() == [a.rawValue.uuidString])
        let data = try JSONEncoder().encode(sections)
        #expect(try JSONDecoder().decode(WorkspaceSections.self, from: data) == sections)
    }
}
