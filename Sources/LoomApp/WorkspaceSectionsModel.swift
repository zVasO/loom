import LoomCore
import Foundation

// The sidebar's sections (CODE REVIEW and the user's own): where each
// workspace is filed. The sidebar, the card's "Move to" menu and the agents
// API (`section.*`, `session.setSection`) all go through here.

extension AppModel {

    static let workspaceSectionsKey = "loom.sessions.sections"

    func saveWorkspaceSections() {
        guard let data = try? JSONEncoder().encode(workspaceSections) else { return }
        UserDefaults.standard.set(data, forKey: Self.workspaceSectionsKey)
    }

    /// The workspace a session's card belongs to: a terminal answers its
    /// session, a claude opened in a workspace answers that workspace.
    func workspaceRoot(of id: SessionID) -> SessionID {
        let stack = stackParentID(of: id)
        return workspaceParent(of: stack) ?? stack
    }

    /// Whether the PR sessions are filed under CODE REVIEW at all (the
    /// sidebar's switch, `SessionsView.groupReviews`).
    var groupsReviews: Bool {
        UserDefaults.standard.object(forKey: "loom.sessions.groupReviews") as? Bool ?? true
    }

    /// The section the automatic rules pick for a workspace: CODE REVIEW for
    /// a PR's session, while the switch files them apart.
    func automaticSection(of root: SessionID, reviewIDs: Set<SessionID>? = nil) -> String? {
        guard groupsReviews else { return nil }
        return (reviewIDs ?? codeReviewSessionIDs).contains(root) ? WorkspaceSections.codeReviewID : nil
    }

    /// Where the session's workspace shows: a section id, nil for its project.
    func sectionPlacement(of id: SessionID) -> String? {
        let root = workspaceRoot(of: id)
        return workspaceSections.placement(of: root, automatic: automaticSection(of: root))
    }

    /// Files the session's workspace in `sectionID`, nil: back with its project.
    func fileWorkspace(_ id: SessionID, in sectionID: String?) {
        let root = workspaceRoot(of: id)
        let before = workspaceSections
        workspaceSections.file(root, in: sectionID, automatic: automaticSection(of: root))
        if workspaceSections != before { saveWorkspaceSections() }
    }

    // MARK: - Moving a session between workspaces

    /// Terminals (live or remembered) or browsers of its own: they live in
    /// its card, which a session moved into another workspace no longer has.
    func hasOwnTabs(_ id: SessionID) -> Bool {
        sessions.contains { $0.parentID == id } || dormantShells.contains { $0.parentID == id }
            || browserPanes.contains { $0.parentID == id }
    }

    /// Moves a claude session into the workspace `target` shows in: out of
    /// its own workspace's card, a row of that one. A lone workspace moves
    /// too (its filing goes: it shows where its new workspace shows). It
    /// keeps its folder and branch.
    func moveSession(_ id: SessionID, intoWorkspace target: SessionID) throws {
        let wasWorkspace = workspaceMembership.parent(of: id) == nil
        guard try workspaceMembership.move(id, into: target, hasTabs: hasOwnTabs(id)) else { return }
        saveWorkspaceMembers()
        if wasWorkspace {
            gitTabs.remove(id)
            let before = workspaceSections
            workspaceSections.file(id, in: nil, automatic: nil)
            if workspaceSections != before { saveWorkspaceSections() }
        }
    }

    /// Takes a claude session out of its workspace: a workspace of its own,
    /// its card filed in `sectionID` (nil: with its project). For a session
    /// that is already a workspace, only the filing changes.
    func detachSession(_ id: SessionID, fileIn sectionID: String?) {
        if workspaceMembership.detach(id) { saveWorkspaceMembers() }
        fileWorkspace(id, in: sectionID)
    }

    /// A workspace a session can be moved into, for the "Move to" menus.
    struct WorkspaceChoice: Identifiable, Equatable {
        let id: SessionID
        let title: String
        let projectName: String?
    }

    /// Every workspace listed in the sidebar but the one `id` shows in (and
    /// `id` itself), by project then title.
    func workspaceChoices(for id: SessionID) -> [WorkspaceChoice] {
        let current = workspaceRoot(of: id)
        let live = sessions.filter { !$0.isShell }.map { ($0.id, $0.title, $0.projectID) }
        let asleep = dormantSessions.map { ($0.id, $0.title, $0.projectID) }
        var seen = Set<SessionID>()
        return (live + asleep)
            .filter { workspaceMembership.parent(of: $0.0) == nil && $0.0 != current && $0.0 != id }
            .filter { seen.insert($0.0).inserted }
            .map { WorkspaceChoice(id: $0.0, title: $0.1, projectName: project($0.2)?.name) }
            .sorted { ($0.projectName ?? "\u{10FFFF}", $0.title.lowercased()) < ($1.projectName ?? "\u{10FFFF}", $1.title.lowercased()) }
    }

    @discardableResult
    func createWorkspaceSection(named name: String) throws -> WorkspaceSection {
        let section = try workspaceSections.create(name: name)
        saveWorkspaceSections()
        return section
    }

    @discardableResult
    func renameWorkspaceSection(_ ref: String, to name: String) throws -> WorkspaceSection {
        let section = try workspaceSections.rename(ref, to: name)
        saveWorkspaceSections()
        return section
    }

    @discardableResult
    func deleteWorkspaceSection(_ ref: String) throws -> WorkspaceSection {
        let section = try workspaceSections.delete(ref)
        saveWorkspaceSections()
        return section
    }

    func reorderWorkspaceSection(_ ref: String, by offset: Int) throws {
        let before = workspaceSections
        try workspaceSections.reorder(ref, by: offset)
        if workspaceSections != before { saveWorkspaceSections() }
    }

    /// The project a session belongs to, live or recorded.
    func projectID(ofSession id: SessionID) -> ProjectID? {
        if let live = sessions.first(where: { $0.id == id }) { return live.projectID }
        return allRecords.first { $0.id == id }?.projectID
    }

    /// Every section with the workspaces filed in it, for the API.
    func workspacesBySection() -> [String: [SessionID]] {
        let reviewIDs = codeReviewSessionIDs
        var filed: [String: [SessionID]] = [:]
        let roots = allRecords.filter { $0.state != .archived }.map(\.id)
            .filter { workspaceRoot(of: $0) == $0 }
        for root in roots {
            let auto = automaticSection(of: root, reviewIDs: reviewIDs)
            if let section = workspaceSections.placement(of: root, automatic: auto) {
                filed[section, default: []].append(root)
            }
        }
        return filed
    }
}
