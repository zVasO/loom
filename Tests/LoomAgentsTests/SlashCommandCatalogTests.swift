import Testing
import LoomAgents
import LoomCore
import Foundation

// The chat composer's `/`: the commands and skills of the project, of the
// user and of the enabled plugins, then claude's own — read from disk.

@Suite("SlashCommandCatalog — what a `/` may become")
struct SlashCommandCatalogTests {

    private func makeDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("loom-slash-\(UUID().uuidString.prefix(8))")
    }

    private func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test("a command's frontmatter gives its description and argument hint")
    func commandFrontmatter() throws {
        let project = makeDir()
        try write("---\ndescription: \"Ship it to staging\"\nargument-hint: <env>\n---\nDeploy $ARGUMENTS",
                  to: project.appendingPathComponent(".claude/commands/deploy.md"))
        let found = SlashCommandCatalog.scan(configDirectory: nil, projectDirectory: project)
        let deploy = try #require(found.first { $0.name == "deploy" })
        #expect(deploy.description == "Ship it to staging", "quotes taken off")
        #expect(deploy.argumentHint == "<env>")
        #expect(deploy.kind == .command)
        #expect(deploy.source == .project)
        #expect(deploy.completion == "/deploy ")
    }

    @Test("without a description, a command shows its first line; a sub-folder does not rename it")
    func commandFallback() throws {
        let user = makeDir()
        try write("\n# Explain the selected code\n\nMore.",
                  to: user.appendingPathComponent("commands/frontend/explain.md"))
        let found = SlashCommandCatalog.scan(configDirectory: user, projectDirectory: nil)
        let explain = try #require(found.first { $0.name == "explain" })
        #expect(explain.description == "Explain the selected code")
        #expect(explain.source == .user)
    }

    @Test("skills are offered, less those kept out of the menu")
    func skills() throws {
        let user = makeDir()
        try write("---\nname: brainstorm\ndescription: Shape an idea\n---",
                  to: user.appendingPathComponent("skills/brainstorm/SKILL.md"))
        try write("---\nname: hidden\ndescription: Model only\nuser-invocable: false\n---",
                  to: user.appendingPathComponent("skills/hidden/SKILL.md"))
        let found = SlashCommandCatalog.scan(configDirectory: user, projectDirectory: nil)
        #expect(found.contains { $0.name == "brainstorm" && $0.kind == .skill })
        #expect(!found.contains { $0.name == "hidden" })
    }

    @Test("the project's come first and shadow the user's; claude's own close the list")
    func order() throws {
        let user = makeDir()
        let project = makeDir()
        try write("---\ndescription: user version\n---", to: user.appendingPathComponent("commands/ship.md"))
        try write("---\ndescription: project version\n---",
                  to: project.appendingPathComponent(".claude/commands/ship.md"))
        let found = SlashCommandCatalog.scan(configDirectory: user, projectDirectory: project)
        #expect(found.first?.name == "ship")
        #expect(found.first?.description == "project version")
        #expect(found.filter { $0.name == "ship" }.count == 1)
        #expect(found.last?.kind == .builtIn)
        #expect(found.contains { $0.name == "clear" })
        #expect(found.first { $0.name == "model" }?.opensInTerminal == true)
    }

    @Test("an enabled plugin's commands and skills are named after it; a disabled one is not offered")
    func plugins() throws {
        let user = makeDir()
        let on = makeDir()
        let off = makeDir()
        try write("---\ndescription: Plan the work\n---", to: on.appendingPathComponent("commands/plan.md"))
        try write("---\nname: tdd\ndescription: Test first\n---",
                  to: on.appendingPathComponent("skills/tdd/SKILL.md"))
        try write("---\ndescription: Never shown\n---", to: off.appendingPathComponent("commands/nope.md"))
        try write("""
            {"version": 2, "plugins": {
              "superpowers@market": [{"installPath": "\(on.path)"}],
              "other@market": {"installPath": "\(off.path)"}
            }}
            """, to: user.appendingPathComponent("plugins/installed_plugins.json"))
        try write(#"{"enabledPlugins": {"superpowers@market": true, "other@market": false}}"#,
                  to: user.appendingPathComponent("settings.json"))
        let found = SlashCommandCatalog.scan(configDirectory: user, projectDirectory: nil)
        let plan = try #require(found.first { $0.name == "superpowers:plan" })
        #expect(plan.source == .plugin)
        #expect(plan.plugin == "superpowers")
        #expect(found.contains { $0.name == "superpowers:tdd" && $0.kind == .skill })
        #expect(!found.contains { $0.name.hasSuffix("nope") })
    }
}
