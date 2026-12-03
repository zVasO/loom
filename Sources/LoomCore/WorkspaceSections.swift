import Foundation

/// A section of the Workspaces sidebar the user files workspaces in, below
/// the projects: CODE REVIEW, built in, and any number of their own.
public struct WorkspaceSection: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// The user's sections and where each workspace is filed — a display
/// preference, like the order of the cards. A workspace is filed by the id
/// of its root session; its claude sessions, terminals and browsers follow it.
///
/// Where a workspace shows: the section it was explicitly filed in, when that
/// section still exists; otherwise wherever the automatic rules put it (CODE
/// REVIEW for a PR's sessions, WORKFLOWS for a run's); otherwise its project.
/// Filed "with its project" is explicit too: it beats the automatic rules.
public struct WorkspaceSections: Codable, Equatable, Sendable {
    /// CODE REVIEW: always there, never renamed or deleted.
    public static let codeReviewID = "code-review"
    public static let codeReview = WorkspaceSection(id: codeReviewID, name: "Code review")
    /// Filed with its project on purpose — out of every section, CODE
    /// REVIEW's automatic rule included.
    public static let projectID = "project"
    public static let nameMaxLength = 32
    public static let maxCount = 24

    /// The user's own sections, in display order.
    public private(set) var custom: [WorkspaceSection]
    /// Workspace root session (UUID string) → section id, or `projectID`.
    public private(set) var assignments: [String: String]

    public init(custom: [WorkspaceSection] = [], assignments: [String: String] = [:]) {
        self.custom = custom
        self.assignments = assignments
    }

    public enum Problem: Error, Equatable, Sendable, CustomStringConvertible {
        case emptyName
        case nameTooLong
        case nameTaken(String)
        case full
        case notFound(String)
        case builtIn

        public var description: String {
            switch self {
            case .emptyName: return "a section name must not be empty"
            case .nameTooLong: return "a section name is one short line (\(WorkspaceSections.nameMaxLength) characters at most)"
            case .nameTaken(let name): return "section \(name) already exists"
            case .full: return "at most \(WorkspaceSections.maxCount) sections: reuse one"
            case .notFound(let ref): return "no section \(ref)"
            case .builtIn: return "Code review is Loom's own section: it cannot be renamed or deleted"
            }
        }
    }

    /// Every section, in display order: the user's, then CODE REVIEW.
    public var all: [WorkspaceSection] { custom + [Self.codeReview] }

    /// One printable line, whitespace collapsed.
    public static func sanitizedName(_ raw: String) -> String {
        let printable = String(String.UnicodeScalarView(raw.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0
        }))
        return printable.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A section by its id, or by its name (case ignored). "project" and
    /// "none" name no section: nil, so callers can test for them first.
    public func section(_ ref: String) -> WorkspaceSection? {
        let text = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if let byID = all.first(where: { $0.id == text }) { return byID }
        let folded = text.lowercased()
        return all.first { $0.name.lowercased() == folded }
    }

    /// "project", "none" or empty: back with its project.
    public static func meansProject(_ ref: String?) -> Bool {
        guard let ref else { return true }
        let text = ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.isEmpty || text == projectID || text == "none"
    }

    private func checkedName(_ raw: String, except id: String? = nil) throws -> String {
        let name = Self.sanitizedName(raw)
        guard !name.isEmpty else { throw Problem.emptyName }
        guard name.count <= Self.nameMaxLength else { throw Problem.nameTooLong }
        if let other = section(name), other.id != id { throw Problem.nameTaken(other.name) }
        guard !Self.meansProject(name) else { throw Problem.nameTaken(name) }
        return name
    }

    @discardableResult
    public mutating func create(name raw: String, id: String = UUID().uuidString.lowercased()) throws -> WorkspaceSection {
        guard custom.count < Self.maxCount else { throw Problem.full }
        let section = WorkspaceSection(id: id, name: try checkedName(raw))
        custom.append(section)
        return section
    }

    @discardableResult
    public mutating func rename(_ ref: String, to raw: String) throws -> WorkspaceSection {
        guard let found = section(ref) else { throw Problem.notFound(ref) }
        guard found.id != Self.codeReviewID else { throw Problem.builtIn }
        let name = try checkedName(raw, except: found.id)
        guard let index = custom.firstIndex(where: { $0.id == found.id }) else { throw Problem.notFound(ref) }
        custom[index].name = name
        return custom[index]
    }

    /// The section goes; its workspaces go back where the rules put them.
    @discardableResult
    public mutating func delete(_ ref: String) throws -> WorkspaceSection {
        guard let found = section(ref) else { throw Problem.notFound(ref) }
        guard found.id != Self.codeReviewID else { throw Problem.builtIn }
        custom.removeAll { $0.id == found.id }
        assignments = assignments.filter { $0.value != found.id }
        return found
    }

    /// Moves one of the user's sections by `offset` places (-1 up, +1 down),
    /// clamped to the list. CODE REVIEW stays last.
    public mutating func reorder(_ ref: String, by offset: Int) throws {
        guard let found = section(ref) else { throw Problem.notFound(ref) }
        guard let from = custom.firstIndex(where: { $0.id == found.id }) else { throw Problem.builtIn }
        let to = min(max(from + offset, 0), custom.count - 1)
        guard to != from else { return }
        let moving = custom.remove(at: from)
        custom.insert(moving, at: to)
    }

    /// Files `workspace` in `sectionID` (`nil`: with its project).
    /// `automatic`: the section the rules would pick for it — an explicit
    /// choice is stored only where it differs from them.
    public mutating func file(_ workspace: SessionID, in sectionID: String?, automatic: String?) {
        let key = workspace.rawValue.uuidString
        let wanted = sectionID ?? Self.projectID
        if wanted == (automatic ?? Self.projectID) {
            assignments.removeValue(forKey: key)
        } else {
            assignments[key] = wanted
        }
    }

    /// Where `workspace` shows: a section id, or nil for its project.
    /// `automatic`: the section the rules pick for it, if any.
    public func placement(of workspace: SessionID, automatic: String?) -> String? {
        guard let explicit = assignments[workspace.rawValue.uuidString] else { return automatic }
        if explicit == Self.projectID { return nil }
        // A section deleted elsewhere: the rules again.
        return all.contains { $0.id == explicit } ? explicit : automatic
    }

    /// Forgets the workspaces that no longer exist.
    public mutating func prune(keeping known: Set<SessionID>) {
        let keys = Set(known.map(\.rawValue.uuidString))
        assignments = assignments.filter { keys.contains($0.key) }
    }
}
