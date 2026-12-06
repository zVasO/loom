import Foundation

/// Lines of one code card that the reviewer selected to ask about — a click,
/// then a shift-click — ready to go to the review session as a diff block.
public struct QuestExcerpt: Equatable, Sendable {
    public var file: String
    /// The selected lines, in the card's order.
    public var lines: [QuestCodeLine]

    /// The lines of `card` from `from` to `to` (either order); nil when a key
    /// is not on the card. `to` nil selects `from` alone.
    public init?(card: QuestCodeCard, from: QuestLineKey, to: QuestLineKey? = nil) {
        let keys = card.lines.map { $0.key(file: card.file) }
        guard let start = keys.firstIndex(of: from) else { return nil }
        var end = start
        if let to {
            guard let index = keys.firstIndex(of: to) else { return nil }
            end = index
        }
        file = card.file
        lines = Array(card.lines[min(start, end)...max(start, end)])
    }

    /// Every selectable key the excerpt covers.
    public var keys: Set<QuestLineKey> { Set(lines.compactMap { $0.key(file: file) }) }

    /// `file L12–L18`, or `file L12` for one line. New-side numbers first;
    /// old ones (prefixed `old`) when the selection is only deletions.
    public var label: String {
        let news = lines.compactMap(\.new)
        let numbers = news.isEmpty ? lines.compactMap(\.old) : news
        let prefix = news.isEmpty ? "old L" : "L"
        guard let low = numbers.min(), let high = numbers.max() else { return file }
        return low == high ? "\(file) \(prefix)\(low)" : "\(file) \(prefix)\(low)–\(prefix)\(high)"
    }

    /// The lines with their diff markers, as `SplitDiffView` sends them.
    public var code: String {
        lines.map { line in
            let marker = switch line.kind {
            case .addition: "+ "
            case .deletion: "- "
            case .context: "  "
            }
            return marker + line.text
        }.joined(separator: "\n")
    }
}
