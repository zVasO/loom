import Foundation
import LoomCore

/// v4 — PR review: everything goes through the user's authenticated `gh` CLI.
/// JSON parsing is pure (the tested seam); process execution mirrors GitService.
public struct GitHubService: Sendable {

    /// GUI apps do not inherit the shell PATH: well-known locations only.
    public static let ghPath: URL? = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
        .map(URL.init(fileURLWithPath:))
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }

    public static var isAvailable: Bool { ghPath != nil }

    public init() {}

    // MARK: - Value types

    public struct PullRequest: Sendable, Equatable, Identifiable, Codable {
        public var id: Int { number }
        public let number: Int
        public let title: String
        public let author: String
        public let branch: String
        /// The branch the PR wants to merge INTO (baseRefName).
        public let baseBranch: String
        public let reviewDecision: String
        public let checksPassing: Bool
        public let isDraft: Bool
        public let updatedAt: String
        public let url: String
        /// Requested reviewers: a login, or `team/<slug>` for a team request.
        public let reviewers: [String]
        public let assignees: [String]
        public let labels: [Label]
        /// One entry per reviewer, their LAST review — who approved, who asked
        /// for changes, who only commented.
        public let latestReviews: [ReviewSummary]
        public let additions: Int
        public let deletions: Int
        public let changedFiles: Int
        /// MERGEABLE, CONFLICTING or UNKNOWN (GitHub still computing).
        public let mergeable: String
        /// The head commit (headRefOid) — what a line comment or a file-viewed
        /// mark must be anchored to.
        public let headSHA: String
        /// Every CI signal on the head: GitHub Actions check runs and legacy
        /// commit statuses alike. Empty for a row cached before they were kept.
        public let checks: [Check]

        public init(number: Int, title: String, author: String, branch: String,
                    baseBranch: String, reviewDecision: String, checksPassing: Bool,
                    isDraft: Bool, updatedAt: String, url: String,
                    reviewers: [String] = [], assignees: [String] = [], labels: [Label] = [],
                    latestReviews: [ReviewSummary] = [], additions: Int = 0, deletions: Int = 0,
                    changedFiles: Int = 0, mergeable: String = "", headSHA: String = "",
                    checks: [Check] = []) {
            self.number = number
            self.title = title
            self.author = author
            self.branch = branch
            self.baseBranch = baseBranch
            self.reviewDecision = reviewDecision
            self.checksPassing = checksPassing
            self.isDraft = isDraft
            self.updatedAt = updatedAt
            self.url = url
            self.reviewers = reviewers
            self.assignees = assignees
            self.labels = labels
            self.latestReviews = latestReviews
            self.additions = additions
            self.deletions = deletions
            self.changedFiles = changedFiles
            self.mergeable = mergeable
            self.headSHA = headSHA
            self.checks = checks
        }

        /// Cached lists predate the enrichment: missing keys are defaults, not
        /// a decoding failure that would drop the whole cache.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            number = try container.decode(Int.self, forKey: .number)
            title = try container.decode(String.self, forKey: .title)
            author = try container.decode(String.self, forKey: .author)
            branch = try container.decode(String.self, forKey: .branch)
            baseBranch = try container.decode(String.self, forKey: .baseBranch)
            reviewDecision = try container.decode(String.self, forKey: .reviewDecision)
            checksPassing = try container.decode(Bool.self, forKey: .checksPassing)
            isDraft = try container.decode(Bool.self, forKey: .isDraft)
            updatedAt = try container.decode(String.self, forKey: .updatedAt)
            url = try container.decode(String.self, forKey: .url)
            reviewers = try container.decodeIfPresent([String].self, forKey: .reviewers) ?? []
            assignees = try container.decodeIfPresent([String].self, forKey: .assignees) ?? []
            labels = try container.decodeIfPresent([Label].self, forKey: .labels) ?? []
            latestReviews = try container.decodeIfPresent([ReviewSummary].self,
                                                          forKey: .latestReviews) ?? []
            additions = try container.decodeIfPresent(Int.self, forKey: .additions) ?? 0
            deletions = try container.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
            changedFiles = try container.decodeIfPresent(Int.self, forKey: .changedFiles) ?? 0
            mergeable = try container.decodeIfPresent(String.self, forKey: .mergeable) ?? ""
            headSHA = try container.decodeIfPresent(String.self, forKey: .headSHA) ?? ""
            checks = try container.decodeIfPresent([Check].self, forKey: .checks) ?? []
        }

        public var isConflicting: Bool { mergeable == "CONFLICTING" }

        /// Whether what was loaded for `other` — description, diff, comments,
        /// viewed files — may be out of date for this row: a new head, or
        /// anything GitHub stamped since (a comment, a review). Checks and
        /// labels alone change neither.
        public func contentMoved(since other: PullRequest) -> Bool {
            headSHA != other.headSHA || updatedAt != other.updatedAt
        }

        /// Something is still running — neither green nor red yet.
        public var checksPending: Bool { checks.contains { $0.state == .pending } }
        public var failingChecks: Int { checks.filter { $0.state == .failure }.count }
        public var passingChecks: Int { checks.filter { $0.state == .success }.count }
        public var pendingChecks: Int { checks.filter { $0.state == .pending }.count }
    }

    /// One CI signal on a PR head. GitHub reports two shapes — a check run
    /// (Actions: status + conclusion) and a commit status (state) — folded
    /// here into one state the UI can colour.
    public struct Check: Sendable, Equatable, Codable, Hashable, Identifiable {
        public enum State: String, Sendable, Codable {
            case success, failure, pending, skipped, neutral, cancelled
        }
        public let name: String
        public let state: State
        /// The run's page, when GitHub gave one.
        public let link: String
        /// The workflow the check run belongs to; empty for a commit status.
        public let workflow: String

        public var id: String { workflow + "/" + name + "@" + link }

        public init(name: String, state: State, link: String = "", workflow: String = "") {
            self.name = name
            self.state = state
            self.link = link
            self.workflow = workflow
        }
    }

    /// A repository of the catalog — what `gh repo list` says about it.
    public struct Repository: Sendable, Equatable, Codable, Identifiable, Hashable {
        public var id: String { nameWithOwner }
        public let nameWithOwner: String
        public let description: String
        public let isPrivate: Bool
        public let isArchived: Bool
        public let isFork: Bool
        public let pushedAt: String

        public init(nameWithOwner: String, description: String = "", isPrivate: Bool = false,
                    isArchived: Bool = false, isFork: Bool = false, pushedAt: String = "") {
            self.nameWithOwner = nameWithOwner
            self.description = description
            self.isPrivate = isPrivate
            self.isArchived = isArchived
            self.isFork = isFork
            self.pushedAt = pushedAt
        }

        public var name: String { GitHubRepoName.name(of: nameWithOwner) }
        public var owner: String { GitHubRepoName.owner(of: nameWithOwner) }
    }

    /// A PR found across repositories (`gh search prs`): lighter than a list
    /// row — the search API knows neither the branch nor the checks. The
    /// full row is fetched when the hit is opened.
    public struct PRSearchHit: Sendable, Equatable, Codable, Identifiable, Hashable {
        public var id: String { repo + "#" + String(number) }
        /// `owner/name`
        public let repo: String
        public let number: Int
        public let title: String
        public let author: String
        public let updatedAt: String
        public let url: String
        public let isDraft: Bool
        public let labels: [Label]

        public init(repo: String, number: Int, title: String, author: String,
                    updatedAt: String = "", url: String = "", isDraft: Bool = false,
                    labels: [Label] = []) {
            self.repo = repo
            self.number = number
            self.title = title
            self.author = author
            self.updatedAt = updatedAt
            self.url = url
            self.isDraft = isDraft
            self.labels = labels
        }
    }

    public struct Label: Sendable, Equatable, Codable, Hashable {
        public let name: String
        /// Six hex digits, no `#` — the way GitHub stores it.
        public let colorHex: String
        public init(name: String, colorHex: String) {
            self.name = name
            self.colorHex = colorHex
        }
    }

    public struct ReviewSummary: Sendable, Equatable, Codable, Hashable {
        public let author: String
        /// APPROVED, CHANGES_REQUESTED, COMMENTED, PENDING, DISMISSED.
        public let state: String
        public init(author: String, state: String) {
            self.author = author
            self.state = state
        }
    }

    /// GitHub's own "Viewed" checkbox on a PR file. DISMISSED is what GitHub
    /// sets when the file changed after you viewed it — the head-moved reset
    /// comes for free, force-pushes included.
    public enum FileViewedState: String, Sendable, Codable, Equatable {
        case viewed = "VIEWED"
        case unviewed = "UNVIEWED"
        case dismissed = "DISMISSED"
    }

    public struct FileView: Sendable, Equatable {
        public let path: String
        public let state: FileViewedState
        public init(path: String, state: FileViewedState) {
            self.path = path
            self.state = state
        }
    }

    /// One page of the PR's files with their viewed state.
    public struct FileViewsPage: Sendable, Equatable {
        /// The PR's GraphQL node id — what the mark/unmark mutations take.
        public let prNodeID: String
        public let headSHA: String
        public let files: [FileView]
        public let nextCursor: String?
        public init(prNodeID: String, headSHA: String, files: [FileView], nextCursor: String?) {
            self.prNodeID = prNodeID
            self.headSHA = headSHA
            self.files = files
            self.nextCursor = nextCursor
        }
    }

    public struct FileViews: Sendable, Equatable {
        public let prNodeID: String
        public let headSHA: String
        public let files: [FileView]
        public init(prNodeID: String, headSHA: String, files: [FileView]) {
            self.prNodeID = prNodeID
            self.headSHA = headSHA
            self.files = files
        }

        /// The same list with one file's state replaced.
        public func setting(_ path: String, to state: FileViewedState) -> FileViews {
            var files = self.files
            if let index = files.firstIndex(where: { $0.path == path }) {
                files[index] = FileView(path: path, state: state)
            } else {
                files.append(FileView(path: path, state: state))
            }
            return FileViews(prNodeID: prNodeID, headSHA: headSHA, files: files)
        }
    }

    public struct Comment: Sendable, Equatable {
        public let author: String
        public let body: String
        public let createdAt: String
    }

    public struct Review: Sendable, Equatable {
        public let author: String
        public let state: String
        public let body: String
    }

    public struct PRDetail: Sendable, Equatable {
        public let body: String
        public let comments: [Comment]
        public let reviews: [Review]
    }

    /// A review comment anchored to code — shown inside the diff, under the
    /// line it talks about.
    public struct ReviewComment: Sendable, Equatable, Identifiable {
        public let id: Int
        public let path: String
        /// The line it sits on in the CURRENT diff (or the original line when
        /// the code moved and GitHub marked it outdated).
        public let line: Int
        /// Multi-line comments span startLine…line; nil when single-line.
        public let startLine: Int?
        public let side: String
        public let author: String
        public let body: String
        public let createdAt: String
        /// Set on replies: they belong to their parent's thread.
        public let replyToID: Int?
        /// The lines it referred to no longer exist in the diff.
        public let isOutdated: Bool
        /// A comment on the file itself (subject_type file): no line anchor,
        /// shown under the file header.
        public let isFileLevel: Bool
    }

    public enum Verdict: String, Sendable {
        case approve = "--approve"
        case requestChanges = "--request-changes"
        case comment = "--comment"

        /// The REST `event` of the same verdict.
        public var event: String {
            switch self {
            case .approve: "APPROVE"
            case .requestChanges: "REQUEST_CHANGES"
            case .comment: "COMMENT"
            }
        }
    }

    // MARK: - Pure parsing (the tested seam)

    /// The `--json` fields of a list row. One place: the parser reads exactly these.
    public static let listFields = [
        "number", "title", "author", "headRefName", "baseRefName", "headRefOid",
        "reviewDecision", "statusCheckRollup", "updatedAt", "url", "isDraft",
        "reviewRequests", "assignees", "labels", "latestReviews",
        "additions", "deletions", "changedFiles", "mergeable",
    ].joined(separator: ",")

    public static func parsePRList(_ data: Data) throws -> [PullRequest] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { row in
            guard let number = row["number"] as? Int,
                  let title = row["title"] as? String else { return nil }
            let checks = parseChecks(row["statusCheckRollup"] as? [[String: Any]] ?? [])
            let failing = checks.contains { $0.state == .failure }
            // A review request is a user ({login}) or a team ({slug}, {name}).
            let reviewers = (row["reviewRequests"] as? [[String: Any]] ?? []).compactMap { request -> String? in
                if let login = request["login"] as? String { return login }
                if let slug = request["slug"] as? String { return "team/" + slug }
                if let name = request["name"] as? String { return "team/" + name }
                return nil
            }
            let assignees = (row["assignees"] as? [[String: Any]] ?? [])
                .compactMap { $0["login"] as? String }
            let labels = (row["labels"] as? [[String: Any]] ?? []).compactMap { label -> Label? in
                guard let name = label["name"] as? String else { return nil }
                return Label(name: name, colorHex: label["color"] as? String ?? "")
            }
            let latestReviews = (row["latestReviews"] as? [[String: Any]] ?? []).compactMap { review -> ReviewSummary? in
                guard let author = (review["author"] as? [String: Any])?["login"] as? String
                else { return nil }
                return ReviewSummary(author: author, state: review["state"] as? String ?? "")
            }
            return PullRequest(
                number: number,
                title: title,
                author: (row["author"] as? [String: Any])?["login"] as? String ?? "—",
                branch: row["headRefName"] as? String ?? "",
                baseBranch: row["baseRefName"] as? String ?? "",
                reviewDecision: row["reviewDecision"] as? String ?? "",
                checksPassing: !failing,
                isDraft: row["isDraft"] as? Bool ?? false,
                updatedAt: row["updatedAt"] as? String ?? "",
                url: row["url"] as? String ?? "",
                reviewers: reviewers,
                assignees: assignees,
                labels: labels,
                latestReviews: latestReviews,
                additions: row["additions"] as? Int ?? 0,
                deletions: row["deletions"] as? Int ?? 0,
                changedFiles: row["changedFiles"] as? Int ?? 0,
                mergeable: row["mergeable"] as? String ?? "",
                headSHA: row["headRefOid"] as? String ?? "",
                checks: checks)
        }
    }

    /// The rollup mixes two shapes. A check run (`__typename` CheckRun) has a
    /// `status` (QUEUED, IN_PROGRESS, COMPLETED…) and, once completed, a
    /// `conclusion`; a commit status (StatusContext) has one `state`. Before
    /// this, only the commit-status shape was read, so a failing GitHub
    /// Action left the PR looking green.
    public static func parseChecks(_ rollup: [[String: Any]]) -> [Check] {
        rollup.compactMap { entry in
            if let state = entry["state"] as? String {
                return Check(name: entry["context"] as? String ?? "", state: statusState(state),
                             link: entry["targetUrl"] as? String ?? "")
            }
            let status = entry["status"] as? String ?? ""
            let conclusion = entry["conclusion"] as? String ?? ""
            guard status != "" || conclusion != "" || entry["name"] != nil else { return nil }
            let name = entry["name"] as? String ?? ""
            let state: Check.State = status == "COMPLETED" || !conclusion.isEmpty
                ? conclusionState(conclusion) : .pending
            return Check(name: name, state: state,
                         link: entry["detailsUrl"] as? String ?? "",
                         workflow: entry["workflowName"] as? String ?? "")
        }
    }

    private static func statusState(_ state: String) -> Check.State {
        switch state.uppercased() {
        case "SUCCESS": .success
        case "FAILURE", "ERROR": .failure
        case "PENDING", "EXPECTED": .pending
        default: .neutral
        }
    }

    private static func conclusionState(_ conclusion: String) -> Check.State {
        switch conclusion.uppercased() {
        case "SUCCESS": .success
        case "FAILURE", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE": .failure
        case "SKIPPED": .skipped
        case "CANCELLED": .cancelled
        case "NEUTRAL", "STALE": .neutral
        case "": .pending
        default: .neutral
        }
    }

    /// The `--json` fields of `gh repo list`.
    public static let repoFields = "nameWithOwner,description,isPrivate,isArchived,isFork,pushedAt"

    public static func parseRepoList(_ data: Data) throws -> [Repository] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { row in
            guard let name = row["nameWithOwner"] as? String else { return nil }
            return Repository(nameWithOwner: name,
                              description: row["description"] as? String ?? "",
                              isPrivate: row["isPrivate"] as? Bool ?? false,
                              isArchived: row["isArchived"] as? Bool ?? false,
                              isFork: row["isFork"] as? Bool ?? false,
                              pushedAt: row["pushedAt"] as? String ?? "")
        }
    }

    /// The `--json` fields of `gh search prs`.
    public static let searchFields = "repository,number,title,author,updatedAt,url,isDraft,labels"

    public static func parsePRSearch(_ data: Data) throws -> [PRSearchHit] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { row in
            guard let number = row["number"] as? Int, let title = row["title"] as? String,
                  let repo = (row["repository"] as? [String: Any])?["nameWithOwner"] as? String
            else { return nil }
            let labels = (row["labels"] as? [[String: Any]] ?? []).compactMap { label -> Label? in
                guard let name = label["name"] as? String else { return nil }
                return Label(name: name, colorHex: label["color"] as? String ?? "")
            }
            return PRSearchHit(repo: repo, number: number, title: title,
                               author: (row["author"] as? [String: Any])?["login"] as? String ?? "—",
                               updatedAt: row["updatedAt"] as? String ?? "",
                               url: row["url"] as? String ?? "",
                               isDraft: row["isDraft"] as? Bool ?? false,
                               labels: labels)
        }
    }

    public static func parsePRDetail(_ data: Data) throws -> PRDetail {
        let object = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let comments = (object["comments"] as? [[String: Any]] ?? []).map { row in
            Comment(author: (row["author"] as? [String: Any])?["login"] as? String ?? "—",
                    body: row["body"] as? String ?? "",
                    createdAt: row["createdAt"] as? String ?? "")
        }
        let reviews = (object["reviews"] as? [[String: Any]] ?? []).map { row in
            Review(author: (row["author"] as? [String: Any])?["login"] as? String ?? "—",
                   state: row["state"] as? String ?? "",
                   body: row["body"] as? String ?? "")
        }
        return PRDetail(body: object["body"] as? String ?? "",
                        comments: comments, reviews: reviews)
    }

    public static func parseReviewComments(_ data: Data) throws -> [ReviewComment] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { row in
            guard let id = row["id"] as? Int, let path = row["path"] as? String else { return nil }
            // Three shapes: line comments carry `line`; outdated ones only
            // `original_line`; file-level ones (subject_type file) neither —
            // each is kept, the view anchors them differently.
            let isFileLevel = row["subject_type"] as? String == "file"
            let live = row["line"] as? Int
            let anchor = live ?? (row["original_line"] as? Int)
            guard let line = anchor ?? (isFileLevel ? 0 : nil) else { return nil }
            return ReviewComment(
                id: id,
                path: path,
                line: line,
                startLine: row["start_line"] as? Int ?? row["original_start_line"] as? Int,
                side: row["side"] as? String ?? "RIGHT",
                author: (row["user"] as? [String: Any])?["login"] as? String ?? "—",
                body: row["body"] as? String ?? "",
                createdAt: row["created_at"] as? String ?? "",
                replyToID: row["in_reply_to_id"] as? Int,
                isOutdated: !isFileLevel && live == nil,
                isFileLevel: isFileLevel)
        }
    }

    // MARK: File viewed state (GraphQL)

    /// One page of `files { path viewerViewedState }` — the only way GitHub
    /// exposes its "Viewed" checkbox. `{owner}`/`{repo}` are gh placeholders,
    /// filled from the current repository — in TYPED fields (`-F`) only; a
    /// raw field (`-f`) would send the braces as they are.
    public static func fileViewsArguments(number: Int, cursor: String?) -> [String] {
        var arguments = ["api", "graphql",
                         "-F", "owner={owner}", "-F", "name={repo}", "-F", "number=\(number)"]
        if let cursor { arguments += ["-f", "cursor=\(cursor)"] }
        arguments += ["-f", "query=" + fileViewsQuery]
        return arguments
    }

    static let fileViewsQuery = """
    query($owner: String!, $name: String!, $number: Int!, $cursor: String) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          id headRefOid
          files(first: 100, after: $cursor) {
            pageInfo { hasNextPage endCursor }
            nodes { path viewerViewedState }
          }
        }
      }
    }
    """

    /// `markFileAsViewed` / `unmarkFileAsViewed` on the PR node.
    public static func fileViewedArguments(prNodeID: String, path: String, viewed: Bool) -> [String] {
        let mutation = viewed ? "markFileAsViewed" : "unmarkFileAsViewed"
        return ["api", "graphql", "-f", "id=\(prNodeID)", "-f", "path=\(path)",
                "-f", "query=mutation($id: ID!, $path: String!) { \(mutation)(input: {pullRequestId: $id, path: $path}) { clientMutationId } }"]
    }

    public static func parseFileViewsPage(_ data: Data) throws -> FileViewsPage {
        let object = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let pr = ((object["data"] as? [String: Any])?["repository"] as? [String: Any])?["pullRequest"]
            as? [String: Any] ?? [:]
        let files = pr["files"] as? [String: Any] ?? [:]
        let nodes = (files["nodes"] as? [[String: Any]] ?? []).compactMap { node -> FileView? in
            guard let path = node["path"] as? String else { return nil }
            let state = FileViewedState(rawValue: node["viewerViewedState"] as? String ?? "") ?? .unviewed
            return FileView(path: path, state: state)
        }
        let pageInfo = files["pageInfo"] as? [String: Any] ?? [:]
        let hasNext = pageInfo["hasNextPage"] as? Bool ?? false
        return FileViewsPage(prNodeID: pr["id"] as? String ?? "",
                             headSHA: pr["headRefOid"] as? String ?? "",
                             files: nodes,
                             nextCursor: hasNext ? pageInfo["endCursor"] as? String : nil)
    }

    /// A review comment's body. GitHub turns a ```suggestion fence into a
    /// one-click "Apply suggestion" — the note, when present, sits above it.
    public static func lineCommentBody(_ note: String, suggestion: String?) -> String {
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let suggestion else { return trimmedNote }
        let fence = "```suggestion\n"
            + suggestion.trimmingCharacters(in: .newlines) + "\n```"
        return trimmedNote.isEmpty ? fence : trimmedNote + "\n\n" + fence
    }

    /// The `pulls/{n}/comments` payload. A single-line comment must NOT carry
    /// start_line (GitHub rejects a one-line span).
    public static func lineCommentPayload(path: String, firstLine: Int, lastLine: Int,
                                          sha: String, body: String,
                                          side: String = "RIGHT") -> [String: Any] {
        var payload: [String: Any] = ["path": path, "line": lastLine, "side": side,
                                      "commit_id": sha, "body": body]
        if firstLine < lastLine {
            payload["start_line"] = firstLine
            payload["start_side"] = side
        }
        return payload
    }

    /// The `pulls/{n}/reviews` payload: one review carrying the verdict, its
    /// summary and every drafted line comment — what GitHub's own "Submit
    /// review" sends. Same single-line rule as `lineCommentPayload`.
    public static func reviewPayload(verdict: Verdict, body: String, sha: String,
                                     comments: [DraftComment]) -> [String: Any] {
        var payload: [String: Any] = ["event": verdict.event, "commit_id": sha]
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { payload["body"] = trimmed }
        payload["comments"] = comments.map { comment -> [String: Any] in
            var entry: [String: Any] = ["path": comment.path, "line": comment.lastLine,
                                        "side": comment.side, "body": comment.body]
            if comment.firstLine < comment.lastLine {
                entry["start_line"] = comment.firstLine
                entry["start_side"] = comment.side
            }
            return entry
        }
        return payload
    }

    /// The PRs whose loaded content a refetched list makes stale, by number:
    /// the rows that moved since the one known before (`known`: the open
    /// tab's row, else a list's), the rows nothing was known about, and the
    /// PRs `previous` — the same list, before — held and `fresh` no longer
    /// does (merged, closed, out of the filter). Every other PR keeps what
    /// was loaded for it: a list refresh used to throw a whole project away.
    public static func staleContent(previous: [PullRequest], known: [Int: PullRequest],
                                    fresh: [PullRequest]) -> Set<Int> {
        var stale: Set<Int> = []
        var listed: Set<Int> = []
        for pr in fresh {
            listed.insert(pr.number)
            guard let before = known[pr.number] else {
                stale.insert(pr.number)
                continue
            }
            if pr.contentMoved(since: before) { stale.insert(pr.number) }
        }
        for pr in previous where !listed.contains(pr.number) {
            stale.insert(pr.number)
        }
        return stale
    }

    // MARK: - gh execution

    /// The PRs of the repo a project folder belongs to, narrowed by a filter
    /// (GitHub search syntax through `--search`; gh adds `repo:` and `is:pr`
    /// itself). `gh search prs` was the alternative and lost: it returns
    /// neither the branch, nor the review decision, nor the checks.
    public func listPRs(in repo: URL, filter: PRFilter = .all,
                        limit: Int = PRFilter.defaultLimit) async throws -> [PullRequest] {
        let data = try await run(["pr", "list"] + filter.ghArguments(limit: limit)
                                 + ["--json", Self.listFields], in: repo)
        return try Self.parsePRList(data)
    }

    /// One PR by number — the full list row, for a hit found by search or a
    /// pasted URL. Named `owner/name`, the call is independent of the working
    /// directory (`-R`); unnamed, gh resolves the repository from `directory`.
    public func pullRequest(_ number: Int, repo nameWithOwner: String?,
                            in directory: URL = FileManager.default.temporaryDirectory) async throws -> PullRequest? {
        var arguments = ["pr", "view", "\(number)"]
        if let nameWithOwner { arguments += ["-R", nameWithOwner] }
        let data = try await run(arguments + ["--json", Self.listFields], in: directory)
        // pr view answers one object; the list parser reads an array of them.
        let object = try JSONSerialization.jsonObject(with: data)
        let wrapped = try JSONSerialization.data(withJSONObject: [object])
        return try Self.parsePRList(wrapped).first
    }

    /// The open pull requests of a stack (`GET /repos/{o}/{r}/stacks/{n}`),
    /// bottom first — the order GitHub keeps them in.
    public func stackPullRequests(_ number: Int, repo nameWithOwner: String,
                                  in directory: URL = FileManager.default.temporaryDirectory) async throws -> [Int] {
        let data = try await run(["api", "repos/\(nameWithOwner)/stacks/\(number)"], in: directory)
        return try Self.parseStack(data)
    }

    /// The numbers of a stack's pull requests still open, in its order.
    public static func parseStack(_ data: Data) throws -> [Int] {
        let object = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let prs = object["pull_requests"] as? [[String: Any]] ?? []
        return prs.compactMap { pr in
            guard let number = pr["number"] as? Int else { return nil }
            if let state = pr["state"] as? String, state.lowercased() != "open" { return nil }
            return number
        }
    }

    // MARK: Catalog — the gh account's organizations and their repositories

    /// The login `gh` is authenticated as.
    public func viewerLogin(in directory: URL = FileManager.default.temporaryDirectory) async throws -> String {
        let data = try await run(["api", "user", "--jq", ".login"], in: directory)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every organization the account belongs to, one login per line.
    public func organizations(in directory: URL = FileManager.default.temporaryDirectory) async throws -> [String] {
        let data = try await run(["api", "user/orgs", "--paginate", "--jq", ".[].login"], in: directory)
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The repositories of one owner (organization or user), archived ones
    /// left out — nobody reviews PRs on an archived repository.
    public func repositories(owner: String, limit: Int = 500,
                             in directory: URL = FileManager.default.temporaryDirectory) async throws -> [Repository] {
        let data = try await run(["repo", "list", owner, "--limit", "\(limit)", "--no-archived",
                                  "--json", Self.repoFields], in: directory)
        return try Self.parseRepoList(data)
    }

    /// The arguments after `gh search prs`: free text, an owner filter per
    /// organization, `review-requested:@me` as a qualifier (the search syntax
    /// takes @me for sure; the flag's spelling varies across gh versions).
    public static func searchArguments(text: String, owners: [String],
                                       reviewRequestedToMe: Bool, limit: Int) -> [String] {
        var arguments: [String] = []
        var query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if reviewRequestedToMe { query = (query + " review-requested:@me").trimmingCharacters(in: .whitespaces) }
        if !query.isEmpty { arguments.append(query) }
        for owner in owners { arguments += ["--owner", owner] }
        arguments += ["--state", "open", "--sort", "updated", "--limit", "\(limit)",
                      "--json", searchFields]
        return arguments
    }

    /// PRs across repositories: the inbox (review requested from me,
    /// everywhere) and the sidebar's GitHub search (text, within the
    /// visible organizations).
    public func searchPRs(text: String, owners: [String] = [], reviewRequestedToMe: Bool = false,
                          limit: Int = 100,
                          in directory: URL = FileManager.default.temporaryDirectory) async throws -> [PRSearchHit] {
        let data = try await run(["search", "prs"] + Self.searchArguments(
            text: text, owners: owners, reviewRequestedToMe: reviewRequestedToMe, limit: limit),
                                 in: directory)
        return try Self.parsePRSearch(data)
    }

    /// Clones `owner/name` under `parent` (as `<parent>/<name>`) through gh —
    /// its credentials, its protocol preference. Refuses an existing folder:
    /// it may be the user's own checkout, and gh would fail on it anyway.
    public func clone(_ nameWithOwner: String, into parent: URL) async throws -> URL {
        let destination = parent.appendingPathComponent(GitHubRepoName.name(of: nameWithOwner))
        if FileManager.default.fileExists(atPath: destination.path) {
            throw GitHubError.commandFailed(
                arguments: ["repo", "clone", nameWithOwner],
                stderr: "\(destination.path) already exists — add that folder as a project instead.")
        }
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        _ = try await run(["repo", "clone", nameWithOwner, destination.path], in: parent)
        return destination
    }

    /// One review carrying the verdict, its summary and the drafted line
    /// comments — GitHub's "Submit review". Anchored to the PR head as it is
    /// NOW (a stale one would render every comment outdated on arrival).
    public func submitReview(_ number: Int, verdict: Verdict, body: String,
                             comments: [DraftComment], in repo: URL) async throws {
        let sha = try await headSHA(number, in: repo)
        let payload = Self.reviewPayload(verdict: verdict, body: body, sha: sha, comments: comments)
        let json = try JSONSerialization.data(withJSONObject: payload)
        _ = try await run(["api", "--method", "POST",
                           "repos/{owner}/{repo}/pulls/\(number)/reviews",
                           "--input", "-"], in: repo, stdin: json)
    }

    public func prDetail(_ number: Int, in repo: URL) async throws -> PRDetail {
        let data = try await run(["pr", "view", "\(number)", "--json", "body,number,comments,reviews"],
                                 in: repo)
        return try Self.parsePRDetail(data)
    }

    public func prDiff(_ number: Int, in repo: URL) async throws -> String {
        let data = try await run(["pr", "diff", "\(number)"], in: repo)
        return String(decoding: data, as: UTF8.self)
    }

    /// The PR's diff rebuilt locally from fetched refs — the API refuses
    /// oversized diffs (HTTP 406), git itself has no such limit. Three-dot
    /// (merge-base) semantics, same as GitHub's own view.
    public func localDiff(_ number: Int, baseBranch: String, in repo: URL) async throws -> String {
        // Each fetch and the read of what it fetched hold the repository's
        // turn: its FETCH_HEAD is the one a new review worktree is made from.
        let head = try await fetchedCommit("pull/\(number)/head", in: repo)
        let base = try await fetchedCommit(baseBranch, in: repo)
        let data = try await runGit(["diff", "\(base)...\(head)"], in: repo)
        return String(decoding: data, as: UTF8.self)
    }

    /// The diff a review quest is numbered against (ADR-0027): the review
    /// worktree's head against the merge base with the PR's base branch,
    /// ten lines of context, renames followed — what `quest.py` reads.
    public func reviewQuestDiff(baseBranch: String, repo: URL, worktree: URL) async throws
        -> (diff: String, head: String) {
        let base = try await fetchedCommit(baseBranch, in: repo)
        let head = try await revParse("HEAD", in: worktree)
        let data = try await runGit(["diff", "--no-color", "--no-ext-diff", "-M", "-U10", "\(base)...\(head)"],
                                    in: worktree)
        return (String(decoding: data, as: UTF8.self), head)
    }

    /// A file as a commit has it; nil when the commit has no such file.
    public func file(at revision: String, path: String, in directory: URL) async -> String? {
        guard !path.hasPrefix("-"), !path.contains(".."),
              let data = try? await runGit(["show", "\(revision):\(path)"], in: directory) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Fetches `ref` from origin into the repository's own FETCH_HEAD and
    /// says which commit that is — one fetch at a time per repository, so
    /// nobody reads another caller's FETCH_HEAD.
    private func fetchedCommit(_ ref: String, in repo: URL) async throws -> String {
        try await Self.repositoryTurns.run(Self.turnKey(repo)) { () async throws -> String in
            _ = try await self.runGit(["fetch", "origin", ref], in: repo)
            return try await self.revParse("FETCH_HEAD", in: repo)
        }
    }

    public func submitReview(_ number: Int, verdict: Verdict, body: String, in repo: URL) async throws {
        var arguments = ["pr", "review", "\(number)", verdict.rawValue]
        if !body.isEmpty { arguments += ["--body", body] }
        _ = try await run(arguments, in: repo)
    }

    public func comment(_ number: Int, body: String, in repo: URL) async throws {
        _ = try await run(["pr", "comment", "\(number)", "--body", body], in: repo)
    }

    /// Every review comment on the PR (the ones anchored to code).
    public func reviewComments(_ number: Int, in repo: URL) async throws -> [ReviewComment] {
        let data = try await run(["api", "--paginate",
                                  "repos/{owner}/{repo}/pulls/\(number)/comments"], in: repo)
        return try Self.parseReviewComments(data)
    }

    /// Every file of the PR with GitHub's own viewed state, all pages. Bounded:
    /// a PR is never more than a few hundred files, and a page is 100.
    public func fileViews(_ number: Int, in repo: URL) async throws -> FileViews {
        var cursor: String?
        var files: [FileView] = []
        var prNodeID = "", headSHA = ""
        for _ in 0..<50 {
            let data = try await run(Self.fileViewsArguments(number: number, cursor: cursor), in: repo)
            let page = try Self.parseFileViewsPage(data)
            prNodeID = page.prNodeID
            headSHA = page.headSHA
            files += page.files
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        return FileViews(prNodeID: prNodeID, headSHA: headSHA, files: files)
    }

    /// GitHub's "Viewed" checkbox, checked or unchecked — shared with the web.
    public func setFileViewed(prNodeID: String, path: String, viewed: Bool,
                              in repo: URL) async throws {
        _ = try await run(Self.fileViewedArguments(prNodeID: prNodeID, path: path, viewed: viewed),
                          in: repo)
    }

    /// Replies inside an existing thread (GitHub's own "reply" on a comment).
    public func replyToComment(_ number: Int, commentID: Int, body: String,
                               in repo: URL) async throws {
        let json = try JSONSerialization.data(withJSONObject: ["body": body])
        _ = try await run(["api", "--method", "POST",
                           "repos/{owner}/{repo}/pulls/\(number)/comments/\(commentID)/replies",
                           "--input", "-"], in: repo, stdin: json)
    }

    /// The payload for a comment on the FILE itself (GitHub's "comment on
    /// this file"): subject_type file, no line anchor.
    public static func fileCommentPayload(path: String, sha: String,
                                          body: String) -> [String: Any] {
        ["path": path, "commit_id": sha, "body": body, "subject_type": "file"]
    }

    /// Posts a review comment on a whole file — used when a selection spans
    /// several hunks and no single line range can carry it.
    public func commentOnFile(_ number: Int, path: String, note: String,
                              in repo: URL) async throws {
        let sha = try await headSHA(number, in: repo)
        let json = try JSONSerialization.data(
            withJSONObject: Self.fileCommentPayload(path: path, sha: sha, body: note))
        _ = try await run(["api", "--method", "POST",
                           "repos/{owner}/{repo}/pulls/\(number)/comments",
                           "--input", "-"], in: repo, stdin: json)
    }

    /// Posts a review comment anchored to real diff lines (what GitHub's own
    /// "comment on this line" does) — `suggestion` makes it appliable.
    public func commentOnLines(_ number: Int, path: String, firstLine: Int, lastLine: Int,
                               note: String, suggestion: String?, side: String = "RIGHT",
                               in repo: URL) async throws {
        let sha = try await headSHA(number, in: repo)
        let payload = Self.lineCommentPayload(
            path: path, firstLine: firstLine, lastLine: lastLine, sha: sha,
            body: Self.lineCommentBody(note, suggestion: suggestion), side: side)
        let json = try JSONSerialization.data(withJSONObject: payload)
        // --input - : the body travels as JSON on stdin, so newlines and
        // backticks survive intact.
        _ = try await run(["api", "--method", "POST",
                           "repos/{owner}/{repo}/pulls/\(number)/comments",
                           "--input", "-"], in: repo, stdin: json)
    }

    /// The PR head right now — what a comment must be anchored to.
    private func headSHA(_ number: Int, in repo: URL) async throws -> String {
        let head = try await run(["pr", "view", "\(number)", "--json", "headRefOid",
                                  "--jq", ".headRefOid"], in: repo)
        return String(decoding: head, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Checks the PR branch out into a dedicated worktree (`<repo>-worktrees/pr-N`)
    /// so the guide — or the user's session — can inspect real code, never the
    /// user's own checkout.
    public func checkoutPR(_ number: Int, repo: URL, readOnly: Bool = true) async throws -> URL {
        try await syncPRWorktree(number, repo: repo, readOnly: readOnly).path
    }

    /// A review worktree brought to the PR's head: where it lives, and
    /// whether the head moved under it (what a live review session must be
    /// told about).
    public struct PRCheckout: Sendable, Equatable {
        public let path: URL
        /// The worktree's HEAD before the sync — nil when it was just created.
        public let previousHead: String?
        public let head: String

        public init(path: URL, previousHead: String?, head: String) {
            self.path = path
            self.previousHead = previousHead
            self.head = head
        }

        /// The worktree existed and now stands on another commit.
        public var moved: Bool { previousHead.map { $0 != head } ?? false }
    }

    /// `checkoutPR`, reporting the head before and after: creates the
    /// worktree, or fetches the PR head and moves an existing one onto it.
    /// Cheap when nothing moved — one fetch, no working-tree write.
    public func syncPRWorktree(_ number: Int, repo: URL, readOnly: Bool = true) async throws -> PRCheckout {
        let path = Self.reviewWorktreePath(number, repo: repo)
        let root = path.deletingLastPathComponent()
        // Detached fetch of the PR head: never fights over branch names —
        // `gh pr checkout` refuses when the branch is checked out elsewhere
        // (reviewing your OWN pr from the same repo, the common case).
        var created: String?
        if !FileManager.default.fileExists(atPath: path.path) {
            // One new worktree at a time per repository: the fetch lands in
            // the repository's own FETCH_HEAD, shared by every caller — two
            // reviews started together checked out each other's head.
            created = try await Self.repositoryTurns.run(Self.turnKey(repo)) { () async throws -> String? in
                // Made by another caller while this one waited its turn: an
                // existing worktree by now, synced below.
                guard !FileManager.default.fileExists(atPath: path.path) else { return nil }
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                // Fetch FIRST, then materialize the worktree directly on the PR
                // head: one working-tree write instead of checkout-then-rewrite,
                // which doubled the cost on large repos.
                _ = try await self.runGit(["fetch", "origin", "pull/\(number)/head"], in: repo)
                _ = try await self.runGit(["worktree", "add", "--detach", path.path, "FETCH_HEAD"], in: repo)
                // A new worktree starts with an empty config of its own:
                // nothing written to an earlier one at this path still holds.
                Self.configMemo.forget(worktree: path.path)
                return try await self.revParse("HEAD", in: path)
            }
        }
        let previousHead: String?
        let head: String
        if let created {
            previousHead = nil
            head = created
        } else {
            _ = try await runGit(["fetch", "origin", "pull/\(number)/head"], in: path)
            let current = try await revParse("HEAD", in: path)
            let fetched = try await revParse("FETCH_HEAD", in: path)
            // Only rewrite the tree when the PR actually moved.
            if current != fetched {
                _ = try await runGit(["checkout", "--detach", "FETCH_HEAD"], in: path)
            }
            previousHead = current
            head = fetched
        }
        // Read-only is a user setting: protect or UNprotect — the worktree is
        // reused across checkouts, so a change of mind must apply to it.
        if readOnly {
            try await protectWorktree(path, repo: repo)
        } else {
            try await unprotectWorktree(path)
        }
        return PRCheckout(path: path, previousHead: previousHead, head: head)
    }

    /// Where a PR's review worktree lives: `<repo>-worktrees/pr-N`, beside
    /// the user's checkout.
    public static func reviewWorktreePath(_ number: Int, repo: URL) -> URL {
        repo.deletingLastPathComponent()
            .appendingPathComponent(repo.lastPathComponent + "-worktrees")
            .appendingPathComponent("pr-\(number)")
    }

    /// Files Loom drops into a review worktree, kept out of `git status` for
    /// THIS worktree only: an excludes file of our own, wired through the
    /// worktree-scoped config (`core.excludesFile`), never the repository's
    /// shared `info/exclude` and never the user's own checkout.
    public static let loomDirectory = ".loom-review"

    /// Installs a slash command in the worktree (`.claude/commands/<name>.md`)
    /// so claude finds it at startup. Rewritten on every install: the text
    /// follows what the user set in Settings.
    public func installCommand(named name: String, markdown: String, in worktree: URL) async throws {
        let commands = worktree.appendingPathComponent(".claude/commands")
        try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
        try markdown.write(to: commands.appendingPathComponent("\(name).md"),
                           atomically: true, encoding: .utf8)
        try await excludeLoomFiles(in: worktree)
    }

    /// The exclude list a review worktree carries — everything Loom writes there.
    static func loomExcludes(commandNames: [String]) -> String {
        (["/\(loomDirectory)/", "/.loom-guard-hooks/"]
         + commandNames.map { "/.claude/commands/\($0).md" })
            .joined(separator: "\n") + "\n"
    }

    private func excludeLoomFiles(in worktree: URL) async throws {
        let directory = worktree.appendingPathComponent(Self.loomDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let commandsDirectory = worktree.appendingPathComponent(".claude/commands")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: commandsDirectory.path)) ?? [])
            .filter { $0.hasSuffix(".md") }
            .map { String($0.dropLast(3)) }
            .sorted()
        // core.excludesFile is one file, not a list: ours REPLACES the user's
        // global one for this worktree, so it carries the global patterns
        // first (.DS_Store, editor folders…) and Loom's after.
        let global = await globalExcludes(in: worktree)
        let excludes = directory.appendingPathComponent("exclude")
        try (global + "\n# Loom review worktree\n" + Self.loomExcludes(commandNames: names))
            .write(to: excludes, atomically: true, encoding: .utf8)
        // Worktree-scoped config needs the extension on the repository — the
        // guard hooks already rely on it; this is the same switch.
        try await setWorktreeConfig("core.excludesFile", to: excludes.path, in: worktree)
    }

    /// The user's global excludes, as git would read them: `core.excludesFile`
    /// from the global config (our worktree-scoped value ignored), else
    /// `$XDG_CONFIG_HOME/git/ignore`, else `~/.config/git/ignore`.
    private func globalExcludes(in worktree: URL) async -> String {
        var candidates: [URL] = []
        if let path = await globalExcludesPath(in: worktree) {
            candidates.append(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
        let environment = ProcessInfo.processInfo.environment
        let configHome = environment["XDG_CONFIG_HOME"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        candidates.append(configHome.appendingPathComponent("git/ignore"))
        for candidate in candidates {
            if let content = try? String(contentsOf: candidate, encoding: .utf8) { return content }
        }
        return ""
    }

    /// The global config's `core.excludesFile`, nil when it names none —
    /// asked of git once per run: every command install spawned the same
    /// `git config --global` again. The FILE is still read at each install,
    /// so patterns added to it reach the next review.
    private func globalExcludesPath(in directory: URL) async -> String? {
        if let known = Self.configMemo.globalExcludesPath() { return known.isEmpty ? nil : known }
        var path = ""
        if let data = try? await runGit(["config", "--global", "--get", "core.excludesFile"], in: directory) {
            path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        Self.configMemo.rememberGlobalExcludesPath(path)
        return path.isEmpty ? nil : path
    }

    /// Turns on the worktree-scoped config (`extensions.worktreeConfig`, in
    /// the repository's shared config) — asked of git once per directory and
    /// run, where one checkout set it twice and every sync set it again.
    /// `worktree`: a worktree of that repository, covered by the same switch.
    private func enableWorktreeConfig(in directory: URL, covering worktree: URL? = nil) async throws {
        var covered = [directory.path]
        if let worktree { covered.append(worktree.path) }
        if Self.configMemo.isEnabled(directory.path) {
            Self.configMemo.markEnabled(covered)
            return
        }
        // One writer at a time: the shared config has a single lock file,
        // and of two checkouts writing it together one fails.
        try await Self.repositoryTurns.run("extensions.worktreeConfig") { () async throws -> Void in
            _ = try await self.runGit(["config", "extensions.worktreeConfig", "true"], in: directory)
        }
        Self.configMemo.markEnabled(covered)
    }

    /// Writes one key of a worktree's OWN config — unless this process
    /// already wrote that very value there: a reattached review spawned the
    /// same `git config` again at every sync. `repo`: where the extension is
    /// switched on, the worktree itself when nil.
    private func setWorktreeConfig(_ key: String, to value: String, in worktree: URL,
                                   repo: URL? = nil) async throws {
        if Self.configMemo.value(of: key, in: worktree.path) == value { return }
        let switchDirectory = repo ?? worktree
        try await enableWorktreeConfig(in: switchDirectory, covering: worktree)
        do {
            _ = try await runGit(["config", "--worktree", key, value], in: worktree)
        } catch {
            // The switch went away under the memo (a config edited by hand,
            // a repository cloned again at the same path): set again, once.
            Self.configMemo.forgetEnabled(switchDirectory.path)
            try await enableWorktreeConfig(in: switchDirectory, covering: worktree)
            _ = try await runGit(["config", "--worktree", key, value], in: worktree)
        }
        Self.configMemo.remember(value, of: key, in: worktree.path)
    }

    /// Reverses `protectWorktree` (setting turned off on a reused worktree).
    public func unprotectWorktree(_ path: URL) async throws {
        // "" in the memo: known to be unset — a writable worktree asked git
        // to unset it again at every sync.
        if Self.configMemo.value(of: "core.hooksPath", in: path.path) != "" {
            _ = try? await runGit(["config", "--worktree", "--unset", "core.hooksPath"], in: path)
            Self.configMemo.remember("", of: "core.hooksPath", in: path.path)
        }
        try? FileManager.default.removeItem(at: path.appendingPathComponent(".loom-guard-hooks"))
    }

    /// Makes a review worktree commit-proof: guard hooks (pre-commit,
    /// pre-push, pre-rebase) scoped to THIS worktree via core.hooksPath —
    /// a review session can build and test, but never lands work on another
    /// dev's branch by accident. (A determined `--no-verify` still bypasses;
    /// the guard is against accidents, not adversaries.)
    public func protectWorktree(_ path: URL, repo: URL) async throws {
        try await enableWorktreeConfig(in: repo, covering: path)
        let hooksDir = path.appendingPathComponent(".loom-guard-hooks")
        try FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        echo "This is a READ-ONLY Loom review worktree - commits and pushes are blocked." >&2
        exit 1
        """
        for hook in ["pre-commit", "pre-push", "pre-rebase"] {
            let file = hooksDir.appendingPathComponent(hook)
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                  ofItemAtPath: file.path)
        }
        try await setWorktreeConfig("core.hooksPath", to: hooksDir.path, in: path, repo: repo)
    }

    public enum GitHubError: Error, Sendable {
        case ghNotInstalled
        case commandFailed(arguments: [String], stderr: String)
    }

    /// Whose turn it is, per repository, to fetch into its FETCH_HEAD and
    /// use what landed there — and, under one key of its own, to write a
    /// repository's shared config.
    private static let repositoryTurns = SerialTurns()
    /// What this process already set in the git config of the repositories
    /// and review worktrees it prepared.
    private static let configMemo = WorktreeConfigMemo()

    private static func turnKey(_ repo: URL) -> String { repo.standardizedFileURL.path }

    private func run(_ arguments: [String], in directory: URL,
                     stdin: Data? = nil) async throws -> Data {
        guard let gh = Self.ghPath else { throw GitHubError.ghNotInstalled }
        return try await execute(gh, arguments: arguments, in: directory, stdin: stdin)
    }

    private func revParse(_ ref: String, in directory: URL) async throws -> String {
        String(decoding: try await runGit(["rev-parse", ref], in: directory), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func runGit(_ arguments: [String], in directory: URL) async throws -> Data {
        try await execute(URL(fileURLWithPath: "/usr/bin/git"), arguments: arguments, in: directory)
    }

    private func execute(_ executable: URL, arguments: [String], in directory: URL,
                         stdin: Data? = nil) async throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if let stdin {
            let input = Pipe()
            process.standardInput = input
            input.fileHandleForWriting.write(stdin)
            try? input.fileHandleForWriting.close()
        }
        var environment = ProcessInfo.processInfo.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        return try await withCheckedThrowingContinuation { continuation in
            do {
                try ProcessDrain.launch(process, stdout: stdout, stderr: stderr) { status, out, err in
                    if status == 0 {
                        continuation.resume(returning: out)
                    } else {
                        continuation.resume(throwing: GitHubError.commandFailed(
                            arguments: arguments,
                            stderr: String(decoding: err, as: UTF8.self)
                                .trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                }
            } catch {
                continuation.resume(throwing: GitHubError.commandFailed(
                    arguments: arguments, stderr: String(describing: error)))
            }
        }
    }
}

/// Runs the operations given for one key one at a time, in the order they
/// were asked for; different keys never wait on each other.
private actor SerialTurns {
    /// The last operation queued for each key — what the next one waits on.
    private var tails: [String: Task<Void, Never>] = [:]

    func run<T: Sendable>(_ key: String,
                          _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = tails[key]
        let task = Task<T, Error> {
            _ = await previous?.value
            return try await operation()
        }
        tails[key] = Task<Void, Never> { _ = try? await task.value }
        return try await task.value
    }
}

/// A memo of the `git config` writes a run already made, so a checkout only
/// spawns git for what is not in place yet. Never a truth to rely on: a
/// write that fails for a switch the memo believed on is done again, and a
/// worktree made anew forgets what its path held.
private final class WorktreeConfigMemo: @unchecked Sendable {
    private let lock = NSLock()
    /// Directories whose repository has `extensions.worktreeConfig` on.
    private var enabled: Set<String> = []
    /// The worktree-scoped values written, by worktree path then key —
    /// "" for a key known to be unset.
    private var written: [String: [String: String]] = [:]
    /// The global `core.excludesFile` once asked — "" when git names none.
    private var globalExcludes: String?

    func isEnabled(_ directory: String) -> Bool {
        lock.withLock { enabled.contains(directory) }
    }

    func markEnabled(_ directories: [String]) {
        lock.withLock { enabled.formUnion(directories) }
    }

    func forgetEnabled(_ directory: String) {
        lock.withLock { _ = enabled.remove(directory) }
    }

    func value(of key: String, in worktree: String) -> String? {
        lock.withLock { written[worktree]?[key] }
    }

    func remember(_ value: String, of key: String, in worktree: String) {
        lock.withLock { written[worktree, default: [:]][key] = value }
    }

    func forget(worktree: String) {
        lock.withLock { written[worktree] = nil }
    }

    func globalExcludesPath() -> String? {
        lock.withLock { globalExcludes }
    }

    func rememberGlobalExcludesPath(_ path: String) {
        lock.withLock { globalExcludes = path }
    }
}
