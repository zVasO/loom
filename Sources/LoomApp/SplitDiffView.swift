import LoomGit
import LoomUI
import SwiftUI

/// GitHub-style side-by-side diff: per-file sections (path, +/- counts,
/// collapsible), aligned old/new columns with line-number gutters and
/// red/green tinted backgrounds.
/// A selection, ready to be sent to the review session — possibly spanning
/// several files, in which case the code carries per-file headers.
struct DiffSnippet {
    let spans: [DiffSelection.FileSpan]

    /// A GitHub comment anchors to ONE place: only a single-span selection
    /// can be commented or suggested on.
    var isAnchorable: Bool { spans.count == 1 }
    /// All spans in one file: a file-level GitHub comment can still carry it.
    var isSingleFile: Bool { Set(spans.map(\.file)).count == 1 }
    var file: String { spans.first?.file ?? "" }
    var firstLine: Int { spans.first?.firstLine ?? 0 }
    var lastLine: Int { spans.last?.lastLine ?? 0 }
    var lineCount: Int {
        spans.reduce(0) { $0 + $1.code.split(separator: "\n", omittingEmptySubsequences: false).count }
    }

    /// One file: just the code. Several: each block titled by its file, so
    /// the reader never has to guess where a line came from.
    var code: String {
        guard spans.count > 1 else { return spans.first?.code ?? "" }
        return spans
            .map { "// \($0.file) L\($0.firstLine)–L\($0.lastLine)\n\($0.code)" }
            .joined(separator: "\n\n")
    }

    /// What the bar shows: one file's range, or how many files are covered.
    var label: String {
        guard let first = spans.first else { return "" }
        if spans.count == 1 { return "\(first.file) L\(first.firstLine)–L\(first.lastLine)" }
        return "\(spans.count) blocks across \(Set(spans.map(\.file)).count) files"
    }
}

struct SplitDiffView: View {
    let files: [DiffFileRows]
    /// Phase 4 — quick actions on a line selection. nil hides the bar's
    /// session actions (Copy always works).
    var onExplain: ((DiffSnippet) -> Void)?
    var onAsk: ((DiffSnippet, String) -> Void)?
    /// Adds the lines to the review session's input WITHOUT submitting —
    /// nil when no session pane is open.
    var onAddToSession: ((DiffSnippet) -> Void)?
    /// Posts a review comment on the PR; the Bool asks for a ```suggestion
    /// block (GitHub renders it as a one-click apply).
    var onComment: ((DiffSnippet, String, Bool) -> Void)?
    /// Posts a comment on a whole FILE (multi-hunk selections, "Select file").
    var onFileComment: ((String, String) -> Void)?
    /// Existing review comments, shown under the line they talk about.
    var comments: [GitHubService.ReviewComment] = []
    /// Replies inside a thread (thread's root comment id, text).
    var onReply: ((Int, String) -> Void)?
    /// Keeps the comment for the review instead of posting it now — GitHub's
    /// "Start a review". nil hides the button. Same shape as `onComment`.
    var onDraftComment: ((DiffSnippet, String, Bool) -> Void)?
    /// Drafted comments, shown pending under the lines they hang on.
    var drafts: [DraftComment] = []
    var onRemoveDraft: ((UUID) -> Void)?
    /// Unified layout: one full-width column (deletions then additions) —
    /// whole lines stay readable; split keeps old/new aligned side by side.
    var unified = false
    /// Syntax colours per line, computed after the diff; empty paints plain.
    var highlights = DiffHighlights.none
    /// GitHub's "Viewed" checkbox per file: checked files fold away.
    var viewed: Set<String> = []
    /// Viewed once, changed since: unchecked again, and flagged.
    var changedSinceViewed: Set<String> = []
    var onToggleViewed: ((String, Bool) -> Void)?

    @State private var collapsed: Set<String> = []
    /// The selection's two ends, addressed globally — an interval between two
    /// row identifiers naturally spans hunks AND files.
    @State private var anchor: DiffSelection.RowID?
    @State private var head: DiffSelection.RowID?
    /// Set while a drag is in flight.
    @State private var dragging = false
    /// What the action bar is composing, and its text.
    @State private var composer: Composer = .none
    @State private var draft = ""
    /// EVERY row's y span, in ONE coordinate space keyed by global row id,
    /// and the diff's own size. (A per-hunk dictionary meant each hunk
    /// overwrote the others' entries, so a drag in one file was resolved
    /// against another file's geometry — that is what selected lines nowhere
    /// near the cursor.) A REFERENCE, not state: scrolling materialises new
    /// rows, which publish new spans, and a state write there re-ran this
    /// whole body — every row of a large PR — on every flick.
    @State private var geometry = Geometry()
    /// The one geometric fact the body needs: where the action bar hangs.
    /// Refreshed only when a settled selection's bottom edge moves.
    @State private var barAnchorY: CGFloat?
    /// The mouse is up: only then do the actions appear — a bar following the
    /// cursor mid-drag is in the way of the very lines being picked.
    @State private var selectionSettled = false
    /// The action bar is draggable: it must never be the thing hiding the
    /// code being discussed.
    @State private var barOffset: CGSize = .zero
    @State private var barOffsetAtDragStart: CGSize = .zero
    /// Threads and drafts indexed by the line they hang under — rebuilt when
    /// the comments change, looked up per row. Filtering the whole comment
    /// array per row per pass was O(rows × comments) on every scroll.
    @State private var threadIndex: [CommentAnchor: [CommentThread]] = [:]
    @State private var fileThreadIndex: [String: [CommentThread]] = [:]
    @State private var draftIndex: [CommentAnchor: [DraftComment]] = [:]
    /// Scrolls the pane while a selection drag holds the cursor near an edge
    /// — a reference too: its clock must not re-run the body.
    @State private var autoScroller = AutoScroller()

    private final class Geometry {
        var rowSpans: [DiffSelection.RowID: ClosedRange<CGFloat>] = [:]
        var diffSize: CGSize = .zero
    }

    /// Drag-selection autoscroll. A DragGesture only reports MOVES: with the
    /// cursor held still at an edge, nothing would scroll and the selection
    /// would stop at the last visible line. A clock does both instead —
    /// scrolls the enclosing NSScrollView, then maps the cursor back into the
    /// diff's space to extend the selection.
    @MainActor
    final class AutoScroller {
        weak var probe: NSView?
        private var timer: Timer?
        /// The diff's y minus the document's top-down y, both of the cursor at
        /// the last drag event: turns a document position into a diff one.
        private var offset: CGFloat = 0
        /// How deep into the pane an edge reaches — the top one covers the
        /// pinned file header.
        private let topBand: CGFloat = 48
        private let bottomBand: CGFloat = 32

        private var scrollView: NSScrollView? { probe?.enclosingScrollView }

        func track(diffY: CGFloat) {
            if let y = cursorY(clamped: false) { offset = diffY - y }
        }

        func start(extend: @escaping (CGFloat) -> Void) {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                // Scheduled on the main run loop: the tick runs on the main thread.
                MainActor.assumeIsolated {
                    guard let self, self.scrollStep(), let y = self.cursorY(clamped: true) else { return }
                    extend(y + self.offset)
                }
            }
            // .common: the tick must keep firing while the mouse is held down.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }

        /// The cursor in the document, measured from its top. Clamped, it stays
        /// inside the visible part: a cursor parked past the edge then still
        /// lands on the row at that edge.
        private func cursorY(clamped: Bool) -> CGFloat? {
            guard let scrollView, let document = scrollView.documentView,
                  let window = scrollView.window else { return nil }
            var point = document.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if clamped {
                let visible = document.visibleRect
                point.y = min(max(point.y, visible.minY + 1), visible.maxY - 1)
            }
            return document.isFlipped ? point.y : document.bounds.height - point.y
        }

        /// Scrolls one tick toward the edge the cursor is near, faster the
        /// deeper it goes. false when it is clear of both edges, or the pane
        /// is already at that end.
        private func scrollStep() -> Bool {
            guard let scrollView, let window = scrollView.window else { return false }
            let clip = scrollView.contentView
            let point = clip.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let bounds = clip.bounds
            let fromTop = clip.isFlipped ? point.y - bounds.minY : bounds.maxY - point.y
            let fromBottom = bounds.height - fromTop
            let down: CGFloat
            if fromTop < topBand {
                down = -min(topBand - fromTop, 160) / 4
            } else if fromBottom < bottomBand {
                down = min(bottomBand - fromBottom, 160) / 4
            } else {
                return false
            }
            var origin = bounds.origin
            origin.y += clip.isFlipped ? down : -down
            let target = clip.constrainBoundsRect(NSRect(origin: origin, size: bounds.size)).origin
            guard target != bounds.origin else { return false }
            clip.scroll(to: target)
            scrollView.reflectScrolledClipView(clip)
            return true
        }
    }

    /// Hands the AutoScroller a view inside the scroll view's document — the
    /// way to reach the NSScrollView behind SwiftUI's ScrollView.
    private struct ScrollViewProbe: NSViewRepresentable {
        let scroller: AutoScroller

        func makeNSView(context: Context) -> NSView {
            let view = Probe()
            scroller.probe = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            scroller.probe = view
        }

        private final class Probe: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }
    }

    /// Where a comment hangs: a file, a side, the LAST line of its range.
    struct CommentAnchor: Hashable {
        let path: String
        let isLeft: Bool
        let line: Int
    }

    var body: some View {
        // Lazy: a large PR materializes thousands of rows — only what is
        // visible gets built. Each file is a section whose header PINS to the
        // top while its code scrolls under it: the Viewed box stays one click
        // away until the file has left the screen.
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            ForEach(Array(files.enumerated()), id: \.element.id) { fileIndex, file in
                Section {
                    fileBody(file, fileIndex: fileIndex)
                } header: {
                    fileHeader(file, fileIndex: fileIndex)
                }
            }
        }
        // ONE space for the whole diff: row positions and the drag's position
        // are then measured against the same origin, whatever file they are in.
        .coordinateSpace(name: Self.diffSpace)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: DiffSizeKey.self, value: geometry.size)
        })
        // Zero-sized and click-through: only there to find the scroll view.
        .background(ScrollViewProbe(scroller: autoScroller).frame(width: 0, height: 0))
        .onPreferenceChange(DiffSizeKey.self) { geometry.diffSize = $0 }
        .onPreferenceChange(DiffRowSpansKey.self) { spans in
            guard !spans.isEmpty else { return }
            geometry.rowSpans = spans
            refreshBarAnchor()
        }
        .onChange(of: comments, initial: true) { _, comments in reindexThreads(comments) }
        .onChange(of: drafts, initial: true) { _, drafts in reindexDrafts(drafts) }
        .onChange(of: selectionSettled) { refreshBarAnchor() }
        .gesture(selectionDrag)
        .overlay(alignment: .topLeading) {
            // Anchored right under the SELECTION — an overlay at the content's
            // bottom floated next to the last file, screens away from the
            // lines being acted on. snippet, not just "a range exists": a
            // selection covering only collapsed files has nothing to act on.
            if selectionSettled, snippet != nil, let anchorY = barAnchorY {
                quickActionBar
                    .padding(.leading, DefaultTheme.space(44))
                    .offset(x: barOffset.width, y: anchorY + 8 + barOffset.height)
                    .transition(.opacity)
            }
        }
        .animation(.hover, value: selectionSettled)
        .onExitCommand { clearSelection() }
        .onDisappear { autoScroller.stop() }
        // A viewed file starts folded, the way GitHub folds it. Only ever
        // ADDS to the fold: a reviewer who re-opened a viewed file keeps it open.
        .onChange(of: viewed, initial: true) { _, viewed in
            collapsed.formUnion(viewed)
        }
    }

    /// One drag for the entire diff — dragging past a file's last line simply
    /// continues into the next file's rows.
    private var selectionDrag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.diffSpace))
            .onChanged { value in
                autoScroller.track(diffY: value.location.y)
                // Outside every row (a file header, a comment thread, the gap
                // between cards): keep what we have rather than inventing a
                // nearest row — that guesswork is what selected stray lines.
                guard let current = rowAt(value.location.y) else { return }
                selectionSettled = false
                if !dragging {
                    dragging = true
                    let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
                    // Shift keeps the previous anchor: extend, don't restart.
                    if !shift || anchor == nil {
                        anchor = rowAt(value.startLocation.y) ?? current
                    }
                }
                head = current
                // Past the visible lines, the pane follows: the selection
                // keeps growing under a cursor held at (or beyond) an edge.
                autoScroller.start { y in
                    if let row = rowAt(y) { head = row }
                }
            }
            .onEnded { _ in
                autoScroller.stop()
                dragging = false
                if selection != nil { selectionSettled = true }
                refreshBarAnchor()
            }
    }

    fileprivate static let diffSpace = "loom.diff"

    /// The bar's anchor is state; the spans it derives from are not. Written
    /// on change only, and only while a settled selection shows the bar.
    private func refreshBarAnchor() {
        let anchor = selectionSettled ? selectionBottomY : nil
        if barAnchorY != anchor { barAnchorY = anchor }
    }

    private func reindexThreads(_ comments: [GitHubService.ReviewComment]) {
        var byAnchor: [CommentAnchor: [CommentThread]] = [:]
        var byFile: [String: [CommentThread]] = [:]
        for root in comments where root.replyToID == nil {
            let thread = CommentThread(root: root, replies: comments.filter { $0.replyToID == root.id })
            if root.isFileLevel {
                byFile[root.path, default: []].append(thread)
            } else {
                // A multi-line comment hangs under its LAST line, like GitHub.
                byAnchor[CommentAnchor(path: root.path, isLeft: root.side == "LEFT", line: root.line),
                         default: []].append(thread)
            }
        }
        threadIndex = byAnchor
        fileThreadIndex = byFile
    }

    private func reindexDrafts(_ drafts: [DraftComment]) {
        var byAnchor: [CommentAnchor: [DraftComment]] = [:]
        for draft in drafts {
            byAnchor[CommentAnchor(path: draft.path, isLeft: draft.side == "LEFT", line: draft.lastLine),
                     default: []].append(draft)
        }
        draftIndex = byAnchor
    }

    /// The selection's ordered ends, once both exist.
    private var selection: (from: DiffSelection.RowID, to: DiffSelection.RowID)? {
        guard let anchor, let head else { return nil }
        return (min(anchor, head), max(anchor, head))
    }

    /// Selects every row of a file — the header button's action. Expands a
    /// collapsed file first: an invisible selection helps nobody.
    private func selectFile(_ index: Int, entry: DiffFileRows) {
        collapsed.remove(entry.file.path)
        guard let lastHunk = entry.hunkRows.indices.last,
              let lastRow = entry.hunkRows[lastHunk].indices.last else { return }
        anchor = DiffSelection.RowID(file: index, hunk: 0, row: 0)
        head = DiffSelection.RowID(file: index, hunk: lastHunk, row: lastRow)
        composer = .none
        draft = ""
        selectionSettled = true
        refreshBarAnchor()
    }

    private func clearSelection() {
        anchor = nil
        head = nil
        dragging = false
        composer = .none
        draft = ""
        selectionSettled = false
        refreshBarAnchor()
    }

    private func isSelected(_ id: DiffSelection.RowID) -> Bool {
        guard let selection else { return false }
        return id >= selection.from && id <= selection.to
    }

    /// The row under a y position in the diff's own space — nil when the
    /// cursor is between rows rather than on one.
    private func rowAt(_ y: CGFloat) -> DiffSelection.RowID? {
        geometry.rowSpans.first { $0.value.contains(y) }?.key
    }

    /// Bottom edge of the lowest visible selected row — where the action bar
    /// belongs. Selected rows are on screen (the user just dragged them).
    private var selectionBottomY: CGFloat? {
        guard let selection else { return nil }
        return geometry.rowSpans
            .filter { $0.key >= selection.from && $0.key <= selection.to }
            .map(\.value.upperBound)
            .max()
    }

    /// The selected rows as a snippet — grouping, clamping and markers all
    /// live in the tested model.
    private var snippet: DiffSnippet? {
        guard let selection else { return nil }
        let spans = DiffSelection.spans(in: files, from: selection.from, to: selection.to,
                                        skipping: collapsed)
        return spans.isEmpty ? nil : DiffSnippet(spans: spans)
    }

    /// What the composer field is currently writing.
    enum Composer: Equatable { case none, ask, comment, suggestion, fileComment }

    /// Floating bar over the diff: what is selected + what to do with it.
    /// Nothing leaves this bar without an explicit click.
    private var quickActionBar: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            if let snippet {
                HStack(spacing: DefaultTheme.space(10)) {
                    // The grip: the bar must be movable off the very lines
                    // being discussed.
                    AppIcon("line.3.horizontal", size: 12)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .help("Drag to move")
                    Text(snippet.label)
                        .themeFont(size: 11, design: .monospaced)
                        .foregroundStyle(DefaultTheme.secondaryText)
                        .lineLimit(1)
                    Text("\(snippet.lineCount) lines")
                        .themeFont(size: 10)
                        .foregroundStyle(DefaultTheme.mutedText)
                    Spacer(minLength: 8)
                    if barOffset != .zero {
                        HoverIconButton(systemImage: "arrow.counterclockwise",
                                        help: "Snap back to the bottom") {
                            withAnimation(.hover) { barOffset = .zero }
                            barOffsetAtDragStart = .zero
                        }
                    }
                    HoverIconButton(systemImage: "xmark", help: "Clear selection (esc)") {
                        clearSelection()
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture()
                    .onChanged { value in
                        barOffset = clampedOffset(CGSize(
                            width: barOffsetAtDragStart.width + value.translation.width,
                            height: barOffsetAtDragStart.height + value.translation.height))
                    }
                    .onEnded { _ in barOffsetAtDragStart = barOffset })
                if composer == .none {
                    HStack(spacing: DefaultTheme.space(8)) {
                        // Explain stays the first action even while the
                        // drawer shows the session: that is when its answer
                        // is in view. ⌘E, without leaving the keyboard.
                        if onExplain != nil {
                            AccentButton("Explain these lines", systemImage: "sparkles") {
                                onExplain?(snippet)
                                clearSelection()
                            }
                            .keyboardShortcut("e", modifiers: .command)
                            .help("Ask claude to explain the selection (⌘E)")
                        }
                        if onAddToSession != nil {
                            GhostButton("Add to session", systemImage: "text.insert") {
                                onAddToSession?(snippet)
                                clearSelection()
                            }
                            .help("Type the lines into the session's input, to add your own question")
                        }
                        if onAsk != nil {
                            GhostButton("Ask claude…", systemImage: "bubble.left") {
                                composer = .ask
                            }
                        }
                        // GitHub anchors a comment to ONE range: a selection
                        // spanning files can go to claude, not to a review.
                        if onComment != nil, snippet.isAnchorable {
                            GhostButton("Comment", systemImage: "text.bubble") {
                                composer = .comment
                            }
                            GhostButton("Suggest", systemImage: "plus.forwardslash.minus") {
                                // A suggestion EDITS these lines: start from them.
                                draft = strippedCode(snippet)
                                composer = .suggestion
                            }
                        } else if onFileComment != nil, snippet.isSingleFile {
                            // Several hunks of one file: GitHub still takes a
                            // comment on the file itself.
                            GhostButton("Comment on file", systemImage: "text.bubble") {
                                composer = .fileComment
                            }
                        }
                        GhostButton("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(snippet.code, forType: .string)
                            clearSelection()
                        }
                    }
                    // The usual questions, one click each: no typing to
                    // ask why, what breaks, or how to test.
                    if onAsk != nil {
                        AskPresetChips(presets: AskPreset.lines) { preset in
                            onAsk?(snippet, preset.prompt)
                            clearSelection()
                        }
                    }
                } else {
                    composerField(snippet)
                }
            }
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, DefaultTheme.space(12)).padding(.vertical, DefaultTheme.space(8))
        .contentShape(Rectangle())
        // The bar floats OVER the rows: without this absorber, a click on its
        // padding would fall through and reselect the line underneath.
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in }.onEnded { _ in })
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
            .stroke(DefaultTheme.accent.opacity(0.5), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 14, y: 4)
    }

    /// The composer: one field, three destinations. Return submits, esc cancels.
    @ViewBuilder
    private func composerField(_ snippet: DiffSnippet) -> some View {
        let placeholder = switch composer {
        case .ask: "Ask claude about these lines…"
        case .comment: "Leave a review comment on these lines…"
        case .suggestion: "Your suggested replacement for these lines…"
        case .fileComment: "Leave a review comment on \(snippet.file)…"
        case .none: ""
        }
        VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .themeFont(size: 12,
                           design: composer == .suggestion ? .monospaced : .default)
                .lineLimit(composer == .suggestion ? 3...10 : 1...5)
                .padding(DefaultTheme.space(8))
                .background(DefaultTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                .onSubmit { submitComposer(snippet) }
            HStack(spacing: DefaultTheme.space(8)) {
                if composer == .suggestion {
                    Text("A GitHub suggestion — one click to apply.")
                        .themeFont(size: 10)
                        .foregroundStyle(DefaultTheme.mutedText)
                }
                Spacer()
                GhostButton("Cancel") { composer = .none; draft = "" }
                if canDraft {
                    // The review is the default destination: a comment
                    // posted alone lands in the author's inbox on its own,
                    // before the verdict it belongs to.
                    GhostButton("Post now") { submitComposer(snippet) }
                    AccentButton("Add to review", systemImage: "tray.and.arrow.down") {
                        draftComposer(snippet)
                    }
                } else {
                    AccentButton(composer == .ask ? "Send" : "Post") { submitComposer(snippet) }
                }
            }
        }
    }

    /// Line comments and suggestions can wait for the verdict; a question to
    /// claude or a file-level comment cannot.
    private var canDraft: Bool {
        onDraftComment != nil && (composer == .comment || composer == .suggestion)
    }

    private func draftComposer(_ snippet: DiffSnippet) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onDraftComment?(snippet, composer == .suggestion ? draft : text, composer == .suggestion)
        clearSelection()
    }

    private func submitComposer(_ snippet: DiffSnippet) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        switch composer {
        case .ask: onAsk?(snippet, text)
        case .comment: onComment?(snippet, text, false)
        case .suggestion: onComment?(snippet, draft, true)
        case .fileComment: onFileComment?(snippet.file, text)
        case .none: break
        }
        clearSelection()
    }

    /// The selected lines without diff markers — what a suggestion edits
    /// (deletions dropped: they are gone in the new version).
    private func strippedCode(_ snippet: DiffSnippet) -> String {
        snippet.code
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("- ") }
            .map { $0.hasPrefix("+ ") || $0.hasPrefix("  ") ? String($0.dropFirst(2)) : String($0) }
            .joined(separator: "\n")
    }

    /// A file card's top: rounded on top, and all round once folded. Opaque —
    /// pinned, the code scrolls underneath it.
    private func fileHeader(_ entry: DiffFileRows, fileIndex: Int) -> some View {
        let file = entry.file
        let top = DefaultTheme.radius(9)
        let radius: CGFloat = collapsed.contains(file.path) ? top : 0
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                           bottomTrailingRadius: radius, topTrailingRadius: top)
        return HStack(spacing: DefaultTheme.space(8)) {
            // The fold lives on the leading group (chevron, path, and the
            // empty run up to the controls), not on the whole header: the
            // checkbox and buttons on the right keep their own clicks.
            HStack(spacing: DefaultTheme.space(8)) {
                Image(systemName: collapsed.contains(file.path) ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(DefaultTheme.secondaryText)
                Text(file.path)
                    .themeFont(size: 12, weight: .semibold, design: .monospaced)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(1)
                if changedSinceViewed.contains(file.path) {
                    Text("changed since viewed")
                        .themeFont(size: 9, weight: .semibold)
                        .foregroundStyle(DefaultTheme.badgeColor(for: .needsInput))
                        .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(2))
                        .background(DefaultTheme.badgeColor(for: .needsInput).opacity(0.15),
                                    in: Capsule())
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if collapsed.contains(file.path) {
                    collapsed.remove(file.path)
                } else {
                    collapsed.insert(file.path)
                }
            }
            // The file-wide entry point to the same actions as a line
            // selection: select every row, the action bar takes over.
            HoverIconButton(systemImage: "selection.pin.in.out",
                            help: "Select the whole file") {
                selectFile(fileIndex, entry: entry)
            }
            Text("+\(file.additions)")
                .themeFont(size: 11, weight: .semibold, design: .monospaced)
                .foregroundStyle(DefaultTheme.groupHeader)
            Text("−\(file.deletions)")
                .themeFont(size: 11, weight: .semibold, design: .monospaced)
                .foregroundStyle(DefaultTheme.danger)
            if onToggleViewed != nil {
                // GitHub's own checkbox: shared with the web, and what the
                // "n / m viewed" recap counts. Its click stays its own —
                // the header's tap (fold) must not fire with it.
                Toggle("Viewed", isOn: Binding(
                    get: { viewed.contains(file.path) },
                    set: { on in
                        if on { collapsed.insert(file.path) } else { collapsed.remove(file.path) }
                        onToggleViewed?(file.path, on)
                    }))
                .toggleStyle(.checkbox)
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.secondaryText)
                .help(viewed.contains(file.path) ? "Viewed — uncheck to reopen"
                      : "Mark as viewed (folds the file)")
            }
        }
        .padding(.horizontal, DefaultTheme.space(12)).padding(.vertical, DefaultTheme.space(9))
        .background(DefaultTheme.surfaceRaised, in: shape)
        .overlay(shape.stroke(DefaultTheme.cardBorder, lineWidth: 1))
        // Pinned, the header floats over rows: a drag starting on it must not
        // reach the diff's selection drag, which would pick the lines beneath.
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0))
    }

    /// The rest of the card, rounded at the bottom, then the gap to the next
    /// file — inside the section, so a pinned header lets go only once its
    /// file has scrolled away entirely.
    private func fileBody(_ entry: DiffFileRows, fileIndex: Int) -> some View {
        let file = entry.file
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: DefaultTheme.radius(9),
                                           bottomTrailingRadius: DefaultTheme.radius(9))
        return VStack(alignment: .leading, spacing: 0) {
            if !collapsed.contains(file.path) {
                VStack(alignment: .leading, spacing: 0) {
                    // Comments on the file itself (no line anchor) sit right
                    // under the header, before the code.
                    ForEach(fileThreadIndex[file.path] ?? [], id: \.root.id) { thread in
                        CommentThreadView(thread: thread, onReply: onReply)
                    }
                    ForEach(Array(file.hunks.enumerated()), id: \.offset) { hunkIndex, hunk in
                        hunkView(hunk, rows: entry.hunkRows[hunkIndex],
                                 file: file.path, fileIndex: fileIndex, hunkIndex: hunkIndex)
                    }
                }
                .background(DefaultTheme.contentBackground)
                .clipShape(shape)
                .overlay(shape.stroke(DefaultTheme.cardBorder, lineWidth: 1))
            }
            Color.clear.frame(height: 10)
        }
    }

    private func hunkView(_ hunk: DiffParser.Hunk, rows: [DiffParser.SplitRow],
                          file: String, fileIndex: Int, hunkIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(hunk.header)
                .themeFont(size: 10, design: .monospaced)
                .foregroundStyle(DefaultTheme.branch)
                .padding(.horizontal, DefaultTheme.space(12)).padding(.vertical, DefaultTheme.space(5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DefaultTheme.surface)
            // Two EQUAL columns filling the available width — a nested
            // horizontal ScrollView proposed infinite widths and the rows
            // rendered blank; long lines truncate with a tail, like GitHub's
            // collapsed view.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    let id = DiffSelection.RowID(file: fileIndex, hunk: hunkIndex, row: rowIndex)
                    // A VALUE view: SwiftUI compares it and skips the row when
                    // nothing it shows changed — the colours are looked up here
                    // (a dictionary read) so the row itself needs no closure.
                    DiffRowView(id: id, row: row, unified: unified, isSelected: isSelected(id),
                                leftCode: highlights.line(path: file, isOld: true, number: row.left?.oldNumber),
                                rightCode: highlights.line(path: file, isOld: false, number: row.right?.newNumber))
                        .equatable()
                    // GitHub-style: the threads anchored to this line sit
                    // right under it, inside the diff.
                    ForEach(threads(file: file, row: row), id: \.root.id) { thread in
                        CommentThreadView(thread: thread, onReply: onReply)
                    }
                    // Then what the reviewer drafted here, still unsent.
                    ForEach(draftComments(file: file, row: row)) { comment in
                        DraftCommentView(comment: comment, onRemove: onRemoveDraft)
                    }
                }
            }
        }
    }

    /// The drafts hanging under a diff row — matched like the threads, on
    /// the last line of their range, on their side.
    private func draftComments(file: String, row: DiffParser.SplitRow) -> [DraftComment] {
        guard !draftIndex.isEmpty else { return [] }
        var result: [DraftComment] = []
        if let number = row.left?.oldNumber,
           let left = draftIndex[CommentAnchor(path: file, isLeft: true, line: number)] {
            result += left
        }
        if let number = row.right?.newNumber,
           let right = draftIndex[CommentAnchor(path: file, isLeft: false, line: number)] {
            result += right
        }
        return result
    }

    /// The comment threads anchored to a diff row: matched on the new-side
    /// line for additions/context, the old side for deletions.
    private func threads(file: String, row: DiffParser.SplitRow) -> [CommentThread] {
        guard !threadIndex.isEmpty else { return [] }
        var result: [CommentThread] = []
        if let number = row.left?.oldNumber,
           let left = threadIndex[CommentAnchor(path: file, isLeft: true, line: number)] {
            result += left
        }
        if let number = row.right?.newNumber,
           let right = threadIndex[CommentAnchor(path: file, isLeft: false, line: number)] {
            result += right
        }
        return result
    }

    /// Keeps the bar inside the diff, whichever selection it hangs under.
    private func clampedOffset(_ offset: CGSize) -> CGSize {
        let diffSize = geometry.diffSize
        guard diffSize.width > 0, diffSize.height > 0 else { return offset }
        let anchor = selectionBottomY ?? 0
        let horizontal = max(diffSize.width - 660, 0)
        return CGSize(width: min(max(offset.width, -20), horizontal),
                      height: min(max(offset.height, -anchor), diffSize.height - anchor - 80))
    }

    private struct DiffSizeKey: PreferenceKey {
        static let defaultValue: CGSize = .zero
        static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
            let next = nextValue()
            if next != .zero { value = next }
        }
    }

    struct DiffRowSpansKey: PreferenceKey {
        static let defaultValue: [DiffSelection.RowID: ClosedRange<CGFloat>] = [:]
        static func reduce(value: inout [DiffSelection.RowID: ClosedRange<CGFloat>],
                           nextValue: () -> [DiffSelection.RowID: ClosedRange<CGFloat>]) {
            value.merge(nextValue()) { _, new in new }
        }
    }

    struct CommentThread {
        let root: GitHubService.ReviewComment
        let replies: [GitHubService.ReviewComment]
    }

}

/// One diff row — a VALUE SwiftUI compares (`.equatable()`): its body, two
/// gutters and two attributed texts, runs again only when the row, its
/// selection or its colours changed. The rows of a large PR used to re-run
/// on every pass of the diff: every scroll, every keystroke in the summary,
/// every drag sample of the drawer (audit 2026-09-22, hot path 4).
struct DiffRowView: View, Equatable {
    let id: DiffSelection.RowID
    let row: DiffParser.SplitRow
    let unified: Bool
    let isSelected: Bool
    /// Syntax colours for each side, looked up by the parent; nil paints plain.
    let leftCode: AttributedString?
    let rightCode: AttributedString?

    var body: some View {
        Group {
            if unified {
                // Full width: the deletion (when any) stacked over the
                // addition/context line, both with dual gutters.
                VStack(alignment: .leading, spacing: 0) {
                    if let left = row.left, left.kind == .deletion {
                        unifiedLine(left, coloured: leftCode)
                    }
                    if let right = row.right {
                        unifiedLine(right, coloured: rightCode)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    side(row.left, isOld: true, coloured: leftCode)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    Rectangle()
                        .fill(DefaultTheme.cardBorder)
                        .frame(width: 1)
                    side(row.right, isOld: false, coloured: rightCode)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(Rectangle().fill(DefaultTheme.accent.opacity(isSelected ? 0.10 : 0)))
        .background {
            // Every row publishes its y span in the DIFF's space, under its
            // global id — comment threads sit between rows, so positions are
            // looked up, never computed.
            GeometryReader { geometry in
                let frame = geometry.frame(in: .named(SplitDiffView.diffSpace))
                Color.clear.preference(key: SplitDiffView.DiffRowSpansKey.self,
                                       value: [id: frame.minY...frame.maxY])
            }
        }
    }

    /// One half of a row: number gutter + text, tinted by kind. An absent
    /// side (unpaired add/delete) renders as a dimmed void, like GitHub.
    /// Long lines wrap instead of scrolling: the code column starts after the
    /// gutter, so continuations already hang under the code, not the number.
    @ViewBuilder
    private func side(_ line: DiffParser.Line?, isOld: Bool, coloured: AttributedString?) -> some View {
        let background: Color = switch line?.kind {
        case .addition: DefaultTheme.groupHeader.opacity(0.12)
        case .deletion: DefaultTheme.danger.opacity(0.12)
        case .context, nil: .clear
        }
        HStack(alignment: .top, spacing: DefaultTheme.space(8)) {
            Text(line.flatMap { isOld ? $0.oldNumber : $0.newNumber }.map(String.init) ?? "")
                .themeFont(size: 10, design: .monospaced)
                .foregroundStyle(DefaultTheme.mutedText)
                .frame(width: 34, alignment: .trailing)
            Text(line.map { Self.code($0, coloured: coloured) } ?? AttributedString())
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(line?.kind == .context || line == nil
                                 ? DefaultTheme.primaryText.opacity(0.75)
                                 : DefaultTheme.primaryText)
                // No .textSelection here: it captured the mouse and broke the
                // press-and-drag line selection (Copy lives in the action bar).
                .lineLimit(nil)
        }
        .padding(.horizontal, DefaultTheme.space(8)).padding(.vertical, DefaultTheme.space(1.5))
        // maxHeight so the tint fills the row: a wrapped line on one side
        // makes the pair taller than the other side's single line.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(line == nil ? DefaultTheme.surface.opacity(0.4) : background)
    }

    /// One full-width unified line: old + new number gutters, then the text.
    @ViewBuilder
    private func unifiedLine(_ line: DiffParser.Line, coloured: AttributedString?) -> some View {
        let background: Color = switch line.kind {
        case .addition: DefaultTheme.groupHeader.opacity(0.12)
        case .deletion: DefaultTheme.danger.opacity(0.12)
        case .context: .clear
        }
        HStack(alignment: .top, spacing: DefaultTheme.space(8)) {
            Text(line.oldNumber.map(String.init) ?? "")
                .themeFont(size: 10, design: .monospaced)
                .foregroundStyle(DefaultTheme.mutedText)
                .frame(width: 34, alignment: .trailing)
            Text(line.newNumber.map(String.init) ?? "")
                .themeFont(size: 10, design: .monospaced)
                .foregroundStyle(DefaultTheme.mutedText)
                .frame(width: 34, alignment: .trailing)
            Text(Self.code(line, coloured: coloured))
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(line.kind == .context
                                 ? DefaultTheme.primaryText.opacity(0.75)
                                 : DefaultTheme.primaryText)
                .lineLimit(nil)
        }
        .padding(.horizontal, DefaultTheme.space(8)).padding(.vertical, DefaultTheme.space(1.5))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(background)
    }

    private static func marker(_ line: DiffParser.Line) -> String {
        switch line.kind {
        case .addition: "+ "
        case .deletion: "− "
        case .context: "  "
        }
    }

    /// The marker, then the line — coloured by language when the highlights
    /// have arrived, plain (and identical in shape) until then.
    private static func code(_ line: DiffParser.Line, coloured: AttributedString?) -> AttributedString {
        var result = AttributedString(marker(line))
        if let coloured {
            result.append(coloured)
        } else {
            result.append(AttributedString(line.text))
        }
        return result
    }
}

/// A comment drafted for the review, shown where it will land once sent —
/// amber, "pending", and a way to take it back.
private struct DraftCommentView: View {
    let comment: DraftComment
    let onRemove: ((UUID) -> Void)?

    private var pending: Color { DefaultTheme.badgeColor(for: .needsInput) }

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(5)) {
            HStack(spacing: DefaultTheme.space(6)) {
                AppIcon("tray.and.arrow.down", size: 12)
                    .foregroundStyle(pending)
                Text("pending")
                    .themeFont(size: 9, weight: .semibold)
                    .foregroundStyle(pending)
                    .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(1))
                    .background(pending.opacity(0.15), in: Capsule())
                if comment.firstLine < comment.lastLine {
                    Text("L\(comment.firstLine)–L\(comment.lastLine)")
                        .themeFont(size: 9, design: .monospaced)
                        .foregroundStyle(DefaultTheme.mutedText)
                }
                Text("leaves with your verdict")
                    .themeFont(size: 10)
                    .foregroundStyle(DefaultTheme.mutedText)
                Spacer()
                if let onRemove {
                    HoverIconButton(systemImage: "trash", help: "Remove from the review") {
                        onRemove(comment.id)
                    }
                }
            }
            MarkdownBlockView(comment.body)
                .textSelection(.enabled)
        }
        .padding(DefaultTheme.space(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DefaultTheme.surface)
        .overlay(alignment: .leading) {
            Rectangle().fill(pending.opacity(0.8)).frame(width: 3)
        }
    }
}

/// A review thread, shown inside the diff under the line it talks about —
/// root comment, its replies, and an inline reply field.
private struct CommentThreadView: View {
    let thread: SplitDiffView.CommentThread
    let onReply: ((Int, String) -> Void)?
    @State private var replying = false
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            comment(thread.root)
            ForEach(thread.replies) { reply in
                comment(reply)
                    .padding(.leading, DefaultTheme.space(18))
            }
            if let onReply {
                if replying {
                    VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
                        TextField("Reply…", text: $draft, axis: .vertical)
                            .textFieldStyle(.plain)
                            .themeFont(size: 12)
                            .lineLimit(1...5)
                            .padding(DefaultTheme.space(8))
                            .background(DefaultTheme.surfaceRaised,
                                        in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                        HStack(spacing: DefaultTheme.space(8)) {
                            Spacer()
                            GhostButton("Cancel") { replying = false; draft = "" }
                            AccentButton("Reply") {
                                let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !text.isEmpty else { return }
                                onReply(thread.root.id, text)
                                replying = false
                                draft = ""
                            }
                        }
                    }
                } else {
                    GhostButton("Reply", systemImage: "arrowshape.turn.up.left") {
                        replying = true
                    }
                }
            }
        }
        .padding(DefaultTheme.space(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DefaultTheme.surface)
        .overlay(alignment: .leading) {
            Rectangle().fill(DefaultTheme.accent.opacity(0.7)).frame(width: 3)
        }
    }

    private func comment(_ item: GitHubService.ReviewComment) -> some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(5)) {
            HStack(spacing: DefaultTheme.space(6)) {
                AsyncImage(url: URL(string: "https://github.com/\(item.author).png?size=48")) {
                    image in image.resizable()
                } placeholder: {
                    Circle().fill(DefaultTheme.surfaceRaised)
                }
                .frame(width: 16, height: 16)
                .clipShape(Circle())
                Text("@" + item.author)
                    .themeFont(size: 11, weight: .semibold, design: .monospaced)
                    .foregroundStyle(DefaultTheme.branch)
                if let start = item.startLine, start < item.line {
                    Text("L\(start)–L\(item.line)")
                        .themeFont(size: 9, design: .monospaced)
                        .foregroundStyle(DefaultTheme.mutedText)
                }
                if item.isOutdated {
                    Text("outdated")
                        .themeFont(size: 9, weight: .semibold)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(1))
                        .background(DefaultTheme.surfaceRaised, in: Capsule())
                }
                Spacer()
            }
            MarkdownBlockView(item.body)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
