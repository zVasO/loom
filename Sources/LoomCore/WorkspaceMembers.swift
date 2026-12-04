import Foundation

/// Which workspace card each claude session is filed in: a member session →
/// the root session of the workspace that holds it. A session absent from
/// the map is a workspace of its own (its card, its title). A display link:
/// a member keeps its own folder, branch, conversation and Resume — moved
/// into another workspace, it runs where it always ran.
///
/// Moving a session: into another workspace (it becomes one of its rows),
/// or out of its own (it becomes a workspace — a card of its own).
public struct WorkspaceMembers: Codable, Equatable, Sendable {
    /// Member session → workspace root session.
    public private(set) var parents: [SessionID: SessionID]

    public init(_ parents: [SessionID: SessionID] = [:]) {
        self.parents = parents
    }

    public enum Problem: Error, Equatable, Sendable, CustomStringConvertible {
        /// Moved into the workspace it is: nowhere to go.
        case sameWorkspace
        /// A workspace that holds other claude sessions: they stay with it.
        case holdsSessions(Int)
        /// A workspace with its own terminals or browsers: they live in its card.
        case holdsTabs

        public var description: String {
            switch self {
            case .sameWorkspace:
                return "a session cannot be moved into its own workspace"
            case .holdsSessions(let count):
                return "this workspace holds \(count) other claude session\(count == 1 ? "" : "s"): "
                    + "move them out first, or move them one by one into the other workspace"
            case .holdsTabs:
                return "this workspace has terminals or browsers of its own: close them first"
            }
        }
    }

    /// The workspace a session's row is in, nil when it is a workspace itself.
    public func parent(of id: SessionID) -> SessionID? { parents[id] }

    /// The root of the workspace `id` shows in: its parent, or itself.
    public func root(of id: SessionID) -> SessionID { parents[id] ?? id }

    /// The claude sessions filed in `root`'s workspace.
    public func members(of root: SessionID) -> [SessionID] {
        parents.filter { $0.value == root }.map(\.key)
    }

    /// Files a new member (a claude opened in the workspace): it goes to the
    /// root of `workspace`, never under another member.
    public mutating func add(_ id: SessionID, to workspace: SessionID) {
        let root = root(of: workspace)
        guard root != id else { return }
        parents[id] = root
    }

    /// Moves `id` into the workspace `target` shows in. A member leaves its
    /// workspace for that one; a workspace of its own becomes a member — only
    /// when it is alone (`hasTabs`: terminals, browsers or a Git tab of its
    /// own, which live in its card). Returns whether anything changed.
    @discardableResult
    public mutating func move(_ id: SessionID, into target: SessionID, hasTabs: Bool = false) throws -> Bool {
        let root = root(of: target)
        guard root != id else { throw Problem.sameWorkspace }
        if parents[id] == root { return false }
        if parents[id] == nil {
            let held = members(of: id).count
            guard held == 0 else { throw Problem.holdsSessions(held) }
            guard !hasTabs else { throw Problem.holdsTabs }
        }
        parents[id] = root
        return true
    }

    /// Takes `id` out of its workspace: a workspace of its own from now on.
    /// Returns whether it was a member.
    @discardableResult
    public mutating func detach(_ id: SessionID) -> Bool {
        parents.removeValue(forKey: id) != nil
    }

    /// Forgets the members whose session, or whose workspace, is gone.
    public mutating func prune(keeping known: Set<SessionID>) {
        parents = parents.filter { known.contains($0.key) && known.contains($0.value) }
    }
}
