import Testing
import Foundation
@testable import LoomGit

// Stacked PRs: a PR based on another PR's branch sits on top of it.
@Suite("PRStack — stacked pull requests")
struct PRStackTests {

    private func pr(_ number: Int, branch: String, base: String = "main") -> GitHubService.PullRequest {
        GitHubService.PullRequest(number: number, title: "PR \(number)", author: "ana",
                                  branch: branch, baseBranch: base, reviewDecision: "",
                                  checksPassing: true, isDraft: false, updatedAt: "", url: "")
    }

    @Test("a chain is one stack, bottom first")
    func chain() {
        let prs = [pr(3, branch: "c", base: "b"), pr(1, branch: "a"), pr(2, branch: "b", base: "a")]
        #expect(PRStack.stacks(in: prs).map { $0.map(\.number) } == [[1, 2, 3]])
        #expect(PRStack.stack(containing: 3, in: prs)?.map(\.number) == [1, 2, 3])
    }

    @Test("a PR alone is in no stack")
    func alone() {
        let prs = [pr(1, branch: "a"), pr(2, branch: "b"), pr(3, branch: "c", base: "a")]
        #expect(PRStack.stacks(in: prs).map { $0.map(\.number) } == [[1, 3]])
        #expect(PRStack.stack(containing: 2, in: prs) == nil)
        #expect(PRStack.stack(containing: 9, in: prs) == nil)
    }

    @Test("two PRs on the same parent share its stack, level by level")
    func fork() {
        let prs = [pr(1, branch: "a"), pr(5, branch: "e", base: "a"), pr(4, branch: "d", base: "a"),
                   pr(6, branch: "f", base: "d")]
        #expect(PRStack.stack(containing: 6, in: prs)?.map(\.number) == [1, 4, 5, 6])
    }

    @Test("a head branch two PRs share links nothing; a cycle ends")
    func ambiguousAndCycle() {
        let shared = [pr(1, branch: "x"), pr(2, branch: "x"), pr(3, branch: "y", base: "x")]
        #expect(PRStack.stacks(in: shared).isEmpty)
        let cycle = [pr(1, branch: "a", base: "b"), pr(2, branch: "b", base: "a")]
        #expect(PRStack.stack(containing: 1, in: cycle)?.count == 2)
    }
}
