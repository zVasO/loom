import Foundation

/// Something typed after a `/` at the start of a message to claude: one of
/// its own commands (`/clear`), a command written in Markdown
/// (`.claude/commands/<name>.md`), or a skill. What the chat's composer
/// offers as the message's first word is typed.
public struct SlashCommand: Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        /// Claude Code's own: `/clear`, `/compact`, `/model`.
        case builtIn
        /// A Markdown file in a `commands` folder.
        case command
        /// A folder with a `SKILL.md`.
        case skill
    }

    /// Where it was found: claude reads the project's ahead of the user's.
    public enum Source: String, Sendable {
        case builtIn, project, user, plugin
    }

    /// Without its slash: `review`, `superpowers:brainstorm`.
    public var name: String
    public var description: String
    /// What the command expects after it, as its file says (`<pr-number>`).
    public var argumentHint: String?
    public var kind: Kind
    public var source: Source
    /// The plugin it comes from, for a plugin's commands and skills.
    public var plugin: String?
    /// One of claude's own that answers with a picker or a dialog drawn in
    /// the terminal (`/model`, `/resume`): the chat cannot show it.
    public var opensInTerminal: Bool
    /// Other names claude runs it by (`/review` for `/code-review`): typed,
    /// they find it too.
    public var aliases: [String]

    public var id: String { name }

    public init(name: String, description: String, argumentHint: String? = nil,
                kind: Kind, source: Source, plugin: String? = nil, opensInTerminal: Bool = false,
                aliases: [String] = []) {
        self.name = name
        self.description = description
        self.argumentHint = argumentHint
        self.kind = kind
        self.source = source
        self.plugin = plugin
        self.opensInTerminal = opensInTerminal
        self.aliases = aliases
    }

    /// What the field holds once it is chosen: the command and a space, the
    /// caret ready for its arguments.
    public var completion: String { "/\(name) " }
}
