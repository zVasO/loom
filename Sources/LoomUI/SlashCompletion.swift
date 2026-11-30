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

    /// The commands `query` may be, best first: those whose name starts
    /// with it, then those it threads through as the ⌘K palette matches
    /// (a word starts after `-`, `_` or `:`), then those whose description
    /// holds it. Ties keep the catalog's order; an empty query keeps it all.
    public static func matches(_ query: String, in catalog: [SlashCommand]) -> [SlashCommand] {
        let needle = query.lowercased()
        guard !needle.isEmpty else { return catalog }
        var prefixed: [Int] = []
        var rest: [Int] = []
        for (index, command) in catalog.enumerated() {
            let name = command.name.lowercased()
            // A plugin's `name:skill` starts where its skill does, too.
            let local = name.split(separator: ":").last.map(String.init) ?? name
            if name.hasPrefix(needle) || local.hasPrefix(needle) {
                prefixed.append(index)
            } else {
                rest.append(index)
            }
        }
        // The exact name, then the shorter names: `/re` offers `review` before `release-notes`.
        prefixed.sort { lhs, rhs in
            let left = catalog[lhs].name.count, right = catalog[rhs].name.count
            let leftExact = catalog[lhs].name.lowercased() == needle
            let rightExact = catalog[rhs].name.lowercased() == needle
            if leftExact != rightExact { return leftExact }
            return left != right ? left < right : lhs < rhs
        }
        let names = rest.map { spaced(catalog[$0].name) }
        let details = rest.map { catalog[$0].description }
        let ranked = CommandPalette.rankIndices(query: needle, names: names, details: details)
            .map { rest[$0] }
        return (prefixed + ranked).map { catalog[$0] }
    }

    /// The name as the palette's matching reads words: `security-review`
    /// as `security review`, so `sr` finds it.
    private static func spaced(_ name: String) -> String {
        String(name.map { "-_:".contains($0) ? " " : $0 })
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
