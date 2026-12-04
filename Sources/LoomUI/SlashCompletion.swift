import LoomCore
import SwiftUI

/// The `/` of the chat's composer: what is being typed, and the commands
/// it may be. Pure, and kept apart from the view, which only shows it.
public enum SlashCompletion {

    /// The command being typed: the message starts with `/` and holds no
    /// space or line break yet — claude reads a command only there. `nil`
    /// otherwise; empty right after the slash.
    public static func query(in text: String) -> String? {
        guard text.first == "/" else { return nil }
        let rest = text.dropFirst()
        guard !rest.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        return String(rest)
    }

    /// The commands `query` may be, most relevant first, read again at each
    /// keystroke: the exact name (or alias), then the names it starts —
    /// shorter first —, then the names one of whose words it starts
    /// (`review` in `security-review`), then the names that hold it, then
    /// those it threads through word by word (`sr`, `secrev`), then — from
    /// three letters — the descriptions one of whose words it starts.
    /// Letters scattered through a name do not match: each new letter
    /// narrows the list. Ties keep the catalog's order; an empty query
    /// keeps it all.
    public static func matches(_ query: String, in catalog: [SlashCommand]) -> [SlashCommand] {
        matches(query, in: Index(catalog))
    }

    /// `matches(_:in:)` over a catalog read once: what is folded for the
    /// match is folded when the catalog arrives, not at each keystroke.
    public static func matches(_ query: String, in index: Index) -> [SlashCommand] {
        let catalog = index.commands
        let needle = String(CommandPalette.key(for: query.trimmingCharacters(in: .whitespaces)))
        guard !needle.isEmpty else { return catalog }
        var ranked: [(position: Int, rank: Int, length: Int)] = []
        for position in catalog.indices {
            guard let rank = rank(needle, at: position, in: index) else { continue }
            ranked.append((position, rank, catalog[position].name.count))
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.length != rhs.length { return lhs.length < rhs.length }
            return lhs.position < rhs.position
        }
        return ranked.map { catalog[$0.position] }
    }

    /// How well `needle` (folded) names the command at `position`: lower
    /// is better, nil is no match.
    static func rank(_ needle: String, at position: Int, in index: Index) -> Int? {
        let names = index.starts[position]
        if names.contains(needle) { return 0 }
        if names.contains(where: { $0.hasPrefix(needle) }) { return 1 }
        let words = index.words[position]
        if words.contains(where: { $0.hasPrefix(needle) }) { return 2 }
        if needle.count >= 2, names.contains(where: { $0.contains(needle) }) { return 3 }
        if needle.count >= 2, threads(Array(needle), through: words) { return 4 }
        if needle.count >= 3, index.details[position].contains(where: { $0.hasPrefix(needle) }) { return 5 }
        return nil
    }

    /// The query read as the starts of the name's words, in order: each
    /// word gives one letter or more from its start (`sr`, `secrev`,
    /// `sec-r` for `security-review`).
    static func threads(_ query: [Character], through words: [String]) -> Bool {
        let letters = words.map { Array($0) }
        func match(_ q: Int, _ w: Int) -> Bool {
            if q == query.count { return true }
            guard w < letters.count else { return false }
            let word = letters[w]
            var taken = 0
            // As many letters of this word as follow, then the next word —
            // or fewer, when the rest needs them elsewhere.
            while taken < word.count, q + taken < query.count, word[taken] == query[q + taken] {
                taken += 1
            }
            if taken > 0 {
                var count = taken
                while count > 0 {
                    if match(q + count, w + 1) { return true }
                    count -= 1
                }
            }
            return match(q, w + 1)
        }
        return match(0, 0)
    }

    /// A catalog as the match reads it, built once per catalog.
    public struct Index: Sendable {
        public let commands: [SlashCommand]
        /// Folded names a typed prefix may start: the name, its part after
        /// a plugin's `:`, its aliases.
        let starts: [[String]]
        /// The name's words (split at `-`, `_`, `:` and spaces), folded.
        let words: [[String]]
        /// The description's words, folded.
        let details: [[String]]

        public init(_ commands: [SlashCommand]) {
            self.commands = commands
            starts = commands.map { command in
                var names: [String] = []
                for name in [command.name] + command.aliases {
                    let lowered = String(CommandPalette.key(for: name))
                    names.append(lowered)
                    // A plugin's `name:skill` starts where its skill does, too.
                    if let local = lowered.split(separator: ":").last, local.count < lowered.count {
                        names.append(String(local))
                    }
                }
                return names
            }
            words = commands.map { command in
                SlashCompletion.words(of: String(CommandPalette.key(for: command.name)))
            }
            details = commands.map { command in
                String(CommandPalette.key(for: command.description))
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    .map(String.init)
            }
        }
    }

    /// `security-review` as `security`, `review`.
    static func words(of name: String) -> [String] {
        name.split(whereSeparator: { "-_: ".contains($0) }).map(String.init)
    }
}

/// The last catalog indexed and the last query answered: the composer asks
/// several times per keystroke (the list, Return, Tab, the arrows), and
/// only the first asking does the work.
final class SlashMatcher {
    private var index = SlashCompletion.Index([])
    private var query: String?
    private var result: [SlashCommand] = []

    func matches(_ query: String, in catalog: [SlashCommand]) -> [SlashCommand] {
        if catalog != index.commands {
            index = SlashCompletion.Index(catalog)
            self.query = nil
        }
        if query != self.query {
            result = SlashCompletion.matches(query, in: index)
            self.query = query
        }
        return result
    }
}

/// The commands offered above the composer while a `/` is typed: one row
/// each, the one Return or Tab takes picked out.
struct SlashSuggestionList: View {
    let commands: [SlashCommand]
    let selected: Int
    let onChoose: (SlashCommand) -> Void

    /// Rows shown before the list scrolls.
    private static let visibleRows = 8
    private static let rowHeight: CGFloat = 30

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                        SlashSuggestionRow(command: command, isSelected: index == selected) {
                            onChoose(command)
                        }
                        .id(index)
                    }
                }
                .padding(DefaultTheme.space(4))
            }
            .scrollIndicators(commands.count > Self.visibleRows ? .automatic : .never)
            // At most its rows, less in a short pane: the list scrolls, the
            // field below keeps its height.
            .frame(maxHeight: DefaultTheme.size(Self.rowHeight) * CGFloat(min(commands.count, Self.visibleRows))
                   + DefaultTheme.space(8))
            .onChange(of: selected) { proxy.scrollTo(selected) }
            // Filtered again by a keystroke: the best match, at the top, in view.
            .onChange(of: commands) { proxy.scrollTo(0, anchor: .top) }
        }
        .background(DefaultTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
            .strokeBorder(DefaultTheme.line2, lineWidth: 1))
        .themeShadow(.sm, radius: 10)
    }
}

private struct SlashSuggestionRow: View {
    let command: SlashCommand
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    private var icon: String {
        switch command.kind {
        case .skill: "sparkles"
        case .command: command.source == .plugin ? "puzzlepiece.extension" : "text.bubble"
        case .builtIn: command.opensInTerminal ? "terminal" : "chevron.right"
        }
    }

    private var sourceLabel: String? {
        switch command.source {
        case .builtIn: nil
        case .project: command.kind == .skill ? "project skill" : "project"
        case .user: command.kind == .skill ? "skill" : "user"
        case .plugin: command.plugin.map { "plugin · \($0)" } ?? "plugin"
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DefaultTheme.space(8)) {
                AppIcon(icon, size: 12)
                    .foregroundStyle(isSelected ? DefaultTheme.primaryText : DefaultTheme.secondaryText)
                    .frame(width: DefaultTheme.size(16))
                HStack(spacing: DefaultTheme.space(4)) {
                    Text("/\(command.name)")
                        .themeFont(size: 12.5, weight: .medium, design: .monospaced)
                        .foregroundStyle(DefaultTheme.primaryText)
                    if let hint = command.argumentHint {
                        Text(hint)
                            .themeFont(size: 11.5, design: .monospaced)
                            .foregroundStyle(DefaultTheme.mutedText)
                    }
                }
                .lineLimit(1)
                .layoutPriority(1)
                Text(command.description)
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: DefaultTheme.space(8))
                if command.opensInTerminal {
                    Text("in the terminal")
                        .themeFont(size: 10.5)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .fixedSize()
                } else if let sourceLabel {
                    Text(sourceLabel)
                        .themeFont(size: 10.5)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, DefaultTheme.space(8))
            .frame(height: DefaultTheme.size(30))
            .background(isSelected ? DefaultTheme.wash2 : (hovered ? DefaultTheme.wash2.opacity(0.5) : .clear),
                        in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(command.description)
    }
}
