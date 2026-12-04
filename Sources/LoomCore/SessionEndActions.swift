import Foundation

/// An action Loom runs on its own each time a session ends (ADR-0029): a
/// prompt given to a headless claude that resumes a COPY of the session's
/// conversation (`claude -p --resume <native> --fork-session`), so it knows
/// everything that was said without a word added to the session itself.
///
/// The global counterpart of the per-session "When this session ends…"
/// follow-up: that one starts a new visible session, this one does a chore
/// in the background — update the Obsidian note of the ticket, write down
/// where the session got stuck — and reports in Settings.
public struct SessionEndAction: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    /// What claude is asked, placeholders included (`SessionEndActions.placeholders`).
    public var prompt: String
    /// A folder the action reads and writes besides the session's own
    /// (`--add-dir`): the Obsidian vault, a journal's folder. `~` allowed.
    /// Empty: the session's folder only. `{{folder}}` in the prompt.
    public var folder: String
    /// An alias (`sonnet`, `haiku`) or a model id; empty is the user's default.
    public var model: String
    /// Whether it also runs after a PR review session (badge `PR #n` or
    /// `review`) or a workflow step (badge `workflow`): off by default, they
    /// are many and short, and rarely the user's own conversation.
    public var alsoReviewsAndWorkflows: Bool
    /// The preset it was made from, if any: nil for a blank action.
    public var preset: String?

    public init(id: UUID = UUID(), name: String, enabled: Bool = true, prompt: String,
                folder: String = "", model: String = "", alsoReviewsAndWorkflows: Bool = false,
                preset: String? = nil) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.prompt = prompt
        self.folder = folder
        self.model = model
        self.alsoReviewsAndWorkflows = alsoReviewsAndWorkflows
        self.preset = preset
    }

    // Every key optional on read: a file written by an older Loom still loads.
    private enum CodingKeys: String, CodingKey {
        case id, name, enabled, prompt, folder, model, alsoReviewsAndWorkflows, preset
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Action"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        alsoReviewsAndWorkflows = try c.decodeIfPresent(Bool.self, forKey: .alsoReviewsAndWorkflows) ?? false
        preset = try c.decodeIfPresent(String.self, forKey: .preset)
    }

    /// `folder` with `~` expanded and blanks trimmed; nil when empty.
    public func resolvedFolder(home: String = NSHomeDirectory()) -> String? {
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "~" { return home }
        if trimmed.hasPrefix("~/") { return home + String(trimmed.dropFirst(1)) }
        return trimmed
    }
}

/// What an action knows of the session that ended: the values its
/// placeholders take, and what decides whether it runs.
public struct SessionEndContext: Equatable, Sendable {
    public var title: String
    public var project: String?
    public var branch: String?
    /// The folder the session worked in (its worktree, or the project).
    public var directory: String
    public var badges: [String]
    /// The id `claude --resume` accepts.
    public var nativeSessionID: String
    /// The native `.jsonl`, when found.
    public var transcriptPath: String?
    public var endedAt: Date
    /// `completed` (closed by the user, or `exit`), `failed`, `interrupted`.
    public var endState: String

    public init(title: String, project: String? = nil, branch: String? = nil, directory: String,
                badges: [String] = [], nativeSessionID: String, transcriptPath: String? = nil,
                endedAt: Date = Date(), endState: String = "completed") {
        self.title = title
        self.project = project
        self.branch = branch
        self.directory = directory
        self.badges = badges
        self.nativeSessionID = nativeSessionID
        self.transcriptPath = transcriptPath
        self.endedAt = endedAt
        self.endState = endState
    }

    /// A session Loom opened on its own terms: a PR review (`PR #n`, the
    /// `review` of a worktree) or a workflow step (`workflow`).
    public var isReviewOrWorkflow: Bool {
        badges.contains { badge in
            let lower = badge.lowercased()
            return lower == "review" || lower == "workflow" || lower.hasPrefix("pr #")
        }
    }
}

/// One run of an action, as Settings lists it (newest first, bounded).
public struct SessionEndRun: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case running, succeeded, failed
    }

    public var id: UUID
    public var actionID: UUID
    public var actionName: String
    public var sessionTitle: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var outcome: Outcome
    /// claude's last answer (what it did), or why it failed — first 2 000 characters.
    public var message: String
    public var costUSD: Double?

    public init(id: UUID = UUID(), actionID: UUID, actionName: String, sessionTitle: String,
                startedAt: Date = Date(), finishedAt: Date? = nil, outcome: Outcome = .running,
                message: String = "", costUSD: Double? = nil) {
        self.id = id
        self.actionID = actionID
        self.actionName = actionName
        self.sessionTitle = sessionTitle
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outcome = outcome
        self.message = message
        self.costUSD = costUSD
    }
}

/// What Settings edits, kept in `session-end-actions.json`.
public struct SessionEndActionState: Codable, Equatable, Sendable {
    public var actions: [SessionEndAction]
    /// Newest first, at most `SessionEndActions.keptRuns`.
    public var runs: [SessionEndRun]

    public init(actions: [SessionEndAction] = [], runs: [SessionEndRun] = []) {
        self.actions = actions
        self.runs = runs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        actions = try c.decodeIfPresent([SessionEndAction].self, forKey: .actions) ?? []
        runs = try c.decodeIfPresent([SessionEndRun].self, forKey: .runs) ?? []
    }

    /// A run started or finished: replaces the one with its id, else goes first.
    public mutating func record(_ run: SessionEndRun) {
        if let index = runs.firstIndex(where: { $0.id == run.id }) {
            runs[index] = run
        } else {
            runs.insert(run, at: 0)
        }
        if runs.count > SessionEndActions.keptRuns {
            runs.removeLast(runs.count - SessionEndActions.keptRuns)
        }
    }
}

public enum SessionEndActions {

    public static let keptRuns = 30
    /// How long one action may run before Loom stops it.
    public static let timeout: TimeInterval = 10 * 60
    /// What runs without a permission prompt nobody would answer: reading
    /// and writing files, in the session's folder and the action's.
    public static let allowedTools = ["Read", "Edit", "Write", "Glob", "Grep"]

    /// Appended to Claude Code's system prompt for every action run.
    public static let systemPrompt = """
    You are running in the background, after the user closed this Loom session. \
    Nobody will read or answer you in this conversation: do not ask questions, \
    do not wait for confirmation, do not touch the code of the project. Do only \
    what the instruction below asks, with the file tools, then end with one or \
    two sentences saying what you changed (or that there was nothing to do).
    """

    public static let placeholders = [
        "{{title}}", "{{project}}", "{{branch}}", "{{directory}}", "{{folder}}",
        "{{session}}", "{{transcript}}", "{{date}}", "{{datetime}}", "{{state}}",
    ]

    /// The prompt with its placeholders filled. An unknown `{{…}}` stays as typed.
    public static func render(_ template: String, context: SessionEndContext, folder: String?,
                              timeZone: TimeZone = .current) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = timeZone
        day.dateFormat = "yyyy-MM-dd"
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = timeZone
        stamp.dateFormat = "yyyy-MM-dd HH:mm"
        let values: [String: String] = [
            "{{title}}": context.title,
            "{{project}}": context.project ?? "(no project)",
            "{{branch}}": context.branch ?? "(no branch)",
            "{{directory}}": context.directory,
            "{{folder}}": folder ?? context.directory,
            "{{session}}": context.nativeSessionID,
            "{{transcript}}": context.transcriptPath ?? "(not found)",
            "{{date}}": day.string(from: context.endedAt),
            "{{datetime}}": stamp.string(from: context.endedAt),
            "{{state}}": context.endState,
        ]
        var text = template
        for (key, value) in values {
            text = text.replacingOccurrences(of: key, with: value)
        }
        return text
    }

    /// The actions that run for this session, in the order Settings lists them.
    public static func applicable(_ actions: [SessionEndAction],
                                  to context: SessionEndContext) -> [SessionEndAction] {
        actions.filter { action in
            action.enabled
                && !action.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (action.alsoReviewsAndWorkflows || !context.isReviewOrWorkflow)
        }
    }

    // MARK: Presets

    public struct Preset: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let summary: String
        /// What the folder field asks for; nil when the preset needs none.
        public let folderHint: String?
        public let prompt: String

        public func makeAction() -> SessionEndAction {
            SessionEndAction(name: name, prompt: prompt, preset: id)
        }
    }

    public static let obsidianNote = Preset(
        id: "obsidian-note",
        name: "Update the Obsidian note",
        summary: "Brings the note of the ticket this session worked on up to date in your vault.",
        folderHint: "Your Obsidian vault",
        prompt: """
        Keep the Obsidian note of the work done in this session up to date.

        The vault is {{folder}}. Session: "{{title}}", project {{project}}, branch {{branch}}, ended {{datetime}}.

        1. Find the note this session belongs to: the ticket or issue key mentioned in the \
        conversation or in the branch name (e.g. ABC-123, #42), else the note whose title or \
        front matter matches the branch or the session title. Search the whole vault (Glob, Grep).
        2. If there is none, create one in the vault's folder where similar ticket notes live \
        (or at the root), named after the ticket key and a short title, with front matter \
        (ticket, project, branch, status, updated).
        3. Update it without rewriting what the user wrote by hand:
           - front matter: status, updated: {{date}}, branch, links to the PR if one was opened;
           - a "Status" section: where the work stands now, in two or three sentences;
           - decisions taken in this session, and why;
           - what is left to do, as a checklist (tick what got done);
           - a dated log line: {{date}} — what this session did, in one sentence.
        Write in the language the note already uses (French if the note is new and the \
        conversation was in French). Use [[wikilinks]] for notes that exist.

        If the session did nothing worth noting (no real work, a few messages), change nothing.
        """)

    public static let frictionJournal = Preset(
        id: "friction-journal",
        name: "Log what slowed the session",
        summary: "Notes where your requests were unclear, implicit or wrong, to improve how you work with Claude.",
        folderHint: "Where the journal lives (a vault folder works)",
        prompt: """
        Review this whole conversation as a coach of the USER (not of yourself), and log what \
        made it slower or worse than it had to be on the user's side.

        Look for:
        - unclear requests: several readings possible, a goal never stated;
        - implicit expectations: something the user wanted but never asked for, revealed by a correction later;
        - wrong statements: the user affirmed something false (about the code, a tool, the facts) and it cost time;
        - missing context: a file, a constraint, a decision you had to discover or ask for;
        - changes of mind, back-and-forth on the same point;
        - what went well and is worth repeating.

        Append ONE entry to {{folder}}/Loom friction log.md (create the file with a one-line \
        introduction if it does not exist; never rewrite earlier entries). The entry, in the \
        language of the conversation:

        ## {{datetime}} — {{title}}
        - project: {{project}} · branch: {{branch}} · session: {{session}}
        - friction score: 0 to 5 (0 = smooth)
        - tags: among #unclear #implicit #wrong-claim #missing-context #changed-mind #scope-creep
        ### Blocking points
        For each one: what the user wrote (a short quote), why it slowed things down, and how \
        to phrase it next time (one concrete sentence).
        ### Worth keeping
        One or two things the user did that worked.
        ### One habit to try
        A single, specific change for the next sessions.

        Be honest and specific, quote the user, no flattery. If the session was too short to \
        judge (a few messages), write the entry with "friction score: n/a" and nothing else.
        """)

    public static let presets: [Preset] = [obsidianNote, frictionJournal]

    public static func preset(id: String?) -> Preset? {
        presets.first { $0.id == id }
    }
}

/// Reads and writes `session-end-actions.json` in Loom's support folder.
public struct SessionEndActionStore: Sendable {
    private let url: URL

    public init(directory: URL) {
        url = directory.appendingPathComponent("session-end-actions.json")
    }

    public func load() -> SessionEndActionState {
        guard let data = try? Data(contentsOf: url),
              let state = try? Self.decoder.decode(SessionEndActionState.self, from: data)
        else { return SessionEndActionState() }
        return state
    }

    public func save(_ state: SessionEndActionState) {
        guard let data = try? Self.encoder.encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
