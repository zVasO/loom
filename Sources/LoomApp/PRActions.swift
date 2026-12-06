import AppKit
import Foundation
import LoomCore
import LoomGit
import LoomReviewQuest
import SwiftUI

// What a pull request can be asked for from anywhere in the app — a pasted
// URL in the Quests tab, a right click on a PR, a stack of PRs: open its
// quest, prepare it, start its review. The PRs tab and the Quests tab call
// the same few functions, so a PR answers the same way wherever it is.

extension AppModel {

    // MARK: - Stacks

    /// The stack a PR belongs to, bottom first — nil when it stands alone.
    func prStack(containing number: Int, in projectID: ProjectID) -> [GitHubService.PullRequest]? {
        PRStack.stack(containing: number, in: knownPullRequests(in: projectID))
    }

    /// The stacks of a project's open PRs.
    func prStacks(in projectID: ProjectID) -> [[GitHubService.PullRequest]] {
        PRStack.stacks(in: knownPullRequests(in: projectID))
    }

    // MARK: - Reviews

    /// Starts (or reattaches) the review of every PR of a stack: one tab and
    /// one session each, the bottom PR shown first — it is the one to read
    /// before the others.
    func startPRReviews(_ prs: [GitHubService.PullRequest], in projectID: ProjectID) {
        guard let first = prs.first else { return }
        for pr in prs { startPRReview(pr, in: projectID) }
        activatePRTab(PRTab.key(projectID, first.number))
        prMode = .review
        mainTabRequest = .init(tab: .prs)
    }

    /// Opens a PR in the PRs tab, its tab kept, in Review.
    func openPRInReview(_ pr: GitHubService.PullRequest, in projectID: ProjectID) {
        openPRTab(pr, in: projectID)
        prMode = .review
        mainTabRequest = .init(tab: .prs)
    }

    // MARK: - Quests

    /// "Open in Quests": the PR's quest when it has one (played when a level
    /// is ready, on the board while it is being written), else its
    /// preparation starts. The Quests tab shows either way.
    func openInQuests(_ pr: GitHubService.PullRequest, in projectID: ProjectID) {
        loadQuestsIfNeeded()
        if let record = quest(for: pr.number, in: projectID) {
            // Asked for again: an archived quest comes back in play.
            restoreQuest(record.id)
            openQuest = record.levels.isEmpty ? nil : record.id
            if record.state == .failed || record.state == .stale { prepareQuest(pr, in: projectID) }
        } else {
            openQuest = nil
            prepareQuest(pr, in: projectID)
        }
        mainTabRequest = .init(tab: .quests)
    }

    /// Prepares the quest of every PR of a stack, bottom first, two sessions
    /// at a time at most (ADR-0027): the others wait in line, shown on the
    /// board, until one of the two has handed its quest over (or ten minutes
    /// have gone by). A PR whose quest is ready on its head is skipped.
    func prepareQuests(_ prs: [GitHubService.PullRequest], in projectID: ProjectID) {
        loadQuestsIfNeeded()
        let todo = prs.filter { pr in
            guard let record = quest(for: pr.number, in: projectID) else { return true }
            return record.state == .failed || record.state == .stale
        }
        guard !todo.isEmpty else { return }
        let keys = todo.map { questKey($0.number, projectID) }
        questsQueued.formUnion(keys)
        Task {
            for (pr, key) in zip(todo, keys) {
                var waited = 0
                while preparingQuests(among: keys) >= Self.questsAtOnce, waited < 600 {
                    try? await Task.sleep(for: .seconds(5))
                    waited += 5
                }
                // Dropped from the line meanwhile (the board's ×): not started.
                guard questsQueued.contains(key) else { continue }
                questsQueued.remove(key)
                prepareQuest(pr, in: projectID)
            }
        }
    }

    static let questsAtOnce = 2

    private func preparingQuests(among keys: [String]) -> Int {
        keys.filter { quests[$0]?.state == .preparing }.count
    }

    /// Takes a PR out of the line before its preparation starts.
    func dropQueuedQuest(_ key: String) {
        questsQueued.remove(key)
    }

    /// A quest asked for by a pasted URL (or `owner/repo#12`, or a number
    /// in the selected project): the row is fetched, then prepared. A
    /// repository no project clones asks to clone it first, as the PRs tab
    /// does. Returns what went wrong, for the field to show; nil once started.
    func prepareQuest(reference: PRReference) async -> String? {
        let projectID: ProjectID
        let repo: String?
        if let name = reference.repo {
            guard let project = await resolvedProject(forRepo: name) else {
                pendingClone = PendingClone(repo: name, number: reference.number, startsQuest: true)
                return nil
            }
            projectID = project.id
            repo = name
        } else {
            guard let selected = selectedProject ?? projects.first?.id else {
                return "Add a project first — a bare PR number needs a repository."
            }
            projectID = selected
            repo = repoName(for: selected)
        }
        return await prepareQuest(number: reference.number, in: projectID, repo: repo)
    }

    /// The same once the project is known: the row from a loaded list, else
    /// from GitHub.
    func prepareQuest(number: Int, in projectID: ProjectID, repo: String?) async -> String? {
        let row: GitHubService.PullRequest?
        do {
            row = try await pullRequestRow(number, in: projectID, repo: repo)
        } catch {
            return "Could not load PR #\(number): \(Self.ghErrorText(error))"
        }
        guard let pr = row else { return "Pull request #\(number) was not found." }
        openInQuests(pr, in: projectID)
        return nil
    }

    /// A PR's row: the one the model holds, else asked of GitHub.
    private func pullRequestRow(_ number: Int, in projectID: ProjectID,
                                repo: String?) async throws -> GitHubService.PullRequest? {
        if let known = knownPullRequest(number, in: projectID) { return known }
        if let repo { return try await GitHubService().pullRequest(number, repo: repo) }
        guard let folder = projectRepo(projectID) else { return nil }
        return try await GitHubService().pullRequest(number, repo: nil, in: folder)
    }

    // MARK: - A stack by its URL

    /// What a pasted stack URL is for: its quests, or its reviews.
    enum StackIntent: Equatable {
        case quests, reviews
    }

    /// A stack named by its GitHub page (`github.com/o/r/stack/42`): its open
    /// PRs read from the stack API, bottom first, then their quests prepared
    /// (two sessions at a time) or their reviews started. A repository no
    /// project clones asks to clone it first. Returns what went wrong, for
    /// the field to show; nil once started.
    func openStack(_ reference: StackReference, for intent: StackIntent) async -> String? {
        guard let project = await resolvedProject(forRepo: reference.repo) else {
            pendingClone = PendingClone(repo: reference.repo, number: reference.number,
                                        startsReview: intent == .reviews, startsQuest: intent == .quests,
                                        isStack: true)
            return nil
        }
        return await openStack(reference, in: project.id, for: intent)
    }

    func openStack(_ reference: StackReference, in projectID: ProjectID,
                   for intent: StackIntent) async -> String? {
        let service = GitHubService()
        var prs: [GitHubService.PullRequest] = []
        do {
            let numbers = try await service.stackPullRequests(reference.number, repo: reference.repo)
            guard !numbers.isEmpty else { return "Stack \(reference.number) has no open pull request." }
            for number in numbers {
                if let pr = try await pullRequestRow(number, in: projectID, repo: reference.repo) {
                    prs.append(pr)
                }
            }
        } catch {
            return "Could not load stack \(reference.number): \(Self.ghErrorText(error))"
        }
        guard !prs.isEmpty else { return "Stack \(reference.number) has no open pull request." }
        switch intent {
        case .quests:
            prepareQuests(prs, in: projectID)
            openQuest = nil
            mainTabRequest = .init(tab: .quests)
        case .reviews:
            startPRReviews(prs, in: projectID)
        }
        return nil
    }
}

// MARK: - The right click on a pull request

/// The actions of a pull request, the same wherever it is right-clicked:
/// the Browse table, a PR tab, a row of the Quests board. `onOpenSession`
/// opens a session in the Sessions tab, when the place has that way out.
struct PRContextMenu: View {
    let model: AppModel
    let pr: GitHubService.PullRequest
    let projectID: ProjectID
    var onOpenSession: ((SessionID) -> Void)? = nil
    /// Left out where the menu already is that place (a PR tab: Review).
    var showsOpenInReview = true

    var body: some View {
        let record = model.quest(for: pr.number, in: projectID)
        Button(questTitle(record)) { model.openInQuests(pr, in: projectID) }
        Button(model.reviewSession(forPR: pr.number, in: projectID) != nil
               ? "Open the review session" : "Start the review") {
            model.startPRReview(pr, in: projectID)
            model.mainTabRequest = .init(tab: .prs)
        }
        if showsOpenInReview {
            Button("Open in Review") { model.openPRInReview(pr, in: projectID) }
        }
        if let onOpenSession, let session = model.reviewSession(forPR: pr.number, in: projectID) {
            Button("Show the review session in Sessions") { onOpenSession(session) }
        }
        if let stack = model.prStack(containing: pr.number, in: projectID) {
            Divider()
            PRStackMenu(model: model, stack: stack, projectID: projectID)
        }
        Divider()
        Button("Open on GitHub") {
            if let url = URL(string: pr.url), !pr.url.isEmpty { NSWorkspace.shared.open(url) }
        }
        Button("Copy link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(pr.url, forType: .string)
        }
    }

    private func questTitle(_ record: QuestRecord?) -> String {
        guard let record else { return "Prepare its quest" }
        switch record.state {
        case .preparing: return "Show its quest (preparing)"
        case .failed, .stale: return "Prepare its quest again"
        case .ready, .published: return "Open in Quests"
        }
    }
}

/// The submenu of a stack: its reviews, its quests, its tabs — every PR of
/// it at once, bottom first.
struct PRStackMenu: View {
    let model: AppModel
    let stack: [GitHubService.PullRequest]
    let projectID: ProjectID

    var body: some View {
        Menu("Stack of \(stack.count) PRs (\(stack.map { "#\($0.number)" }.joined(separator: " → ")))") {
            Button("Start the stack's reviews") { model.startPRReviews(stack, in: projectID) }
            Button("Prepare the stack's quests") {
                model.prepareQuests(stack, in: projectID)
                model.openQuest = nil
                model.mainTabRequest = .init(tab: .quests)
            }
            Button("Open the stack in Review") {
                for pr in stack { model.openPRTab(pr, in: projectID) }
                if let first = stack.first { model.activatePRTab(PRTab.key(projectID, first.number)) }
                model.prMode = .review
                model.mainTabRequest = .init(tab: .prs)
            }
        }
    }
}
