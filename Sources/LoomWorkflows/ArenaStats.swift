import Foundation
import LoomCore

/// One pass of one step of a run, as it happened: when it ran, how it
/// ended, and the claude conversations it ran in. Kept by the runner on
/// every run (`WorkflowRun.passes`): what an arena's timeline draws and its
/// figures are read from (ADR-0026).
public struct StepPass: Codable, Equatable, Sendable {
    public var step: String
    public var pass: Int
    public var startedAt: Date
    public var finishedAt: Date
    public var failed: Bool
    /// The Loom session of a visible step (its claude session has the same id).
    public var sessionID: String?
    /// The claude conversation of a headless step.
    public var claudeSessionID: String?

    public init(step: String, pass: Int, startedAt: Date, finishedAt: Date, failed: Bool = false,
                sessionID: String? = nil, claudeSessionID: String? = nil) {
        self.step = step
        self.pass = pass
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.failed = failed
        self.sessionID = sessionID
        self.claudeSessionID = claudeSessionID
    }

    public var duration: TimeInterval { max(0, finishedAt.timeIntervalSince(startedAt)) }
}

/// What a combatant's run cost and gave (ADR-0026): the end-of-arena screen.
/// Frozen in the arena when the combatant is done, so it stays readable
/// once its worktree is gone.
public struct CombatantStats: Codable, Equatable, Sendable {
    // Time
    /// From the run's start to its end (or to now, while it works).
    public var totalSeconds: Double
    /// The agent at work: visible sessions in `working`, headless steps running.
    public var workingSeconds: Double
    /// Sessions waiting for the person (`needs_input`).
    public var waitingSeconds: Double
    /// Times a session stopped for the person: a permission, a question.
    public var waits: Int
    // Cost
    /// From claude's own files when every turn is priced, else what claude reported.
    public var costUSD: Double?
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var turns: Int
    // Work
    public var toolCalls: Int
    public var toolFailures: Int
    /// Rounds sent back to fix (the trial was red, a reviewer said no).
    public var fixPasses: Int
    // Result
    public var files: Int
    public var additions: Int
    public var deletions: Int
    public var commits: Int
    /// `pass`, `fail`, nil without a trial (or before it ran).
    public var trialVerdict: String?
    public var trialRuns: Int
    public var trialSeconds: Double
    /// Every conversation's file was found and read.
    public var complete: Bool

    public init(totalSeconds: Double = 0, workingSeconds: Double = 0, waitingSeconds: Double = 0, waits: Int = 0,
                costUSD: Double? = nil, inputTokens: Int = 0, outputTokens: Int = 0, cacheReadTokens: Int = 0,
                cacheWriteTokens: Int = 0, turns: Int = 0, toolCalls: Int = 0, toolFailures: Int = 0,
                fixPasses: Int = 0, files: Int = 0, additions: Int = 0, deletions: Int = 0, commits: Int = 0,
                trialVerdict: String? = nil, trialRuns: Int = 0, trialSeconds: Double = 0, complete: Bool = true) {
        self.totalSeconds = totalSeconds
        self.workingSeconds = workingSeconds
        self.waitingSeconds = waitingSeconds
        self.waits = waits
        self.costUSD = costUSD
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.turns = turns
        self.toolCalls = toolCalls
        self.toolFailures = toolFailures
        self.fixPasses = fixPasses
        self.files = files
        self.additions = additions
        self.deletions = deletions
        self.commits = commits
        self.trialVerdict = trialVerdict
        self.trialRuns = trialRuns
        self.trialSeconds = trialSeconds
        self.complete = complete
    }

    public var linesChanged: Int { additions + deletions }
    public var tokens: Int { inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens }

    /// What one claude conversation of the run says of itself.
    public struct Conversation: Sendable {
        public var usage: SessionUsageSummary?
        public var tally: ActivityTally?
        /// A visible session's state changes, oldest first (none for a headless step).
        public var transitions: [(state: SessionState, at: Date)]

        public init(usage: SessionUsageSummary?, tally: ActivityTally?,
                    transitions: [(state: SessionState, at: Date)] = []) {
            self.usage = usage
            self.tally = tally
            self.transitions = transitions
        }
    }

    /// The conversations a run's steps ran in, each once: visible sessions
    /// (Loom's id, which is claude's) and headless conversations.
    public static func conversationIDs(of run: WorkflowRun) -> (visible: [String], headless: [String]) {
        // Two passes over plain values: no list is read while it is being
        // appended to (an inout list read through a capture is an exclusivity
        // violation at run time).
        var seen = Set<String>()
        func fresh(_ ids: [String?]) -> [String] {
            var kept: [String] = []
            for raw in ids {
                guard let id = raw?.lowercased(), !id.isEmpty, seen.insert(id).inserted else { continue }
                kept.append(id)
            }
            return kept
        }
        let visible = fresh(run.stepSessionIDs.map(Optional.some) + run.passes.map(\.sessionID))
        let headless = fresh(run.passes.map(\.claudeSessionID) + run.state.nodes.values.map(\.claudeSessionID))
        return (visible, headless)
    }

    /// The figures of a run, from its passes, its changes and its
    /// conversations (keyed by lowercased id). `now` closes what still runs.
    public static func make(run: WorkflowRun, conversations: [String: Conversation], now: Date = Date()) -> CombatantStats {
        var stats = CombatantStats()
        let end = run.finishedAt ?? now
        stats.totalSeconds = max(0, end.timeIntervalSince(run.startedAt))

        let ids = conversationIDs(of: run)
        var priced: Decimal = 0
        var allPriced = true
        var tally = ActivityTally()
        for id in ids.visible + ids.headless {
            guard let conversation = conversations[id] else {
                stats.complete = false
                allPriced = false
                continue
            }
            if let usage = conversation.usage {
                stats.inputTokens += usage.inputTokens
                stats.outputTokens += usage.outputTokens
                stats.cacheReadTokens += usage.cacheReadTokens
                stats.cacheWriteTokens += usage.cacheWriteTokens
                stats.turns += usage.turnCount
                if let cost = usage.cost { priced += cost } else { allPriced = false }
            } else {
                stats.complete = false
                allPriced = false
            }
            if let more = conversation.tally { tally.merge(more) }
        }
        stats.toolCalls = ActivityTally.Kind.allCases.reduce(0) { $0 + tally.total($1) }
        stats.toolFailures = ActivityTally.Kind.allCases.reduce(0) { total, kind in
            total + tally.lines(kind).reduce(0) { $0 + $1.failures }
        }
        if allPriced, !(ids.visible + ids.headless).isEmpty {
            stats.costUSD = NSDecimalNumber(decimal: priced).doubleValue
        } else if run.costUSD > 0 {
            stats.costUSD = run.costUSD
        }

        // Time: visible sessions by their states, headless steps by their passes.
        for id in ids.visible {
            let split = timeSplit(conversations[id]?.transitions ?? [], until: end)
            stats.workingSeconds += split.working
            stats.waitingSeconds += split.waiting
            stats.waits += split.waits
        }
        let commands = Set(run.workflow.nodes.compactMap { node -> String? in
            if case .command = node.kind { return node.id }
            return nil
        })
        for pass in run.passes where pass.sessionID == nil && !commands.contains(pass.step) {
            stats.workingSeconds += pass.duration
        }

        // Fix rounds: the passes of agent steps beyond their first.
        stats.fixPasses = Dictionary(grouping: run.passes.filter { !commands.contains($0.step) }, by: \.step)
            .values.reduce(0) { $0 + max(0, ($1.map(\.pass).max() ?? 1) - 1) }

        if let changes = run.changes {
            stats.files = changes.files
            stats.additions = changes.additions
            stats.deletions = changes.deletions
            stats.commits = changes.commits
        }
        let trials = run.passes.filter { $0.step == ArenaWorkflow.trialStep }
        stats.trialRuns = trials.count
        stats.trialSeconds = trials.reduce(0) { $0 + $1.duration }
        stats.trialVerdict = ArenaWorkflow.trialVerdict(of: run)
        return stats
    }

    /// Seconds in `working` and in `needs_input`, from a session's state
    /// changes: each lasts until the next one, the last until `end`.
    public static func timeSplit(_ transitions: [(state: SessionState, at: Date)], until end: Date)
        -> (working: Double, waiting: Double, waits: Int) {
        let sorted = transitions.sorted { $0.at < $1.at }
        var working = 0.0, waiting = 0.0, waits = 0
        for (index, change) in sorted.enumerated() {
            let next = index + 1 < sorted.count ? sorted[index + 1].at : end
            let span = max(0, min(next, end).timeIntervalSince(change.at))
            switch change.state {
            case .working: working += span
            case .needsInput:
                waiting += span
                waits += 1
            default: break
            }
        }
        return (working, waiting, waits)
    }

    /// When a session waited for the person: the spans the timeline hatches.
    public static func waitSpans(_ transitions: [(state: SessionState, at: Date)], until end: Date)
        -> [(start: Date, end: Date)] {
        let sorted = transitions.sorted { $0.at < $1.at }
        return sorted.enumerated().compactMap { index, change in
            guard change.state == .needsInput else { return nil }
            let next = index + 1 < sorted.count ? sorted[index + 1].at : end
            return (change.at, min(next, end))
        }
    }
}

/// The marks an arena's best figures earn (ADR-0026).
public enum ArenaDistinction: String, CaseIterable, Codable, Sendable {
    case fastest, cheapest, leanest, unaided

    public var label: String {
        switch self {
        case .fastest: "Fastest"
        case .cheapest: "Cheapest"
        case .leanest: "Leanest diff"
        case .unaided: "No help needed"
        }
    }

    public var symbol: String {
        switch self {
        case .fastest: "hare"
        case .cheapest: "dollarsign.circle"
        case .leanest: "scissors"
        case .unaided: "hand.raised.slash"
        }
    }

    /// Who earns what. Speed, cost and size go to the best among those whose
    /// trial is green (everyone, in an arena without a trial) and who changed
    /// something; ties share. « No help needed » goes to each of those that
    /// never waited for the person — in an arena where someone did.
    public static func award(_ stats: [UUID: CombatantStats], hasTrial: Bool) -> [UUID: [ArenaDistinction]] {
        var awards: [UUID: [ArenaDistinction]] = [:]
        let eligible = stats.filter { _, s in (!hasTrial || s.trialVerdict == "pass") && s.files > 0 }
        func best(_ distinction: ArenaDistinction, _ value: (CombatantStats) -> Double?) {
            let values = eligible.compactMap { id, s in value(s).map { (id, $0) } }
            guard values.count >= 1, stats.count >= 2, let low = values.map(\.1).min() else { return }
            for (id, v) in values where v == low { awards[id, default: []].append(distinction) }
        }
        best(.fastest) { $0.totalSeconds }
        best(.cheapest) { $0.costUSD }
        best(.leanest) { Double($0.linesChanged) }
        if stats.values.contains(where: { $0.waits > 0 }) {
            for (id, s) in eligible where s.waits == 0 { awards[id, default: []].append(.unaided) }
        }
        return awards
    }
}
