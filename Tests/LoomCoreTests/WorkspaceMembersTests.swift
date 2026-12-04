import Testing
import Foundation
import LoomCore

// Moving a claude session between workspaces: into another one's card, or
// out of its own — a workspace of its own.

@Suite("WorkspaceMembers — moving a session between workspaces")
struct WorkspaceMembersTests {

    private let dp1 = SessionID(), dp2 = SessionID(), side = SessionID(), lone = SessionID()

    @Test("a member moves into another workspace: one row less here, one more there")
    func versUnAutreWorkspace() throws {
        var members = WorkspaceMembers([side: dp1])
        let moved = try members.move(side, into: dp2)
        #expect(moved)
        #expect(members.parent(of: side) == dp2)
        #expect(members.members(of: dp1).isEmpty)
        #expect(members.members(of: dp2) == [side])
        let again = try members.move(side, into: dp2)
        #expect(!again, "already there: nothing changes")
    }

    @Test("dropped on a member's row, a session joins that member's workspace, never nests under it")
    func jamaisImbrique() throws {
        let other = SessionID()
        var members = WorkspaceMembers([side: dp1])
        try members.move(other, into: side)
        #expect(members.parent(of: other) == dp1)
        members.add(lone, to: side)
        #expect(members.parent(of: lone) == dp1)
    }

    @Test("a lone workspace becomes a row of another; one with sessions or tabs stays a workspace")
    func workspaceSeul() throws {
        var members = WorkspaceMembers([side: dp1])
        let joined = try members.move(lone, into: dp2)
        #expect(joined)
        #expect(members.root(of: lone) == dp2)
        #expect(throws: WorkspaceMembers.Problem.holdsSessions(1)) { try members.move(dp1, into: dp2) }
        #expect(throws: WorkspaceMembers.Problem.holdsTabs) {
            try members.move(SessionID(), into: dp2, hasTabs: true)
        }
        #expect(throws: WorkspaceMembers.Problem.sameWorkspace) { try members.move(dp1, into: side) }
        #expect(throws: WorkspaceMembers.Problem.sameWorkspace) { try members.move(dp2, into: dp2) }
    }

    @Test("detached, a member is a workspace of its own; a workspace has nothing to leave")
    func detacher() {
        var members = WorkspaceMembers([side: dp1])
        let detached = members.detach(side)
        #expect(detached)
        #expect(members.parent(of: side) == nil && members.root(of: side) == side)
        let nothing = members.detach(dp1)
        #expect(!nothing)
    }

    @Test("prune: a member whose session or workspace is gone leaves the map")
    func elagage() {
        var members = WorkspaceMembers([side: dp1, lone: dp2])
        members.prune(keeping: [side, dp1, lone])
        #expect(members.parents == [side: dp1])
    }
}
