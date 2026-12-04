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

// A stack named by its GitHub page, and the stack API's answer.
@Suite("StackReference — a stack's URL; parseStack — its pull requests")
struct StackReferenceTests {

    @Test("a stack's page names its repository and number")
    func parse() {
        #expect(StackReference.parse("https://github.com/acme/api/stack/42")
                == StackReference(repo: "acme/api", number: 42))
        #expect(StackReference.parse("github.com/acme/api/stacks/7?x=1")
                == StackReference(repo: "acme/api", number: 7))
        #expect(StackReference.parse("acme/api/stack/3") == StackReference(repo: "acme/api", number: 3))
        #expect(StackReference.parse("https://github.com/acme/api/pull/42") == nil)
        #expect(StackReference.parse("https://example.com/acme/api/stack/42") == nil)
        #expect(StackReference.parse("acme/api#12") == nil)
    }

    @Test("the open pull requests, bottom first")
    func parseStack() throws {
        let json = #"{"number": 42, "pull_requests": [{"number": 101, "state": "open"},"#
            + #"{"number": 100, "state": "closed"}, {"number": 102, "state": "open"}]}"#
        #expect(try GitHubService.parseStack(Data(json.utf8)) == [101, 102])
    }
}
