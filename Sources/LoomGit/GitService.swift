import LoomCore
import Foundation

/// Git operations by shelling out to the user's binary (ADR-0003):
/// maximum compatibility with their real config (credential helpers, hooks, SSH).
/// All commands are loggable; none is interactive
/// (`GIT_TERMINAL_PROMPT=0`).
public struct GitService: Sendable {

    /// PATH resolution from the login shell: coming with the EnvironmentResolver;
    /// /usr/bin/git is the system shim present on every macOS with the CLT.
    public var gitPath: String
    /// Prefix for session branches (GIT-02), per-project configurable eventually.
    public var branchPrefix: String

    public init(gitPath: String = "/usr/bin/git", branchPrefix: String = "loom") {
        self.gitPath = gitPath
        self.branchPrefix = branchPrefix
    }

    /// GIT-01: creates `<root>/<slug>` on a `<prefix>/<slug>` branch, resolving
    /// branch AND directory collisions with a suffix (GIT-02) — never fails
    /// on collision.
    public func createWorktree(repo: URL, root: URL, slug: String,
                               baseBranch: String? = nil) async throws -> Worktree {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let existing = try await run(["branch", "--list", "--format=%(refname:short)"], in: repo)
        let taken = Set(existing.split(separator: "\n").map(String.init))

        var candidate = "\(branchPrefix)/\(slug)"
        var directory = root.appendingPathComponent(slug)
        var attempt = 2
        while taken.contains(candidate) || FileManager.default.fileExists(atPath: directory.path) {
            candidate = "\(branchPrefix)/\(slug)-\(attempt)"
            directory = root.appendingPathComponent("\(slug)-\(attempt)")
            attempt += 1
        }

        var arguments = ["worktree", "add", directory.path, "-b", candidate]
        if let baseBranch { arguments.append(baseBranch) }
        _ = try await run(arguments, in: repo)
        return Worktree(path: directory, branch: candidate)
    }

    /// GIT-03: changed files via `status --porcelain=v2`, minimal parsing
    /// (changed entries "1", renamed "2", untracked "?").
    public func status(in worktree: URL) async throws -> [FileChange] {
        let output = try await run(["status", "--porcelain=v2", "--untracked-files=all"], in: worktree)
        return output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: false)
            switch parts.first {
            case "1", "2":
                guard parts.count > 8, let xy = parts.dropFirst().first else { return nil }
                let path = parts[8...].joined(separator: " ")
                let kind: FileChange.Kind = switch xy {
                case let s where s.contains("A"): .added
                case let s where s.contains("D"): .deleted
                case let s where s.contains("R"): .renamed
                default: .modified
                }
                return FileChange(path: String(path), kind: kind)
            case "?":
                guard parts.count >= 2 else { return nil }
                return FileChange(path: parts[1...].joined(separator: " "), kind: .untracked)
            default:
                return nil
            }
        }
    }

    /// The URL a remote points at (`origin` by default) — nil when the folder
    /// has no such remote, or is not a repository at all.
    public func remoteURL(_ remote: String = "origin", in repo: URL) async -> String? {
        guard let output = try? await run(["remote", "get-url", remote], in: repo),
              !output.isEmpty else { return nil }
        return output
    }

    /// PRJ-01: the repo's current branch at the time the project was added.
    public func currentBranch(in repo: URL) async throws -> String {
        try await run(["rev-parse", "--abbrev-ref", "HEAD"], in: repo)
    }

    /// GIT-03: read-only unified diff — untracked files are included
    /// too (via `--no-index` against /dev/null, never touching the index).
    /// `changes`: the status a caller already has in hand — passing it spares
    /// the second `status` call this diff would otherwise make itself.
    public func diff(in worktree: URL, changes: [FileChange]? = nil) async throws -> String {
        var output = try await run(["diff", "HEAD"], in: worktree)
        let known: [FileChange]
        if let changes {
            known = changes
        } else {
            known = try await status(in: worktree)
        }
        let untracked = known.filter { $0.kind == .untracked }
        for change in untracked {
            // `--no-index` exits with 1 when there are differences: that is the nominal case.
            if let piece = try? await run(["diff", "--no-index", "--", "/dev/null", change.path],
                                          in: worktree, successCodes: [0, 1]), !piece.isEmpty {
                output += (output.isEmpty ? "" : "\n") + piece
            }
        }
        return output
    }

    /// GIT-05: removal is refused if the worktree carries uncommitted
    /// changes; `force: true` is the ONLY destructive path, always explicit.
    public func removeWorktree(_ worktree: Worktree, repo: URL, force: Bool = false) async throws {
        if !force {
            let changes = try await status(in: worktree.path)
            guard changes.isEmpty else {
                throw GitError.worktreeHasUncommittedChanges(worktree.path, changes.count)
            }
        }
        var arguments = ["worktree", "remove", worktree.path.path]
        if force { arguments.append("--force") }
        _ = try await run(arguments, in: repo)
    }

    /// What a branch changed since `base`, as a unified diff (`git diff base..ref`):
    /// an arena's combatant, read from the repository even once its worktree is gone.
    public func diff(from base: String, to ref: String, in repo: URL) async throws -> String {
        try await run(["diff", "\(base)..\(ref)"], in: repo)
    }

    /// Deletes a local branch, merged or not (`git branch -D`): only ever
    /// called on a branch the person chose to let go of — an arena's losers
    /// (ADR-0026). Its worktree must be gone first.
    public func deleteBranch(_ branch: String, repo: URL) async throws {
        _ = try await run(["branch", "-D", branch], in: repo)
    }

    // MARK: - What a checkout changed since a commit (workflow runs, ADR-0021)

    /// The commit a checkout is on: what a workflow run measures its work against.
    public func headRevision(in worktree: URL) async throws -> String {
        try await run(["rev-parse", "HEAD"], in: worktree)
    }

    /// What changed in the checkout since `base`, committed or not, as
    /// `git diff --numstat` prints it ("added<TAB>deleted<TAB>path" per
    /// tracked file) — with the untracked files, which no diff shows, and
    /// the commits made on top of `base`.
    public func changes(since base: String, in worktree: URL) async throws
        -> (numstat: String, untracked: [String], commits: Int) {
        let numstat = try await run(["diff", "--numstat", base], in: worktree)
        let untracked = try await status(in: worktree).filter { $0.kind == .untracked }.map(\.path)
        let count = try await run(["rev-list", "--count", "\(base)..HEAD"], in: worktree)
        return (numstat, untracked, Int(count) ?? 0)
    }

    // MARK: - Ship (v2): commit and publish straight from a session worktree

    /// Stages EVERYTHING and commits. Throws when there is nothing to commit —
    /// the UI must report the truth, not a phantom commit.
    public func commitAll(in worktree: URL, message: String) async throws {
        _ = try await run(["add", "-A"], in: worktree)
        _ = try await run(["commit", "-m", message], in: worktree)
    }

    /// Publishes the current branch to origin (`-u` so the next pushes are bare).
    /// GIT_TERMINAL_PROMPT=0 (see run): a missing credential fails fast instead
    /// of hanging on an invisible prompt.
    public func push(in worktree: URL) async throws {
        let branch = try await currentBranch(in: worktree)
        _ = try await run(["push", "-u", "origin", branch], in: worktree)
    }

    // MARK: - History

    public struct Commit: Sendable, Equatable, Identifiable {
        public let hash: String
        public let shortHash: String
        public let subject: String
        public let author: String
        public let date: Date
        public var id: String { hash }
        public init(hash: String, shortHash: String, subject: String, author: String, date: Date) {
            self.hash = hash
            self.shortHash = shortHash
            self.subject = subject
            self.author = author
            self.date = date
        }
    }

    /// The branch's latest commits, newest first.
    public func log(in directory: URL, limit: Int = 150) async throws -> [Commit] {
        let output = try await run(["log", "-n", String(limit), "--pretty=format:%H%x1f%h%x1f%s%x1f%an%x1f%at"],
                                   in: directory)
        return Self.parseLog(output)
    }

    /// One commit per line, fields parted by U+001F.
    public static func parseLog(_ output: String) -> [Commit] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 5, let seconds = TimeInterval(fields[4]) else { return nil }
            return Commit(hash: fields[0], shortHash: fields[1], subject: fields[2], author: fields[3],
                          date: Date(timeIntervalSince1970: seconds))
        }
    }

    /// A commit: its message, the files it touched, its patch.
    public func show(_ hash: String, in directory: URL) async throws -> String {
        // A hash only: nothing a caller passes becomes an option.
        guard !hash.isEmpty, hash.allSatisfy(\.isHexDigit) else { return "" }
        // The message, a record separator, then the patch: the files and
        // their counts are read from the patch itself (`fileSections`).
        return try await run(["show", "--patch", "--format=%B%x1e", hash], in: directory)
    }

    /// What `show` returns, parted: the commit's message and its patch.
    public static func commitParts(_ show: String) -> (message: String, patch: String) {
        guard let separator = show.firstIndex(of: "\u{1E}") else {
            return ("", show)
        }
        let message = show[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = show[show.index(after: separator)...]
        let patch = rest.range(of: "diff --git ").map { String(rest[$0.lowerBound...]) } ?? ""
        return (message, patch)
    }

    /// One file of a diff: its path, what happened to it, how many lines it
    /// gained and lost, and its own part of the patch.
    public struct FileSection: Sendable, Equatable, Identifiable {
        public let path: String
        public let kind: FileChange.Kind
        public let additions: Int
        public let deletions: Int
        public let text: String
        public var id: String { path }
    }

    /// A diff as its files, in the patch's order — what a commit touched.
    public static func fileSections(ofDiff diff: String) -> [FileSection] {
        sections(ofDiff: diff).map { section in
            var kind = FileChange.Kind.modified
            var additions = 0
            var deletions = 0
            var inHunk = false
            for line in section.text.split(separator: "\n", omittingEmptySubsequences: false) {
                if line.hasPrefix("@@") {
                    inHunk = true
                } else if !inHunk {
                    if line.hasPrefix("new file mode") { kind = .added }
                    if line.hasPrefix("deleted file mode") { kind = .deleted }
                    if line.hasPrefix("rename from") { kind = .renamed }
                } else if line.hasPrefix("+") {
                    additions += 1
                } else if line.hasPrefix("-") {
                    deletions += 1
                }
            }
            return FileSection(path: section.path, kind: kind, additions: additions,
                               deletions: deletions, text: section.text)
        }
    }

    /// A unified diff cut into its files: the path and that file's part.
    public static func sections(ofDiff diff: String) -> [(path: String, text: String)] {
        var sections: [(path: String, text: String)] = []
        var current: [Substring] = []
        var path = ""
        func flush() {
            if !current.isEmpty, !path.isEmpty { sections.append((path, current.joined(separator: "\n"))) }
            current = []
        }
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                flush()
                // "diff --git a/x b/x": the path after " b/".
                path = line.range(of: " b/", options: .backwards).map { String(line[$0.upperBound...]) } ?? String(line)
            }
            current.append(line)
        }
        flush()
        return sections
    }

    // MARK: - Execution

    @discardableResult
    private func run(_ arguments: [String], in directory: URL,
                     successCodes: Set<Int32> = [0]) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitPath)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        return try await withCheckedThrowingContinuation { continuation in
            do {
                try ProcessDrain.launch(process, stdout: stdout, stderr: stderr) { status, out, err in
                    let output = String(decoding: out, as: UTF8.self)
                    let errors = String(decoding: err, as: UTF8.self)
                    if successCodes.contains(status) {
                        continuation.resume(returning: output.trimmingCharacters(in: .whitespacesAndNewlines))
                    } else {
                        continuation.resume(throwing: GitError.commandFailed(
                            arguments: arguments, code: status,
                            stderr: errors.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                }
            } catch {
                continuation.resume(throwing: GitError.gitNotRunnable(gitPath, String(describing: error)))
            }
        }
    }
}

public struct Worktree: Sendable, Equatable {
    public let path: URL
    public let branch: String
    public init(path: URL, branch: String) {
        self.path = path
        self.branch = branch
    }
}

public struct FileChange: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case modified, added, deleted, renamed, untracked
    }
    public let path: String
    public let kind: Kind
    public init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }
}

public enum GitError: Error, Sendable {
    case commandFailed(arguments: [String], code: Int32, stderr: String)
    case gitNotRunnable(String, String)
    case worktreeHasUncommittedChanges(URL, Int)
}
