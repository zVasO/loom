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
