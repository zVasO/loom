import Foundation

/// How the Sessions tab files its workspaces: under their project's folder,
/// one group each, or in a single list.
public enum WorkspaceGrouping: String, CaseIterable, Sendable {
    case folder
    case flat
}

/// The order of the workspace cards inside each group. `manual` is the
/// order the user dragged them into (`SessionOrder`); the others are
/// computed, and leave that order alone for the day the user comes back to it.
public enum WorkspaceSort: String, CaseIterable, Sendable {
    case manual
    case newest
    case oldest
    case name

    /// Only the user's own order can be changed by dragging a card.
    public var allowsDragging: Bool { self == .manual }

    /// `items` in this order. Ties keep the newest first, then the input
    /// order, so the list never shuffles between two passes.
    public func sorted<T>(_ items: [T], manual: SessionOrder,
                          id: (T) -> SessionID,
                          createdAt: (T) -> Date,
                          title: (T) -> String) -> [T] {
        switch self {
        case .manual:
            return manual.sorted(items, id: id, createdAt: createdAt)
        case .newest, .oldest, .name:
            let indexed = Array(items.enumerated())
            return indexed.sorted { lhs, rhs in
                let (l, r) = (lhs.element, rhs.element)
                if self == .name {
                    let order = title(l).localizedStandardCompare(title(r))
                    if order != .orderedSame { return order == .orderedAscending }
                }
                let (dl, dr) = (createdAt(l), createdAt(r))
                if dl != dr { return self == .oldest ? dl < dr : dl > dr }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }
    }
}
