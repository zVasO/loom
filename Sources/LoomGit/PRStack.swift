import Foundation

/// Stacked pull requests: a PR whose base branch is the head branch of
/// another open PR of the same list sits on top of it. A stack is every PR
/// so linked, bottom first — the one that merges into the default branch,
/// then the PRs on top of it, level by level. A PR that sits on nothing and
/// carries nothing is in no stack.
public enum PRStack {

    /// Every stack of a list (two PRs or more), the lowest PR number first.
    public static func stacks(in prs: [GitHubService.PullRequest]) -> [[GitHubService.PullRequest]] {
        let graph = Graph(prs)
        var seen: Set<Int> = []
        var result: [[GitHubService.PullRequest]] = []
        for pr in prs.sorted(by: { $0.number < $1.number }) where !seen.contains(pr.number) {
            let members = graph.component(of: pr)
            seen.formUnion(members.map(\.number))
            if members.count >= 2 { result.append(members) }
        }
        return result.sorted { ($0.first?.number ?? 0) < ($1.first?.number ?? 0) }
    }

    /// The stack a PR belongs to, bottom first — nil when it stands alone
    /// or is not in the list.
    public static func stack(containing number: Int,
                             in prs: [GitHubService.PullRequest]) -> [GitHubService.PullRequest]? {
        guard let pr = prs.first(where: { $0.number == number }) else { return nil }
        let members = Graph(prs).component(of: pr)
        return members.count >= 2 ? members : nil
    }

    /// The links between the PRs of one list: who sits on whom.
    private struct Graph {
        /// A PR, by number, to the PR whose head branch is its base.
        var parent: [Int: GitHubService.PullRequest] = [:]
        /// A PR, by number, to the PRs whose base is its head branch.
        var children: [Int: [GitHubService.PullRequest]] = [:]

        init(_ prs: [GitHubService.PullRequest]) {
            // A head branch two PRs share (forks) is ambiguous: no link.
            var byBranch: [String: [GitHubService.PullRequest]] = [:]
            for pr in prs where !pr.branch.isEmpty {
                byBranch[pr.branch, default: []].append(pr)
            }
            for pr in prs where !pr.baseBranch.isEmpty && pr.baseBranch != pr.branch {
                guard let owners = byBranch[pr.baseBranch], owners.count == 1,
                      let below = owners.first, below.number != pr.number else { continue }
                parent[pr.number] = below
                children[below.number, default: []].append(pr)
            }
        }

        /// The PRs linked to one, bottom first then level by level, the
        /// lower number first within a level. A cycle (two PRs on each
        /// other's branch) stops at the PR met twice.
        func component(of pr: GitHubService.PullRequest) -> [GitHubService.PullRequest] {
            var root = pr
            var climbed: Set<Int> = [pr.number]
            while let below = parent[root.number], !climbed.contains(below.number) {
                climbed.insert(below.number)
                root = below
            }
            var result: [GitHubService.PullRequest] = []
            var visited: Set<Int> = []
            var level = [root]
            while !level.isEmpty {
                var next: [GitHubService.PullRequest] = []
                for item in level.sorted(by: { $0.number < $1.number }) where !visited.contains(item.number) {
                    visited.insert(item.number)
                    result.append(item)
                    next.append(contentsOf: children[item.number] ?? [])
                }
                level = next
            }
            return result
        }
    }
}
