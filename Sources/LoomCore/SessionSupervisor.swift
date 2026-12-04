import Foundation

// The session supervisor: a claude session Loom wakes every few minutes to go
// over the person's sessions — which one waits on them, which one waits on
// someone else (a PO's answer on a ticket, a reviewer) and whether that answer
// came, which names and sections would make the sidebar easier to read.
//
// Loom hands it a brief (the sessions, their sections, the last lines of each
// conversation) and reads back a report it writes to a file. Everything here
// is pure: the app builds the brief, waits on the session and applies what
// the person accepts.

/// The supervisor's settings, edited in Settings › Sessions › Supervisor.
public struct SupervisorSettings: Codable, Equatable, Sendable {
    /// Off by default: a claude session at work every few minutes costs tokens.
    public var enabled: Bool
    /// Minutes between two passes.
    public var intervalMinutes: Int
    /// On: renames and moves apply as the supervisor writes them, no approval.
    public var autoApply: Bool
    /// The person's prompt; nil for the default.
    public var promptTemplate: String?
    /// Tools the background pass may use besides the base ones, comma or
    /// line separated: the person's tracker's MCP server (`mcp__atlassian`).
    public var extraAllowedTools: String?
    /// The model of the passes; nil: claude's default.
    public var model: String?

    /// What a pass may use without a permission prompt nobody would answer:
    /// reading, writing its report, read-only gh.
    public static let baseAllowedTools = [
        "Read", "Glob", "Grep", "Write",
        "Bash(gh issue view:*)", "Bash(gh issue list:*)", "Bash(gh pr view:*)", "Bash(gh pr list:*)",
        "Bash(gh pr checks:*)",
    ]

    /// `extraAllowedTools` as a list.
    public var extraTools: [String] {
        (extraAllowedTools ?? "")
            .split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    public var trimmedModel: String? {
        let text = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    public static let intervalRange = 5...240
    public static let defaultInterval = 15

    public init(enabled: Bool = false, intervalMinutes: Int = SupervisorSettings.defaultInterval, autoApply: Bool = false,
                promptTemplate: String? = nil) {
        self.enabled = enabled
        self.intervalMinutes = Self.clampedInterval(intervalMinutes)
        self.autoApply = autoApply
        self.promptTemplate = promptTemplate
    }

    public static func clampedInterval(_ minutes: Int) -> Int {
        min(max(minutes, intervalRange.lowerBound), intervalRange.upperBound)
    }

    public var interval: TimeInterval { TimeInterval(Self.clampedInterval(intervalMinutes) * 60) }

    /// Whether a pass is owed at `now`, the last one having started at `lastRun`.
    public func isDue(lastRun: Date?, now: Date) -> Bool {
        guard enabled else { return false }
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= interval
    }
}

/// What Loom hands the supervisor: one JSON file, rewritten before each pass.
public struct SupervisorBrief: Codable, Equatable, Sendable {

    public struct Section: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// One line of a conversation: who spoke, what they said (cut short).
    public struct Line: Codable, Equatable, Sendable {
        public var role: String
        public var text: String
        public init(role: String, text: String) {
            self.role = role
            self.text = text
        }
    }

    public struct Session: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        /// working, needs_input, idle, completed, failed, interrupted.
        public var state: String
        public var project: String?
        public var branch: String?
        public var badges: [String]
        /// The section the session's workspace is filed in; nil: with its project.
        public var section: String?
        /// The workspace's root session: sessions sharing one are one card.
        public var workspace: String
        public var createdAt: String
        /// The conversation's file, for a closer look.
        public var conversationFile: String?
        /// The last lines of its conversation, oldest first.
        public var recent: [Line]

        public init(id: String, title: String, state: String, project: String? = nil, branch: String? = nil,
                    badges: [String] = [], section: String? = nil, workspace: String, createdAt: String,
                    conversationFile: String? = nil, recent: [Line] = []) {
            self.id = id
            self.title = title
            self.state = state
            self.project = project
            self.branch = branch
            self.badges = badges
            self.section = section
            self.workspace = workspace
            self.createdAt = createdAt
            self.conversationFile = conversationFile
            self.recent = recent
        }
    }

    public var generatedAt: String
    public var sections: [Section]
    public var sessions: [Session]
    /// What the last pass found: the supervisor checks again what still waits.
    public var previousFindings: [SupervisorFinding]
    /// Proposals the person turned down: not to be proposed again.
    public var dismissed: [SupervisorProposal]

    public init(generatedAt: String, sections: [Section], sessions: [Session],
                previousFindings: [SupervisorFinding] = [], dismissed: [SupervisorProposal] = []) {
        self.generatedAt = generatedAt
        self.sections = sections
        self.sessions = sessions
        self.previousFindings = previousFindings
        self.dismissed = dismissed
    }

    /// At most this many sessions, the most recent first: the brief stays readable.
    public static let maxSessions = 60
    /// Lines of conversation per session, and characters per line.
    public static let maxLines = 6
    public static let maxLineLength = 600

    /// A conversation's last lines, as the brief carries them: the user's
    /// and claude's words only, each cut to `maxLineLength`.
    public static func recentLines(_ lines: [Line]) -> [Line] {
        lines.suffix(maxLines).map { line in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return Line(role: line.role, text: text.count > maxLineLength
                        ? String(text.prefix(maxLineLength)) + "…" : text)
        }
    }

    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(self)
    }
}

/// Where one session stands, as the supervisor read it.
public struct SupervisorFinding: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable, CaseIterable {
        /// The person has to act: a question, a permission, a decision.
        case needsYou = "needs_you"
        /// Someone else has to act first: a PO, a reviewer, a CI.
        case waitingOnOthers = "waiting_on_others"
        /// What it waited for came (the PO answered): back to the person.
        case unblocked
        /// Working, or nothing to do for now.
        case onTrack = "on_track"
        /// Its work is over: merged, shipped, abandoned.
        case done

        /// Whether the person should hear of it.
        public var wantsAttention: Bool { self == .needsYou || self == .unblocked }
    }

    public var id: String { sessionId }
    public var sessionId: String
    public var status: Status
    /// Who or what it waits on: "PO", "review from Alice", "CI".
    public var waitingOn: String?
    /// Where to look: a ticket key, a PR or a link.
    public var reference: String?
    /// One or two sentences.
    public var summary: String

    public init(sessionId: String, status: Status, waitingOn: String? = nil, reference: String? = nil,
                summary: String) {
        self.sessionId = sessionId
        self.status = status
        self.waitingOn = waitingOn
        self.reference = reference
        self.summary = summary
    }
}

/// A change to the sidebar the supervisor suggests: a new name, a new section.
public struct SupervisorProposal: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// A new title for the session (a workspace takes its root's).
        case rename
        /// The session's workspace into a section, created if missing;
        /// "project": back with its project.
        case file
    }

    public var id: String
    public var kind: Kind
    public var sessionId: String
    /// `rename`: the new title.
    public var title: String?
    /// `file`: a section name or id, or "project".
    public var section: String?
    public var reason: String?

    public init(id: String = UUID().uuidString.lowercased(), kind: Kind, sessionId: String,
                title: String? = nil, section: String? = nil, reason: String? = nil) {
        self.id = id
        self.kind = kind
        self.sessionId = sessionId
        self.title = title
        self.section = section
        self.reason = reason
    }

    /// The same change, whatever its id: a dismissed one is not proposed again.
    public func sameChange(as other: SupervisorProposal) -> Bool {
        kind == other.kind && sessionId == other.sessionId
            && (title ?? "").lowercased() == (other.title ?? "").lowercased()
            && (section ?? "").lowercased() == (other.section ?? "").lowercased()
    }
}

/// What the supervisor wrote back.
public struct SupervisorReport: Equatable, Sendable {
    public var findings: [SupervisorFinding]
    public var proposals: [SupervisorProposal]

    public init(findings: [SupervisorFinding] = [], proposals: [SupervisorProposal] = []) {
        self.findings = findings
        self.proposals = proposals
    }

    public static let maxFindings = 200
    public static let maxProposals = 60
    public static let summaryMaxLength = 400
    public static let titleMaxLength = 80
    public static let shortFieldMaxLength = 120

    /// Reads the report as claude wrote it: bare JSON, fenced, or with prose
    /// around it. Rows naming an unknown session or an unknown status are
    /// dropped, texts are made one bounded line, a rename to the current
    /// title or a move to the current section is left out, as is a change
    /// the person dismissed. nil when there is no object at all.
    public static func parse(_ text: String, brief: SupervisorBrief) -> SupervisorReport? {
        guard let object = LenientJSON.object(in: text) else { return nil }
        let sessions = Dictionary(brief.sessions.map { ($0.id.lowercased(), $0) }) { first, _ in first }

        var findings: [SupervisorFinding] = []
        var seen = Set<String>()
        for row in (object["findings"] as? [[String: Any]] ?? []) {
            guard let id = (row["sessionId"] as? String ?? row["session_id"] as? String)?.lowercased(),
                  let session = sessions[id], !seen.contains(id),
                  let status = status(row["status"]) else { continue }
            seen.insert(id)
            findings.append(SupervisorFinding(
                sessionId: session.id, status: status,
                waitingOn: line(row["waitingOn"] ?? row["waiting_on"], max: shortFieldMaxLength),
                reference: line(row["reference"], max: shortFieldMaxLength),
                summary: line(row["summary"], max: summaryMaxLength) ?? ""))
            if findings.count == maxFindings { break }
        }

        var proposals: [SupervisorProposal] = []
        for row in (object["proposals"] as? [[String: Any]] ?? []) {
            guard let id = (row["sessionId"] as? String ?? row["session_id"] as? String)?.lowercased(),
                  let session = sessions[id],
                  let kind = SupervisorProposal.Kind(rawValue: (row["kind"] as? String ?? "").lowercased())
            else { continue }
            let reason = line(row["reason"], max: summaryMaxLength)
            let proposal: SupervisorProposal
            switch kind {
            case .rename:
                guard let title = line(row["title"], max: titleMaxLength),
                      title != session.title else { continue }
                proposal = SupervisorProposal(kind: .rename, sessionId: session.id, title: title, reason: reason)
            case .file:
                guard let section = line(row["section"], max: WorkspaceSections.nameMaxLength) else { continue }
                if isCurrentPlacement(section, of: session, sections: brief.sections) { continue }
                proposal = SupervisorProposal(kind: .file, sessionId: session.id, section: section, reason: reason)
            }
            if proposals.contains(where: { $0.sameChange(as: proposal) })
                || brief.dismissed.contains(where: { $0.sameChange(as: proposal) }) { continue }
            // One rename and one move per session: the last word wins.
            proposals.removeAll { $0.kind == proposal.kind && $0.sessionId == proposal.sessionId }
            proposals.append(proposal)
            if proposals.count == maxProposals { break }
        }
        return SupervisorReport(findings: findings, proposals: proposals)
    }

    /// Whether filing in `ref` changes nothing for the session.
    static func isCurrentPlacement(_ ref: String, of session: SupervisorBrief.Session,
                                   sections: [SupervisorBrief.Section]) -> Bool {
        if WorkspaceSections.meansProject(ref) { return session.section == nil }
        guard let current = session.section else { return false }
        let folded = ref.lowercased()
        return sections.contains { ($0.id == current || $0.name.lowercased() == current.lowercased())
            && ($0.id.lowercased() == folded || $0.name.lowercased() == folded) }
            || current.lowercased() == folded
    }

    private static func status(_ value: Any?) -> SupervisorFinding.Status? {
        guard let raw = value as? String else { return nil }
        let key = raw.lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")
        if let status = SupervisorFinding.Status(rawValue: key) { return status }
        switch key {
        case "needsyou", "needs_input", "waiting_on_you", "action_required": return .needsYou
        case "waitingonothers", "waiting", "blocked", "waiting_on_third_party": return .waitingOnOthers
        case "answered", "unblock": return .unblocked
        case "ontrack", "working", "idle", "ok": return .onTrack
        case "finished", "merged", "closed": return .done
        default: return nil
        }
    }

    /// One printable line, whitespace collapsed, cut to `max`; nil when empty.
    static func line(_ value: Any?, max: Int) -> String? {
        guard let raw = value as? String else { return nil }
        let text = WorkspaceSections.sanitizedName(raw)
        guard !text.isEmpty else { return nil }
        return text.count > max ? String(text.prefix(max - 1)) + "…" : text
    }

    /// The findings worth a notification: those that want the person and
    /// did not, or not for that reason, at the last pass.
    public static func news(previous: [SupervisorFinding], current: [SupervisorFinding]) -> [SupervisorFinding] {
        let before = Dictionary(previous.map { ($0.sessionId, $0) }) { first, _ in first }
        return current.filter { finding in
            guard finding.status.wantsAttention else { return false }
            guard let old = before[finding.sessionId] else { return true }
            return old.status != finding.status
        }
    }
}

/// The prompt typed into the supervisor session at each pass.
public enum SupervisorPrompt {

    public static let placeholders = ["{{brief}}", "{{report}}", "{{auto}}"]

    public static let defaultTemplate = """
    You are the person's session supervisor in Loom, running in the background. Every few minutes Loom asks you to go over their coding sessions. Read the brief at {{brief}}: their sessions (title, state, project, branch, badges, section, workspace, the last lines of each conversation, the conversation file for a closer look), the sidebar's sections, what you found last time, and the proposals they turned down.

    For each session that is not archived:
    1. Work out where it stands. "needs_you": the person must answer a question, grant a permission or make a decision. "waiting_on_others": the work waits on someone else — a product owner's answer on a ticket, a code review, a CI run. "unblocked": it was waiting on someone else and the answer has come. "on_track": it is working, or nothing is owed. "done": its work is over (merged, shipped, dropped).
    2. When it waits on someone else, check whether the answer came: open the ticket and its comments with the tools you have (an issue tracker's MCP tools such as Jira, Linear or GitHub, or `gh issue view`, `gh pr view --comments`), compare with when the session started waiting. Say what you looked at in the summary.
    3. Suggest a clearer sidebar, only where it helps: a short title that says what the session is for (keep the ticket key when there is one, e.g. "DP-123 · Export CSV"), and a section to file its workspace in (an existing one, or a new name to create; "project" puts it back with its project). Sessions of one workspace share one card: suggest the move for its root session. Never repeat a proposal they turned down. {{auto}}

    You only read. Do not type into other sessions, do not post on tickets or pull requests, do not commit, do not change files outside the report.

    As your last step, write your report to {{report}} as JSON, and nothing else in that file:

    {"findings": [{"sessionId": "…", "status": "needs_you" | "waiting_on_others" | "unblocked" | "on_track" | "done", "waitingOn": "PO", "reference": "DP-123", "summary": "One or two sentences, in the language the person uses in their sessions."}], "proposals": [{"kind": "rename", "sessionId": "…", "title": "…", "reason": "…"}, {"kind": "file", "sessionId": "…", "section": "…", "reason": "…"}]}

    Then end with a two-line recap.
    """

    /// The template (the person's, or the default) with the paths filled in.
    public static func render(template: String?, briefPath: String, reportPath: String, autoApply: Bool) -> String {
        let source = template?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? template! : defaultTemplate
        let auto = autoApply
            ? "Your proposals apply at once, without the person's approval: propose only changes you are sure of."
            : "The person approves each proposal in Loom."
        return source
            .replacingOccurrences(of: "{{brief}}", with: briefPath)
            .replacingOccurrences(of: "{{report}}", with: reportPath)
            .replacingOccurrences(of: "{{auto}}", with: auto)
    }
}
