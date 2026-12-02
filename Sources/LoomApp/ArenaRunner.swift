import Foundation
import LoomAgents
import LoomCore
import LoomGit
import LoomWorkflows

/// Arenas (ADR-0026): one task, 2 to 4 combatants, each a workflow run on a
/// worktree of its own started from the same commit, then the person keeps
/// one. Running them is the workflow runner's job; this groups, stops and
/// settles them.
extension AppModel {

    /// What the arena sheet hands over.
    struct ArenaDraft {
        var task: String
        var projectID: ProjectID?
        var combatants: [Combatant]
        /// nil: the built-in « Combat ».
        var workflowID: UUID?
        /// Combat's trial; empty: none.
        var trialCommand: String
    }

    /// The workflow the combatants play, frozen with the experts it needs.
    func arenaWorkflow(_ draft: ArenaDraft) -> (workflow: Workflow, experts: [Expert])? {
        if let id = draft.workflowID {
            guard let workflow = workflows.workflow(id) else { return nil }
            return (workflow, workflows.experts)
        }
        let bundle = ArenaWorkflow.combat(trialCommand: draft.trialCommand)
        // The library's own expert wins: the person may have tuned it.
        let known = Set(workflows.experts.map(\.id))
        return (bundle.workflow, workflows.experts + bundle.experts.filter { !known.contains($0.id) })
    }

    /// Why this arena cannot start, or nil.
    func arenaLaunchProblem(_ draft: ArenaDraft) -> String? {
        if let problem = Arena.launchProblem(task: draft.task, combatants: draft.combatants) { return problem }
        guard let played = arenaWorkflow(draft) else { return "Choose the workflow the combatants play." }
        if let problem = ArenaWorkflow.problem(played.workflow) { return "\(played.workflow.name): \(problem)" }
        return workflowLaunchProblem(played.workflow, inputs: RunInputs(projectID: draft.projectID, task: draft.task),
                                     experts: played.experts)
    }

    /// Starts every combatant; the arena's id, or nil (the reason is on the banner).
    @discardableResult
    func startArena(_ draft: ArenaDraft) async -> UUID? {
        if let problem = arenaLaunchProblem(draft) {
            startupError = problem
            return nil
        }
        guard let played = arenaWorkflow(draft), let repo = projectRepo(draft.projectID) else { return nil }
        let (workflow, experts) = (played.workflow, played.experts)
        let base: String
        do {
            base = try await GitService().headRevision(in: repo)
        } catch {
            startupError = "The project's current commit could not be read: \(error)"
            return nil
        }
        let task = draft.task.trimmingCharacters(in: .whitespacesAndNewlines)
        let trial = draft.workflowID == nil ? draft.trialCommand.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        var arena = Arena(task: task, projectID: draft.projectID, workflowID: draft.workflowID,
                          workflowName: workflow.name, baseRevision: base,
                          combatants: draft.combatants.map { combatant in
                              var combatant = combatant
                              combatant.name = combatant.name.trimmingCharacters(in: .whitespaces)
                              if combatant.name.isEmpty { combatant.name = combatant.model }
                              combatant.approach = combatant.approach.trimmingCharacters(in: .whitespacesAndNewlines)
                              return combatant
                          },
                          trialCommand: trial.isEmpty ? nil : trial)
        workflows.record(arena)
        for index in arena.combatants.indices {
            let combatant = arena.combatants[index]
            let inputs = RunInputs(trigger: .manual, projectID: draft.projectID, task: task,
                                   modelOverride: combatant.model,
                                   approach: combatant.approach.isEmpty ? nil : combatant.approach,
                                   baseRevision: base, branchSlug: arena.branchSlug(for: combatant))
            guard let runID = startWorkflowRun(workflow, experts: experts, inputs: inputs, arenaID: arena.id,
                                               select: false) else {
                // One that cannot start stops the others: an arena is fought whole.
                for started in arena.combatants.compactMap(\.runID) { stopWorkflowRun(started) }
                workflows.record(arena)
                return nil
            }
            arena.combatants[index].runID = runID
            workflows.record(arena)
        }
        workflows.detail = .arena(arena.id)
        return arena.id
    }

    /// Stops every combatant still at work.
    func stopArena(_ id: UUID) {
        guard let arena = workflows.arena(id) else { return }
        for runID in arena.combatants.compactMap(\.runID) where workflows.run(runID)?.status.isActive == true {
            stopWorkflowRun(runID)
        }
    }

    /// « Garder celui-ci »: the arena is settled on this combatant, and a
    /// session opens in its worktree to review, commit, push or open the
    /// pull request — nothing leaves the worktree without the person.
    func keepCombatant(_ combatantID: UUID, in arenaID: UUID) async {
        guard var arena = workflows.arena(arenaID), let combatant = arena.combatant(combatantID),
              let runID = combatant.runID else { return }
        arena.winnerID = combatantID
        arena.status = .settled
        if arena.finishedAt == nil { arena.finishedAt = Date() }
        workflows.record(arena)
        if let session = await sessionInRunWorktree(runID) {
            workflows.sessionToOpen = session
        }
    }

    /// No combatant is kept: the arena is over all the same.
    func settleArenaWithoutWinner(_ arenaID: UUID) {
        guard var arena = workflows.arena(arenaID) else { return }
        arena.winnerID = nil
        arena.status = .settled
        if arena.finishedAt == nil { arena.finishedAt = Date() }
        workflows.record(arena)
    }

    /// The worktrees an arena would let go of: every combatant's but the winner's.
    func arenaLoserWorktrees(_ arenaID: UUID) -> [RunWorktree] {
        guard let arena = workflows.arena(arenaID) else { return [] }
        return arena.combatants.filter { $0.id != arena.winnerID }.compactMap { combatant in
            combatant.runID.flatMap { workflows.run($0)?.worktree }
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
    }

    /// The branches an arena would let go of: every combatant's but the winner's.
    func arenaLoserBranches(_ arenaID: UUID) -> [String] {
        guard let arena = workflows.arena(arenaID) else { return [] }
        return arena.combatants.filter { $0.id != arena.winnerID }
            .compactMap { $0.runID.flatMap { workflows.run($0)?.worktree?.branch } }
    }

    /// Removes the losers' worktrees — never by force: one with uncommitted
    /// work stays, and is named. Their branches stay unless asked. What
    /// could not be removed, in words; nil when everything went.
    func removeArenaLosers(_ arenaID: UUID, deleteBranches: Bool) async -> String? {
        guard let arena = workflows.arena(arenaID), let repo = projectRepo(arena.projectID) else {
            return "The arena's project is gone."
        }
        let git = GitService()
        var failures: [String] = []
        for worktree in arenaLoserWorktrees(arenaID) {
            do {
                try await git.removeWorktree(Worktree(path: URL(fileURLWithPath: worktree.path), branch: worktree.branch),
                                             repo: repo)
            } catch {
                failures.append("\(worktree.branch): \(error)")
            }
        }
        if deleteBranches {
            let stillThere = Set(arenaLoserWorktrees(arenaID).map(\.branch))
            for branch in arenaLoserBranches(arenaID) where !stillThere.contains(branch) {
                do {
                    try await git.deleteBranch(branch, repo: repo)
                } catch {
                    failures.append("\(branch): \(error)")
                }
            }
        }
        return failures.isEmpty ? nil : "Not removed — " + failures.joined(separator: " · ")
    }

    // MARK: Figures (ADR-0026)

    /// A run's figures, read now from claude's files and the sessions' journal.
    func combatantStats(for run: WorkflowRun) async -> CombatantStats {
        let ids = CombatantStats.conversationIDs(of: run)
        var transitions: [String: [(state: SessionState, at: Date)]] = [:]
        for id in ids.visible {
            guard let uuid = UUID(uuidString: id) else { continue }
            transitions[id] = stateTransitions(SessionID(uuid))
        }
        let all = ids.visible + ids.headless
        // claude's files reach megabytes: read away from the main actor.
        let read: [String: (SessionUsageSummary?, ActivityTally?)] = await Task.detached(priority: .utility) {
            var found: [String: (SessionUsageSummary?, ActivityTally?)] = [:]
            for id in all {
                guard let uuid = UUID(uuidString: id) else { continue }
                let session = SessionID(uuid)
                guard ClaudeNativeSessions.path(for: session) != nil else { continue }
                found[id] = (ClaudeNativeSessions.usage(for: session, tailBytes: nil), ClaudeActivity.tally(for: session))
            }
            return found
        }.value
        var conversations: [String: CombatantStats.Conversation] = [:]
        for (id, value) in read {
            conversations[id] = CombatantStats.Conversation(usage: value.0, tally: value.1,
                                                            transitions: transitions[id] ?? [])
        }
        return CombatantStats.make(run: run, conversations: conversations)
    }

    /// Freezes a finished combatant's figures in its arena: they stay once
    /// its worktree, or claude's files, are gone.
    func freezeCombatantStats(ofRun runID: UUID) async {
        guard let run = workflows.run(runID), !run.status.isActive, let arenaID = run.arenaID else { return }
        let stats = await combatantStats(for: run)
        guard var arena = workflows.arena(arenaID),
              let index = arena.combatants.firstIndex(where: { $0.runID == runID }) else { return }
        arena.combatants[index].stats = stats
        workflows.record(arena)
    }

    /// Every combatant's figures: frozen when its run is over, read live while it works.
    func arenaStats(_ arenaID: UUID) async -> [UUID: CombatantStats] {
        guard let arena = workflows.arena(arenaID) else { return [:] }
        var result: [UUID: CombatantStats] = [:]
        for combatant in arena.combatants {
            guard let run = combatant.runID.flatMap({ workflows.run($0) }) else { continue }
            if !run.status.isActive, let frozen = combatant.stats {
                result[combatant.id] = frozen
            } else {
                result[combatant.id] = await combatantStats(for: run)
                if !run.status.isActive { await freezeCombatantStats(ofRun: run.id) }
            }
        }
        return result
    }

    /// A combatant's diff against the arena's starting commit: from its
    /// worktree (commits and what is left uncommitted), or from its branch
    /// once the worktree is gone.
    func combatantDiff(_ combatantID: UUID, in arenaID: UUID) async -> String {
        guard let arena = workflows.arena(arenaID), let combatant = arena.combatant(combatantID),
              let run = combatant.runID.flatMap({ workflows.run($0) }), let worktree = run.worktree else { return "" }
        let base = worktree.baseRevision ?? arena.baseRevision
        let git = GitService()
        let path = URL(fileURLWithPath: worktree.path)
        if FileManager.default.fileExists(atPath: path.path) {
            return (try? await git.diff(from: base, to: "HEAD", in: path)) ?? ""
        }
        guard let repo = projectRepo(arena.projectID) else { return "" }
        return (try? await git.diff(from: base, to: worktree.branch, in: repo)) ?? ""
    }
}
