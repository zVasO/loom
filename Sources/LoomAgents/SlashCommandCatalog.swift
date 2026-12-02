import Foundation
import LoomCore

/// What can follow a `/` in a message to claude, for the chat's composer:
/// the commands and skills of the project and of the user, those of the
/// enabled plugins, then claude's own. The filesystem is the source of
/// truth, as for `SkillsCatalog`: every scan re-reads it.
public enum SlashCommandCatalog {

    /// Everything, in the order the composer offers it before anything is
    /// typed: the project's, the user's, the plugins', then claude's own.
    /// A name is offered once: the first one found is the one claude runs.
    ///
    /// - Parameters:
    ///   - configDirectory: claude's user folder (`~/.claude`): its
    ///     `commands`, `skills`, `plugins` and `settings.json`.
    ///   - projectDirectory: the session's working directory, whose
    ///     `.claude` holds the project's.
    public static func scan(configDirectory: URL?, projectDirectory: URL?) -> [SlashCommand] {
        let projectClaude = projectDirectory?.appendingPathComponent(".claude")
        var found: [SlashCommand] = []
        if let projectClaude {
            found += commands(in: projectClaude.appendingPathComponent("commands"), source: .project)
            found += skills(in: projectClaude.appendingPathComponent("skills"), source: .project)
        }
        if let configDirectory {
            found += commands(in: configDirectory.appendingPathComponent("commands"), source: .user)
            found += skills(in: configDirectory.appendingPathComponent("skills"), source: .user)
            found += pluginCommands(configDirectory: configDirectory, projectClaude: projectClaude)
        }
        found += builtIns
        var seen = Set<String>()
        return found.filter { seen.insert($0.name).inserted }
    }

    // MARK: claude's own

    /// The commands claude answers itself. Those that draw a picker or a
    /// dialog in the terminal say so: typed from the chat, they run, but
    /// what they show is over there.
    ///
    /// claude lists its own when asked (`ClaudeCommandList`), but not those
    /// only its terminal can show: those marked `terminal` complete its
    /// list. The others stand in for it when claude cannot be asked.
    public static let builtIns: [SlashCommand] = [
        builtIn("clear", "Clear the conversation and start afresh", hint: "[name]"),
        builtIn("compact", "Summarize the conversation to free up context", hint: "[instructions]"),
        builtIn("context", "Show what fills the context window"),
        builtIn("usage", "Show the session's cost, the plan's usage and its limits"),
        builtIn("code-review", "Review the current diff or a PR for bugs", hint: "[pr]"),
        builtIn("security-review", "Review the pending changes for security issues"),
        builtIn("init", "Write a CLAUDE.md describing the codebase"),
        builtIn("simplify", "Clean up the changed code without changing behavior"),
        builtIn("debug", "Turn on debug logging and investigate problems", hint: "[issue]"),
        builtIn("loop", "Repeat a prompt or command on an interval", hint: "[interval] [prompt]"),
        builtIn("batch", "Plan a large change; background agents each open a PR", hint: "<instruction>"),
        builtIn("effort", "Set the model's effort level", hint: "[level]"),
        builtIn("fast", "Toggle fast mode", hint: "[on|off]"),
        builtIn("rename", "Rename the conversation", hint: "[name]"),
        builtIn("insights", "Analyze your Claude Code sessions"),
        builtIn("reload-plugins", "Activate pending plugin changes"),
        builtIn("statusline", "Set up the status line"),
        builtIn("model", "Choose the model", hint: "[model]", terminal: true),
        builtIn("config", "Open the settings", terminal: true),
        builtIn("mcp", "Manage the MCP servers", terminal: true),
        builtIn("output-style", "Choose the output style", terminal: true),
        builtIn("doctor", "Check the installation", terminal: true),
        builtIn("add-dir", "Add a working directory", hint: "<path>", terminal: true),
        builtIn("agents", "Manage the sub-agents", terminal: true),
        builtIn("btw", "Ask a side question without interrupting claude", terminal: true),
        builtIn("copy", "Copy claude's last answer", terminal: true),
        builtIn("diff", "Show the changes made in this session", terminal: true),
        builtIn("exit", "Quit claude", terminal: true),
        builtIn("export", "Export the conversation to a file or the clipboard", hint: "[file]", terminal: true),
        builtIn("feedback", "Send feedback or report a bug", terminal: true),
        builtIn("fork", "Branch the conversation into a new session", terminal: true),
        builtIn("help", "List the commands", terminal: true),
        builtIn("hooks", "Manage the hooks", terminal: true),
        builtIn("ide", "Connect to an IDE", terminal: true),
        builtIn("keybindings", "Open the keyboard shortcuts file", terminal: true),
        builtIn("login", "Sign in to an Anthropic account", terminal: true),
        builtIn("logout", "Sign out", terminal: true),
        builtIn("memory", "Edit the memory files (CLAUDE.md)", terminal: true),
        builtIn("permissions", "Manage the permission rules", terminal: true),
        builtIn("plan", "Enter plan mode", terminal: true),
        builtIn("plugin", "Manage the plugins", terminal: true),
        builtIn("privacy-settings", "View and update the privacy settings", terminal: true),
        builtIn("release-notes", "Show the release notes", terminal: true),
        builtIn("remote-control", "Continue this session from another device", terminal: true),
        builtIn("resume", "Resume another conversation", hint: "[session]", terminal: true),
        builtIn("rewind", "Go back to an earlier point of the conversation", terminal: true),
        builtIn("skills", "List the available skills", terminal: true),
        builtIn("status", "Show the version, the model and the account", terminal: true),
        builtIn("tasks", "List the background tasks", terminal: true),
        builtIn("terminal-setup", "Set up Shift-Return for line breaks", terminal: true),
        builtIn("theme", "Change the theme", terminal: true),
    ]

    private static func builtIn(_ name: String, _ description: String, hint: String? = nil,
                                terminal: Bool = false) -> SlashCommand {
        SlashCommand(name: name, description: description, argumentHint: hint,
                     kind: .builtIn, source: .builtIn, opensInTerminal: terminal)
    }

    // MARK: Markdown commands

    /// The `.md` files of a `commands` folder, its sub-folders included: a
    /// sub-folder sorts the commands, it does not rename them.
    public static func commands(in directory: URL, source: SlashCommand.Source,
                                plugin: String? = nil) -> [SlashCommand] {
        guard let walker = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [SlashCommand] = []
        for case let file as URL in walker where file.pathExtension.lowercased() == "md" {
            let content = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let (front, body) = frontmatter(of: content)
            let base = file.deletingPathExtension().lastPathComponent
            found.append(SlashCommand(name: plugin.map { "\($0):\(base)" } ?? base,
                                      description: front["description"] ?? firstLine(of: body),
                                      argumentHint: front["argument-hint"].flatMap { $0.isEmpty ? nil : $0 },
                                      kind: .command, source: source, plugin: plugin))
        }
        return found.sorted { $0.name < $1.name }
    }

    // MARK: Skills

    /// The skills of a folder, as `SkillsCatalog` reads them, less those
    /// their author keeps out of the `/` menu (`user-invocable: false`).
    public static func skills(in directory: URL, source: SlashCommand.Source,
                              plugin: String? = nil) -> [SlashCommand] {
        let scope: SkillEntry.Scope = source == .project ? .project : .global
        let entries = SkillsCatalog.scan(globalDirectory: scope == .global ? directory : nil,
                                         projectDirectory: scope == .project ? directory : nil)
        return entries.compactMap { skill in
            if let path = skill.path,
               let content = try? String(contentsOf: path, encoding: .utf8),
               frontmatter(of: content).fields["user-invocable"]?.lowercased() == "false" {
                return nil
            }
            return SlashCommand(name: plugin.map { "\($0):\(skill.name)" } ?? skill.name,
                                description: unquoted(skill.description),
                                kind: .skill, source: source, plugin: plugin)
        }
    }

    // MARK: Plugins

    /// The commands and skills of the plugins claude has installed and the
    /// settings enable, named `<plugin>:<name>` as claude names them.
    static func pluginCommands(configDirectory: URL, projectClaude: URL?) -> [SlashCommand] {
        let registry = configDirectory.appendingPathComponent("plugins/installed_plugins.json")
        guard let data = try? Data(contentsOf: registry),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = object["plugins"] as? [String: Any] else { return [] }
        let settings = [configDirectory.appendingPathComponent("settings.json")]
            + (projectClaude.map { [$0.appendingPathComponent("settings.json"),
                                    $0.appendingPathComponent("settings.local.json")] } ?? [])
        let enabled = enabledPlugins(in: settings)
        var found: [SlashCommand] = []
        for key in plugins.keys.sorted() where enabled[key] == true {
            // `name@marketplace` → `name`; an install as one record or as a list.
            let name = String(key.split(separator: "@", maxSplits: 1).first ?? Substring(key))
            let installs = (plugins[key] as? [[String: Any]]) ?? [(plugins[key] as? [String: Any]) ?? [:]]
            guard let path = installs.compactMap({ $0["installPath"] as? String }).last else { continue }
            let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            found += commands(in: root.appendingPathComponent("commands"), source: .plugin, plugin: name)
            found += skills(in: root.appendingPathComponent("skills"), source: .plugin, plugin: name)
        }
        return found
    }

    /// `enabledPlugins` across the settings files, the later ones winning.
    private static func enabledPlugins(in files: [URL]) -> [String: Bool] {
        var enabled: [String: Bool] = [:]
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let plugins = object["enabledPlugins"] as? [String: Any] else { continue }
            for (key, value) in plugins {
                if let flag = value as? Bool { enabled[key] = flag }
            }
        }
        return enabled
    }

    // MARK: Frontmatter

    /// Single-line `key: value` pairs between the first two `---`, quotes
    /// taken off; and what follows them.
    static func frontmatter(of content: String) -> (fields: [String: String], body: Substring) {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            return ([:], Substring(content))
        }
        var fields: [String: String] = [:]
        for (index, line) in lines.enumerated().dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                let rest = lines[(index + 1)...].joined(separator: "\n")
                return (fields, Substring(rest))
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            fields[key] = unquoted(value)
        }
        // Never closed: all of it was the header.
        return (fields, "")
    }

    /// A command without a description shows its first line, as claude does.
    private static func firstLine(of body: Substring) -> String {
        for line in body.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespaces))
            if !text.isEmpty { return String(text.prefix(160)) }
        }
        return ""
    }

    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last,
              first == "\"" || first == "'" else { return value }
        return String(value.dropFirst().dropLast())
    }
}
