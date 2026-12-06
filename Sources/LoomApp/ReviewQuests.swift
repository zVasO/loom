import Foundation
import LoomAPI
import LoomAgents
import LoomCore
import LoomGit
import LoomReviewQuest
import SwiftUI

// The Quests tab's model (ADR-0027): a PR's review session prepares the
// game of its review, hands it to Loom (`loom_quest_submit`), Loom checks it
// against the diff it wrote and keeps where the reviewer stands. The
// session stays the one to discuss a point with; nothing reaches GitHub but
// the review the reviewer publishes from the debrief.

extension AppModel {

    // MARK: - Records on disk

    var questStore: QuestStore { QuestStore(directory: supportDirectory) }

    func loadQuestsIfNeeded() {
        guard !questsLoaded else { return }
        questsLoaded = true
        quests = questStore.load()
    }

    func saveQuests() {
        let snapshot = quests
        let store = questStore
        Task.detached(priority: .utility) { store.save(snapshot) }
    }

    func questKey(_ number: Int, _ projectID: ProjectID) -> String {
        QuestRecord.key(projectID.rawValue, number)
    }

    func quest(for number: Int, in projectID: ProjectID) -> QuestRecord? {
        quests[questKey(number, projectID)]
    }

    /// Changes one level's progress, saved at once: a quit mid-round loses nothing.
    func updateQuestProgress(_ key: String, level: Int, _ change: (inout QuestProgress) -> Void) {
        guard var record = quests[key], let index = record.levels.firstIndex(where: { $0.index == level }) else { return }
        change(&record.levels[index].progress)
        record.updatedAt = Date()
        quests[key] = record
        saveQuests()
    }

    // MARK: - Archiving

    /// Closes a quest: it leaves the board's list (its points stay in the
    /// season); `restoreQuest` brings it back. Preparing it again does too.
    func archiveQuest(_ key: String) {
        guard quests[key] != nil else { return }
        quests[key]?.archivedAt = Date()
        if openQuest == key { openQuest = nil }
        saveQuests()
    }

    func restoreQuest(_ key: String) {
        guard quests[key]?.archivedAt != nil else { return }
        quests[key]?.archivedAt = nil
        saveQuests()
    }

    /// A record whose PR moved past the head its quest was written on.
    func markStaleQuests() {
        var changed = false
        for (key, record) in quests where record.state == .ready && !record.headSHA.isEmpty {
            guard let pr = knownPullRequest(record.number, in: ProjectID(record.projectID)),
                  !pr.headSHA.isEmpty, !pr.headSHA.hasPrefix(record.headSHA), !record.headSHA.hasPrefix(pr.headSHA)
            else { continue }
            quests[key]?.state = .stale
            changed = true
        }
        if changed { saveQuests() }
    }

    // MARK: - Preparing

    /// "Prepare": the PR's review session (started or reattached), the diff
    /// and the command written in its worktree, then `/review-quest <n>`.
    /// Returns at once; the record says where it stands.
    func prepareQuest(_ pr: GitHubService.PullRequest, in projectID: ProjectID) {
        loadQuestsIfNeeded()
        let key = questKey(pr.number, projectID)
        var record = QuestRecord(projectID: projectID.rawValue, number: pr.number, title: pr.title,
                                 repo: repoName(for: projectID) ?? "", url: pr.url,
                                 baseBranch: pr.baseBranch.isEmpty ? "main" : pr.baseBranch)
        if let existing = quests[key] {
            // Preparing again keeps the levels played so far until new ones land.
            record.levels = existing.levels
            record.createdAt = existing.createdAt
        }
        quests[key] = record
        saveQuests()
        Task { await performQuestPreparation(pr, in: projectID, key: key) }
    }

    private func performQuestPreparation(_ pr: GitHubService.PullRequest, in projectID: ProjectID,
                                         key: String) async {
        func fail(_ problem: String) {
            quests[key]?.state = .failed
            quests[key]?.problem = problem
            saveQuests()
        }
        guard let repo = projectRepo(projectID) else { return fail("The project is no longer in Loom.") }
        guard let sessionID = await launchPRReviewSession(pr, in: projectID) else {
            return fail(startupError ?? "The review session could not start.")
        }
        guard let path = allRecords.first(where: { $0.id == sessionID })?.worktreePath else {
            return fail("The review session has no worktree.")
        }
        let worktree = URL(fileURLWithPath: path)
        let service = GitHubService()
        let diff: String
        let head: String
        do {
            (diff, head) = try await service.reviewQuestDiff(baseBranch: quests[key]?.baseBranch ?? "main",
                                                             repo: repo, worktree: worktree)
            let diffURL = worktree.appendingPathComponent(ReviewQuestCommand.diffRelativePath)
            try FileManager.default.createDirectory(at: diffURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try diff.write(to: diffURL, atomically: true, encoding: .utf8)
            let command = ReviewQuestCommand.render(.init(
                number: pr.number, title: pr.title, url: pr.url,
                base: quests[key]?.baseBranch ?? "main", head: pr.branch, headSHA: head))
            try await service.installCommand(named: ReviewQuestCommand.name, markdown: command, in: worktree)
        } catch {
            return fail("Could not prepare the worktree: \(Self.ghErrorText(error))")
        }
        guard !diff.isEmpty else { return fail("The PR changes nothing against its base.") }
        quests[key]?.diff = diff
        quests[key]?.headSHA = head
        quests[key]?.sessionID = sessionID.rawValue
        saveQuests()
        if await sendToPRReviewSession(ReviewQuestCommand.invocation(number: pr.number), pr: pr,
                                       in: projectID) == nil {
            fail("The review session did not take the command.")
        }
    }

    // MARK: - The agents API

    struct QuestSubmitAnswer: Encodable {
        var accepted: Bool
        var errors: [String]
        var warnings: [String]
        var level: Int?
        var rounds: Int?
        var minutes: Int?
        var report: String
    }

    struct QuestNoteAnswer: Encodable {
        var ok: Bool
        var message: String
    }

    struct QuestNoteComment: Decodable {
        var file: String
        var line: Int
        var side: String?
        var kind: String?
        var body: String
    }

    struct QuestNoteParams: Decodable {
        var voidRound: String?
        var reason: String?
        var comment: QuestNoteComment?
    }

    func handleQuestRequest(_ method: APIMethod, _ request: APIRequest, scope: APIScope) async throws -> APIResponse {
        guard case .session(let sessionID) = scope else {
            throw APIError(code: .forbidden, message: "\(method.rawValue) answers the session's own token only")
        }
        loadQuestsIfNeeded()
        guard var record = quests.values.first(where: { $0.sessionID == sessionID.rawValue }) else {
            throw APIError(code: .notFound, message: "this session has no quest to prepare: "
                           + "the reviewer starts one from Loom's Quests tab (Prepare)")
        }
        switch method {
        case .questSubmit:
            guard let value = request.params["quest"], case .object = value else {
                throw APIError(code: .invalidParams, message: "quest must be the quest's JSON object")
            }
            guard !record.diff.isEmpty else {
                throw APIError(code: .unavailable, message: "Loom has not written the diff yet: try again in a moment")
            }
            let data = try JSONSerialization.data(withJSONObject: Self.plain(value))
            // The extracts' files, read at the head before the check.
            var sources: [String: String] = [:]
            if let quest = try? Quest.decode(data),
               let path = allRecords.first(where: { $0.id == sessionID })?.worktreePath {
                let worktree = URL(fileURLWithPath: path)
                for file in Set((quest.extracts ?? []).compactMap(\.file)).prefix(20) {
                    sources[file] = await GitHubService().file(at: record.headSHA, path: file, in: worktree)
                }
            }
            let (report, _, playable) = QuestValidator.validate(json: data, diff: record.diff,
                                                                headSHA: record.headSHA,
                                                                source: { sources[$0] })
            if let playable {
                record.accept(playable, warnings: report.warnings)
            } else {
                record.lastReport = report
                record.updatedAt = Date()
            }
            quests[record.id] = record
            saveQuests()
            return .ok(request.id, QuestSubmitAnswer(
                accepted: playable != nil, errors: report.errors, warnings: report.warnings,
                level: playable?.level?.index ?? (playable == nil ? nil : 1),
                rounds: playable?.questionRounds.count, minutes: playable?.minutes, report: report.summary))

        case .questNote:
            let params = try request.decodeParams(QuestNoteParams.self)
            guard let level = record.currentLevel else {
                throw APIError(code: .unavailable, message: "no level of this quest is playable yet")
            }
            var message: [String] = []
            if let roundID = params.voidRound {
                guard level.quest.rounds.contains(where: { $0.id == roundID && $0.question != nil }) else {
                    throw APIError(code: .invalidParams, message: "no round \(roundID) with a question in this level")
                }
                let reason = APILimits.sanitizedTitle(params.reason ?? "")
                updateQuestProgress(record.id, level: level.index) { progress in
                    progress.voided.insert(roundID)
                    progress.voidReasons[roundID] = reason
                }
                message.append("Round \(roundID) is void: it counts for nothing.")
            }
            if let comment = params.comment {
                let side: QuestSide = comment.side?.uppercased() == "L" ? .left : .right
                let key = QuestLineKey(file: comment.file, side: side, number: comment.line)
                let lines = level.quest.library.reduce(into: Set<QuestLineKey>()) { $0.formUnion($1.keys) }
                guard lines.contains(key) else {
                    throw APIError(code: .invalidParams, message: "\(key) is absent from the diff and the extracts")
                }
                let body = comment.body.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty, body.count <= QuestValidator.maxTextLength else {
                    throw APIError(code: .invalidParams, message: "a comment body is 1 to \(QuestValidator.maxTextLength) characters")
                }
                let kind = QuestCommentKind(rawValue: comment.kind ?? "") ?? .question
                updateQuestProgress(record.id, level: level.index) { progress in
                    progress.sessionComments.append(QuestDebriefComment(
                        id: "session-\(UUID().uuidString)", key: key, kind: kind, body: body, origin: .session))
                }
                message.append("Comment added to the reviewer's debrief.")
            }
            guard !message.isEmpty else {
                throw APIError(code: .invalidParams, message: "give voidRound, comment, or both")
            }
            return .ok(request.id, QuestNoteAnswer(ok: true, message: message.joined(separator: " ")))

        default:
            throw APIError(code: .unknownMethod, message: method.rawValue)
        }
    }

    /// A JSON value as Foundation objects; a whole number stays an integer,
    /// for the Int fields of the quest.
    static func plain(_ value: JSONValue) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let flag): return flag
        case .number(let number):
            if number == number.rounded(), abs(number) < 1e15 { return Int(number) }
            return number
        case .string(let text): return text
        case .array(let items): return items.map(plain)
        case .object(let fields): return fields.mapValues(plain)
        }
    }

    // MARK: - Discussing a point

    /// "Discuss this point": the round, its code and the state of the answer,
    /// then the reviewer's own question, to the review session. Asked before
    /// the answer, it is a hint — and costs half the round's points.
    func discussQuestPoint(_ key: String, level: Int, round: PlayableRound, question: String,
                           line: QuestLineKey?, excerpt: QuestExcerpt? = nil) {
        guard let record = quests[key], let quest = record.levels.first(where: { $0.index == level }) else { return }
        let answer = quest.progress.answers[round.id]
        let hint = round.question != nil && answer == nil
        if hint {
            updateQuestProgress(key, level: level) { $0.hinted.insert(round.id) }
        }
        let message = Self.discussionMessage(quest: quest.quest, round: round, answer: answer, hint: hint,
                                             line: line, excerpt: excerpt, question: question)
        let projectID = ProjectID(record.projectID)
        guard let pr = knownPullRequest(record.number, in: projectID) else {
            // No row at hand: the session, if it runs, still gets it.
            if let id = record.sessionID {
                Task { _ = await submitWhenReady(message, to: SessionID(id)) }
            }
            return
        }
        Task { _ = await sendToPRReviewSession(message, pr: pr, in: projectID) }
    }

    // MARK: - Hints

    /// Reveals the round's next hint (at most three, each more precise and
    /// costlier). The quest's own hints show at once; a quest written
    /// without them asks the review session for hint N instead. Returns the
    /// hint's number, or nil when none is left or the round is answered.
    @discardableResult
    func revealQuestHint(_ key: String, level: Int, round: PlayableRound) -> Int? {
        guard let record = quests[key], let current = record.levels.first(where: { $0.index == level }),
              let question = round.question, current.progress.answers[round.id] == nil else { return nil }
        let written = question.hints ?? []
        var number: Int?
        updateQuestProgress(key, level: level) { progress in
            number = progress.revealHint(round.id, available: written.isEmpty ? QuestScoring.maxHints : written.count)
        }
        guard let number else { return nil }
        if written.isEmpty {
            let message = Self.hintMessage(quest: current.quest, round: round, number: number)
            let projectID = ProjectID(record.projectID)
            if let pr = knownPullRequest(record.number, in: projectID) {
                Task { _ = await sendToPRReviewSession(message, pr: pr, in: projectID) }
            } else if let id = record.sessionID {
                Task { _ = await submitWhenReady(message, to: SessionID(id)) }
            }
        }
        return number
    }

    static func hintMessage(quest: PlayableQuest, round: PlayableRound, number: Int) -> String {
        let precision = switch number {
        case 1: "vague: point at the area to look at, nothing more"
        case 2: "closer: name the mechanism or the lines that matter"
        default: "precise: all but give the answer, without stating it"
        }
        var lines = ["[Review Quest · PR #\(quest.pr.map(String.init) ?? "?") · round \"\(round.title)\" · "
                     + "hint \(number) of \(QuestScoring.maxHints) · before my answer]"]
        if let prompt = round.question?.prompt { lines.append("Question: \(prompt)") }
        lines.append("Give me hint \(number) of \(QuestScoring.maxHints), \(precision). "
                     + "In two or three sentences, and never the answer itself.")
        lines.append("Do not post anything on GitHub.")
        return lines.joined(separator: "\n")
    }

    static func discussionMessage(quest: PlayableQuest, round: PlayableRound, answer: QuestAnswerRecord?,
                                  hint: Bool, line: QuestLineKey?, excerpt: QuestExcerpt? = nil,
                                  question: String) -> String {
        let shown = round.cards.map { card -> String in
            let numbers = card.lines.compactMap { $0.new ?? $0.old }
            guard let low = numbers.min(), let high = numbers.max() else { return card.file }
            return "\(card.file):\(low)-\(high)"
        }
        var state: String
        if let answer {
            let confidence = answer.confidence.map { " (confidence: \($0.label.lowercased()))" } ?? ""
            state = answer.skipped ? "skipped" : (answer.correct ? "right" : "wrong") + confidence
            state = "after my answer: \(state)"
        } else {
            state = round.question == nil ? "reading" : "before my answer"
        }
        var lines = ["[Review Quest · PR #\(quest.pr.map(String.init) ?? "?") · round \"\(round.title)\" · "
                     + shown.joined(separator: ", ") + " · \(state)]"]
        if let prompt = round.question?.prompt { lines.append("Question: \(prompt)") }
        if let excerpt {
            lines.append("The lines I mean (\(excerpt.label)):")
            lines.append("```diff\n\(excerpt.code)\n```")
        } else if let line {
            lines.append("The line I mean: \(line)")
        }
        lines.append(hint ? "I ask for a hint: help me without giving the answer."
                          : "Explain or discuss, from the code at the head commit.")
        lines.append("Do not post anything on GitHub.")
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if !asked.isEmpty { lines.append(""); lines.append(asked) }
        return lines.joined(separator: "\n")
    }

    // MARK: - Publishing

    /// The debrief's kept comments, then one review on GitHub with the
    /// reviewer's verdict. A comment GitHub cannot anchor (an extract's line,
    /// outside the diff) goes in the review's body instead of sinking it.
    func publishQuestReview(_ key: String, level: Int, summary: String) async -> String? {
        guard let record = quests[key], let current = record.levels.first(where: { $0.index == level }),
              let verdict = current.progress.verdict else { return "Choose a verdict first." }
        let projectID = ProjectID(record.projectID)
        guard let repo = projectRepo(projectID) else { return "The project is no longer in Loom." }
        let files = DiffParser.parse(record.diff)
        var drafts: [DraftComment] = []
        var unanchored: [String] = []
        for comment in current.progress.comments + current.progress.sessionComments where comment.kept {
            let side = comment.key.side == .left ? "LEFT" : "RIGHT"
            if DiffParser.canAnchor(path: comment.key.file, firstLine: comment.key.number,
                                    lastLine: comment.key.number, side: side, in: files) {
                drafts.append(DraftComment(path: comment.key.file, firstLine: comment.key.number,
                                           lastLine: comment.key.number, side: side, body: comment.body))
            } else {
                unanchored.append("`\(comment.key.file):\(comment.key.number)`: \(comment.body)")
            }
        }
        var body = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !unanchored.isEmpty {
            body += (body.isEmpty ? "" : "\n\n") + unanchored.map { "- \($0)" }.joined(separator: "\n")
        }
        let event: GitHubService.Verdict = switch verdict {
        case .approuver: .approve
        case .changements: .requestChanges
        case .discuter: .comment
        }
        do {
            try await GitHubService().submitReview(record.number, verdict: event, body: body,
                                                   comments: drafts, in: repo)
        } catch {
            return "GitHub refused the review: \(Self.ghErrorText(error))"
        }
        updateQuestProgress(key, level: level) { $0.published = true }
        if record.levels.allSatisfy({ $0.index == level || $0.progress.published }) {
            quests[key]?.state = .published
            saveQuests()
        }
        return nil
    }
}
