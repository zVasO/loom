import Foundation

/// The `/review-quest` slash command Loom installs in a review worktree
/// (ADR-0027): claude studies the pull request, writes the game of its
/// review as a quest, and hands it to Loom with `loom_quest_submit`. English,
/// like every prompt claude reads.
public enum ReviewQuestCommand {
    public static let name = "review-quest"

    /// `<worktree>/.claude/commands/review-quest.md`
    public static let relativePath = ".claude/commands/\(name).md"

    /// Where Loom writes the diff the quest is numbered against, in the
    /// worktree's own Loom folder (excluded from git): `git diff -M -U10
    /// base...head`, hunks numbered per file.
    public static let diffRelativePath = ".loom-review/quest.diff"

    public static func invocation(number: Int) -> String { "/\(name) \(number)" }

    public struct Context: Sendable, Equatable {
        public var number: Int
        public var title: String
        public var url: String
        public var base: String
        public var head: String
        public var headSHA: String
        public init(number: Int, title: String, url: String, base: String, head: String, headSHA: String) {
            self.number = number
            self.title = title
            self.url = url
            self.base = base
            self.head = head
            self.headSHA = headSHA
        }
    }

    public static func render(_ pr: Context) -> String {
        """
        ---
        description: Prepare the review of a pull request as a game the reviewer plays in Loom
        ---
        Prepare a review quest for pull request #\(pr.number) — "\(pr.title.replacingOccurrences(of: "\"", with: "'"))" (\(pr.url)), merging `\(pr.head)` into `\(pr.base)`, head commit `\(pr.headSHA)`. The working directory is a read-only checkout of that head: never commit, push or post anything to GitHub.

        A quest turns the review into a short game the reviewer plays in Loom's Quests tab: a bet on where the PR may break, 4 to 8 rounds on the real diff with ONE question each and an immediate answer, a boss (the most important hot spot), a verdict, then comments ready to post. A quest that is fun but wrong is worse than none: rigor comes first. If the `review-quest` skill is available, follow its phases 1 and 2 and its references; what follows is the contract with Loom.

        ## 1. Understand before writing
        - The diff to number everything against is `\(diffRelativePath)` (Loom wrote it: `git diff -M -U10 base...head`). Hunks are numbered from 1 within each file, in the order they appear. Read it whole.
        - Read the need: the PR body (`gh pr view \(pr.number) --json title,body,author,closingIssuesReferences,files`), the linked issues or tickets, the existing review comments (to avoid repeating them).
        - Go beyond the diff: whole files around the changes, the callers of what changed, the twin paths that write the same data without being touched, the tests, translations, migrations and config such a change usually brings.
        - Build the coverage of each acceptance criterion (couvert, partiel, absent, with proof) and the hot spots (file, line, severity bloquant/important/mineur/question, nature fait/risque/gout). Verdict: `changements` if a verified blocking fact exists, `discuter` if important risks remain open, `approuver` otherwise.
        - Every claim is checked at the head commit by following the code. In doubt, it is a `risque` or a question, never a `fait`.

        ## 2. Write the quest (JSON, format 2)
        ```
        {"format": 2,
         "meta": {"title", "repo", "pr": \(pr.number), "url", "author", "base", "head", "head_sha": "\(pr.headSHA)", "ticket": {"key","url","title"}, "level": {"index","count"} only past ~400 changed lines},
         "mission": {"need": "2 or 3 sentences", "need_inferred": false, "criteria": [{"id": "C1", "text"}], "minutes"},
         "prediction": {"question", "options": [{"id","text"}] (3 or 4 real zones of the PR), "hot": [ids holding a real hot spot], "reveal"},
         "extracts": [{"id", "file", "from", "to", "note"}]  (unchanged code Loom reads itself at the head),
         "rounds": [{"id", "title", "hook", "intro", "show": [{"file", "hunk", "range": [a, b]} | {"extract": id}], "criteria": ["C1"],
                     "question": {"type": "qcm|output|truefalse|criterion|line", "prompt", "options": [{"id","text"}], "answer", "explanation", "severity": "bloquant|important|mineur|question|info", "nature": "fait|risque|gout", "hints": ["vague", "closer", "precise"]},
                     "capsule": null}],
         "boss": {"title", "hook", "intro", "show", "find": {"prompt", "answer": {"file", "lines": [n], "side": "R"}}, "severity", "nature", "fix_prompt", "analysis", "fix"},
         "quick": [{"file", "reason"}],
         "coverage": [{"criterion", "status": "couvert|partiel|absent", "proof"}],
         "verdict": {"recommendation": "approuver|changements|discuter", "summary"},
         "comments": [{"file", "line", "side": "R|L", "kind": "bloquant|suggestion|question|détail", "body"}]}
        ```
        - Never copy code into the quest: `show` names a hunk (and a `range` of new-version lines to stay under ~80 lines per round); `extracts` name lines Loom reads itself.
        - Answers: `qcm`/`output` an option id; `truefalse` true or false; `criterion` a criterion id or "none"; `line` {"file", "lines", "side"} with every equivalent line, and the line must be shown in the round.
        - Links in any text: `[text](#path/to/file:42)`, `#path:L31` for a deleted line, or `https://…`. Markdown: paragraphs, lists, **bold**, *italic*, `code`, fenced blocks.
        - Every changed line appears in a round, the boss or the quick read. Hot spots are spread, not all at the end; the one most interesting to find becomes the boss, ideally beyond the diff (a twin path, a broken caller).
        - `hints`: three per question, from the vaguest to the most precise. The first points at the area to look at, the second names the mechanism or the lines that matter, the third all but gives the answer without stating it. Each one revealed costs the reviewer part of the round's points, so every hint must bring something the previous did not. 400 characters each.
        - Hooks open a question without answering it. Wrong options are plausible for a quick reader. Explanations say why, the concrete consequence, the fix. Comments are factual and courteous, without game words.
        - Text bounds: titles 120 characters, explanations 2000. At most 12 rounds and 100 lines per round. Round ids are unique.

        ## 3. Hand it to Loom
        Call `loom_quest_submit` with `{"quest": <the JSON object>}`. Loom checks it against the diff and answers with its errors and warnings: fix every error and submit again, without changing what was right. Read the warnings: a changed line shown in no round is usually an omission.

        Once accepted, stay available: the reviewer will write to you from a round. Their message starts with `[Review Quest …]` and names the round, the code shown and the state of their answer. Before they answer, give a hint that points without revealing; when the message asks for hint N of 3, match that precision (1 vague, 3 nearly the answer). After, explain with the lines. If you find your expected answer was wrong, say so plainly and call `loom_quest_note` with `{"voidRound": "<round id>", "reason": "…"}`. To add a comment to their debrief, `loom_quest_note` with `{"comment": {"file", "line", "side", "kind", "body"}}`. Never post on GitHub: the reviewer publishes from the debrief.

        Report in one or two sentences, without revealing the answers: the number of rounds and the estimated time.
        """
    }
}
