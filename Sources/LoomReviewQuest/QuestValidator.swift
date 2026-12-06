import Foundation
import LoomGit

// Checks a quest against the diff it was written on, and builds what the
// tab plays (ADR-0027). A port of `quest.py build`'s checks — same errors,
// same warnings, worded in English for the session that reads them — plus
// Loom's own bounds. An error makes the quest unplayable; the session gets
// the list and fixes it.

public struct QuestReport: Equatable, Codable, Sendable {
    public var errors: [String] = []
    public var warnings: [String] = []
    public var isValid: Bool { errors.isEmpty }

    public init(errors: [String] = [], warnings: [String] = []) {
        self.errors = errors
        self.warnings = warnings
    }

    /// What the session reads back: every error, then every warning.
    public var summary: String {
        var lines: [String] = []
        if errors.isEmpty {
            lines.append("Quest accepted.")
        } else {
            lines.append("\(errors.count) error(s): the quest is not playable until they are fixed.")
            lines += errors.map { "ERROR: \($0)" }
        }
        lines += warnings.map { "warning: \($0)" }
        return lines.joined(separator: "\n")
    }
}

public enum QuestValidator {

    public static let maxRounds = 12
    public static let maxLinesPerRound = 100
    public static let warnLinesPerRound = 80
    public static let maxTitleLength = 120
    public static let maxTextLength = 2000
    public static let maxHintLength = 400
    /// Changed lines past which a quest should come in levels.
    public static let levelThreshold = 400

    /// Reads a file of the head version: the extracts' source. nil when the
    /// file does not exist there.
    public typealias SourceReader = (String) -> String?

    /// Validates `quest` against `diff` (unified, `git diff -M -U10
    /// base...head`). `headSHA`: the commit the diff ends at, when known —
    /// the quest must name it. Returns the report, and the playable quest
    /// when there is no error.
    public static func validate(_ quest: Quest, diff: String, headSHA: String? = nil,
                                source: @escaping SourceReader) -> (QuestReport, PlayableQuest?) {
        var checker = Checker(files: QuestDiff.parse(diff), source: source)
        let playable = checker.run(quest, headSHA: headSHA)
        return (checker.report, checker.report.isValid ? playable : nil)
    }

    /// Validates the JSON of a quest: a shape error is reported like the others.
    public static func validate(json: Data, diff: String, headSHA: String? = nil,
                                source: @escaping SourceReader) -> (QuestReport, Quest?, PlayableQuest?) {
        let quest: Quest
        do {
            quest = try Quest.decode(json)
        } catch let error as QuestDecodingError {
            return (QuestReport(errors: ["invalid quest JSON: \(error)"]), nil, nil)
        } catch {
            return (QuestReport(errors: ["invalid quest JSON: \(error.localizedDescription)"]), nil, nil)
        }
        let (report, playable) = validate(quest, diff: diff, headSHA: headSHA, source: source)
        return (report, quest, playable)
    }
}

// MARK: - The diff, as the quest numbers it

/// The diff's files and hunks, numbered as `quest.py inspect` numbers them:
/// hunks from 1 within their file.
public struct QuestDiff: Sendable {
    public struct Hunk: Sendable {
        public var header: String
        public var newStart: Int
        public var lines: [QuestCodeLine]
    }

    public struct File: Sendable {
        public var path: String
        public var hunks: [Hunk]
        public var isGenerated: Bool
        public var additions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .addition }.count } }
        public var deletions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .deletion }.count } }
    }

    public static func parse(_ text: String) -> [File] {
        // A trailing newline would read as one more context line.
        var body = text
        while body.hasSuffix("\n") { body.removeLast() }
        return DiffParser.parse(body).map { file in
            File(path: file.path,
                 hunks: file.hunks.map { hunk in
                     Hunk(header: hunk.header, newStart: newStart(of: hunk.header),
                          lines: hunk.lines.map { line in
                              let kind: QuestCodeLine.Kind
                              switch line.kind {
                              case .context: kind = .context
                              case .addition: kind = .addition
                              case .deletion: kind = .deletion
                              }
                              return QuestCodeLine(kind: kind, old: line.oldNumber, new: line.newNumber,
                                                   text: line.text)
                          })
                 },
                 isGenerated: isGenerated(file.path))
        }
    }

    /// `@@ -6,29 +6,33 @@` → 6.
    static func newStart(of header: String) -> Int {
        let parts = header.split(separator: " ")
        guard parts.count >= 3, parts[2].hasPrefix("+") else { return 1 }
        return Int(parts[2].dropFirst().split(separator: ",")[0]) ?? 1
    }

    static let generatedNames: Set<String> = [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "composer.lock", "npm-shrinkwrap.json",
        "gemfile.lock", "poetry.lock", "cargo.lock", "bun.lockb", "package.resolved",
    ]

    /// Lockfiles, builds and minified files: read quickly, never a round.
    public static func isGenerated(_ path: String) -> Bool {
        let low = path.lowercased()
        let name = low.split(separator: "/").last.map(String.init) ?? low
        if generatedNames.contains(name) { return true }
        let components = low.split(separator: "/").dropLast()
        if components.contains(where: { ["dist", "vendor", "node_modules", "coverage", ".next"].contains($0) }) {
            return true
        }
        return name.hasSuffix(".min.js") || name.hasSuffix(".min.css")
            || name.hasSuffix(".map") || name.hasSuffix(".snap")
    }
}

// MARK: - The checks

struct Checker {
    let files: [QuestDiff.File]
    let source: QuestValidator.SourceReader
    var report = QuestReport()
    /// Every line a link, an answer or a comment may name.
    var known = Set<QuestLineKey>()
    /// Lines of the diff shown somewhere: (file index, hunk index) → line indices.
    var shown: [Int: [Int: Set<Int>]] = [:]
    var extracts: [String: QuestCodeCard] = [:]
    var criterionIDs: [String] = []
    var analysis = Set<QuestLineKey>()

    init(files: [QuestDiff.File], source: @escaping QuestValidator.SourceReader) {
        self.files = files
        self.source = source
        for file in files {
            for hunk in file.hunks {
                for line in hunk.lines {
                    if let key = line.key(file: file.path) { known.insert(key) }
                    // A context line is on both sides: L names it too.
                    if line.kind == .context, let old = line.old {
                        known.insert(QuestLineKey(file: file.path, side: .left, number: old))
                    }
                }
            }
        }
    }

    mutating func error(_ message: String) { report.errors.append(message) }
    mutating func warn(_ message: String) { report.warnings.append(message) }

    func fileIndex(_ path: String?) -> Int? {
        guard let path else { return nil }
        return files.firstIndex { $0.path == path }
    }

    mutating func need(_ text: QuestText?, _ field: String, _ place: String) {
        if text?.isBlank ?? true { error("\(place): field \"\(field)\" is missing") }
    }

    mutating func bound(_ text: QuestText?, _ field: String, _ limit: Int, _ place: String) {
        let count = text?.value.count ?? 0
        if count > limit { error("\(place): \"\(field)\" is \(count) characters long (\(limit) at most)") }
    }

    // MARK: Markdown links

    static let linkPattern = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)\s]+)\)"#)
    static let codeSpanPattern = try! NSRegularExpression(pattern: "`[^`]*`")
    static let refPattern = try! NSRegularExpression(pattern: #"^#(.+):([LR]?)(\d+)$"#)

    /// Checks the links of a Markdown text: `https://…`, or `#path:12`,
    /// `#path:L12`, `#path:R12` naming a line of the diff or of an extract.
    mutating func checkLinks(_ text: QuestText?, _ place: String) -> String {
        guard let raw = text?.value, !raw.isEmpty else { return "" }
        var outsideCode = ""
        // Code fences and spans are code, not links.
        var inFence = false
        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); continue }
            if !inFence { outsideCode += String(line) + "\n" }
        }
        let ns = outsideCode as NSString
        let stripped = Self.codeSpanPattern.stringByReplacingMatches(
            in: outsideCode, range: NSRange(location: 0, length: ns.length), withTemplate: "``")
        let sn = stripped as NSString
        for match in Self.linkPattern.matches(in: stripped, range: NSRange(location: 0, length: sn.length)) {
            let href = sn.substring(with: match.range(at: 2))
            if href.hasPrefix("https://") || href.hasPrefix("http://") { continue }
            guard let key = Self.lineKey(href) else {
                error("\(place): link \"\(href)\" is invalid (expected https://… or #path:line, #path:L12, #path:R12)")
                continue
            }
            if !known.contains(key) {
                error("\(place): the link #\(key) names a line absent from the diff and the extracts")
            }
        }
        return raw
    }

    static func lineKey(_ href: String) -> QuestLineKey? {
        let ns = href as NSString
        guard let match = refPattern.firstMatch(in: href, range: NSRange(location: 0, length: ns.length)),
              let number = Int(ns.substring(with: match.range(at: 3))) else { return nil }
        let side: QuestSide = ns.substring(with: match.range(at: 2)) == "L" ? .left : .right
        return QuestLineKey(file: ns.substring(with: match.range(at: 1)), side: side, number: number)
    }

    // MARK: Cards

    static func slice(_ hunk: QuestDiff.Hunk, range: [Int]?) -> [Int] {
        guard let range, range.count == 2 else { return Array(hunk.lines.indices) }
        let (low, high) = (range[0], range[1])
        var keep: [Int] = []
        var next = hunk.newStart
        for (index, line) in hunk.lines.enumerated() {
            if let new = line.new {
                if low <= new && new <= high { keep.append(index) }
                next = new + 1
            } else if low <= next && next <= high + 1 {
                // A deleted line sits where the next line of the new version starts.
                keep.append(index)
            }
        }
        return keep
    }

    func card(file: QuestDiff.File, hunk number: Int, keep: [Int]) -> QuestCodeCard {
        let hunk = file.hunks[number - 1]
        return QuestCodeCard(
            id: "\(file.path)#\(number)#\(keep.first ?? 0)-\(keep.last ?? 0)",
            file: file.path, hunk: number, caption: hunk.header, isExtract: false,
            cutBefore: (keep.first ?? 0) > 0,
            cutAfter: (keep.last ?? 0) < hunk.lines.count - 1,
            lines: keep.map { hunk.lines[$0] })
    }

    mutating func resolveCards(_ show: [Quest.Show]?, _ place: String) -> [QuestCodeCard] {
        var cards: [QuestCodeCard] = []
        for item in show ?? [] {
            if let extract = item.extract {
                if let card = extracts[extract] { cards.append(card) } else { error("\(place): unknown extract \"\(extract)\"") }
                continue
            }
            guard let index = fileIndex(item.file) else {
                error("\(place): file \"\(item.file ?? "")\" is not in the diff")
                continue
            }
            let file = files[index]
            let numbers = item.hunk.map { [$0] } ?? Array(stride(from: 1, through: file.hunks.count, by: 1))
            for number in numbers {
                guard number >= 1 && number <= file.hunks.count else {
                    error("\(place): \(file.path) has no hunk \(number) (it has \(file.hunks.count))")
                    continue
                }
                let keep = Self.slice(file.hunks[number - 1], range: item.range)
                guard !keep.isEmpty else {
                    error("\(place): the range \(item.range ?? []) keeps no line of hunk \(number) of \(file.path)")
                    continue
                }
                shown[index, default: [:]][number - 1, default: []].formUnion(keep)
                cards.append(card(file: file, hunk: number, keep: keep))
            }
        }
        return cards
    }

    mutating func lineAnswer(_ answer: Quest.LineAnswer?, cards: [QuestCodeCard], _ place: String) -> Set<QuestLineKey> {
        guard let answer, let file = answer.file, let lines = answer.lines, !lines.isEmpty else {
            error("\(place): a line answer is {file, lines: […], side?}")
            return []
        }
        let visible = cards.reduce(into: Set<QuestLineKey>()) { $0.formUnion($1.keys) }
        var keys = Set<QuestLineKey>()
        for number in lines {
            let key = QuestLineKey(file: file, side: answer.side ?? .right, number: number)
            if !visible.contains(key) { error("\(place): line \(key) is not shown in this round") }
            keys.insert(key)
        }
        return keys
    }

    mutating func capsule(_ id: String?, _ place: String) -> QuestCapsule? {
        guard let id, !id.isEmpty else { return nil }
        guard let capsule = QuestScience.capsules[id] else {
            error("\(place): capsule \"\(id)\" is not in the facts bank")
            return nil
        }
        return capsule
    }

    // MARK: The whole quest

    mutating func run(_ quest: Quest, headSHA: String?) -> PlayableQuest {
        let format = quest.format ?? 1
        if !Quest.readableFormats.contains(format) {
            error("format \(format) is unknown (readable: \(Quest.readableFormats.sorted().map(String.init).joined(separator: ", ")))")
        }
        if files.isEmpty { error("the diff has no file") }

        // Meta and mission
        let meta = quest.meta
        need(meta.title, "title", "meta")
        bound(meta.title, "title", QuestValidator.maxTitleLength, "meta")
        if let headSHA, !headSHA.isEmpty {
            let named = (meta.headSHA ?? "").trimmingCharacters(in: .whitespaces)
            if named.isEmpty {
                warn("meta.head_sha is empty: Loom fills it with \(headSHA.prefix(12))")
            } else if !headSHA.hasPrefix(named) && !named.hasPrefix(headSHA) {
                error("meta.head_sha (\(named)) is not the PR head Loom reviews (\(headSHA.prefix(12))): "
                      + "the quest was written on another version of the PR")
            }
        }
        need(quest.mission.need, "need", "mission")
        var criteria: [PlayableQuest.Criterion] = []
        for (index, criterion) in (quest.mission.criteria ?? []).enumerated() {
            let id = criterion.id ?? "C\(index + 1)"
            criterionIDs.append(id)
            criteria.append(.init(id: id, text: checkLinks(criterion.text, "criterion \(id)")))
        }
        if criteria.isEmpty { warn("mission: no acceptance criterion (the mission card will be empty)") }
        let needText = checkLinks(quest.mission.need, "mission.need")

        // Extracts, read from the head version
        for extract in quest.extracts ?? [] {
            guard let id = extract.id, let path = extract.file, let from = extract.from, let to = extract.to else {
                error("extracts: every extract needs id, file, from, to")
                continue
            }
            guard let text = source(path) else {
                error("extract \(id): \(path) cannot be read at the head commit")
                continue
            }
            var lines = text.components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            guard from >= 1, to <= lines.count, from <= to else {
                error("extract \(id): lines \(from)-\(to) are outside the file (\(lines.count) lines)")
                continue
            }
            for number in from...to { known.insert(QuestLineKey(file: path, side: .right, number: number)) }
            let note = extract.note?.isBlank == false ? extract.note!.value : "Unchanged code, head version"
            extracts[id] = QuestCodeCard(
                id: "extract#\(id)", file: path, hunk: nil, caption: note, isExtract: true,
                cutBefore: from > 1, cutAfter: to < lines.count,
                lines: (from...to).map { QuestCodeLine(kind: .context, old: nil, new: $0, text: lines[$0 - 1]) })
        }

        // Prediction
        var prediction: PlayableQuest.Prediction?
        if let p = quest.prediction {
            let options = p.options ?? []
            if options.count < 2 { error("prediction: at least 2 real options") }
            need(p.reveal, "reveal", "prediction")
            let ids = Set(options.compactMap(\.id))
            for hot in p.hot ?? [] where !ids.contains(hot) { error("prediction: \"hot\" names the unknown option \(hot)") }
            prediction = .init(
                question: p.question?.isBlank == false ? p.question!.value : "Where is this PR likely to break?",
                options: options.enumerated().map { index, option in
                    QuestChoice(id: option.id ?? "\(index + 1)", text: checkLinks(option.text, "prediction"))
                },
                hot: Set(p.hot ?? []), reveal: checkLinks(p.reveal, "prediction.reveal"))
        } else {
            warn("prediction: absent")
        }

        // Rounds
        var rounds: [PlayableRound] = []
        if quest.rounds.count > QuestValidator.maxRounds {
            error("rounds: \(quest.rounds.count) rounds (\(QuestValidator.maxRounds) at most): split the PR into levels (meta.level)")
        } else if !(1...10).contains(quest.rounds.count) {
            warn("rounds: \(quest.rounds.count) rounds (4 to 8 aimed at, 1 or 2 for a very small PR)")
        }
        var seenIDs = Set<String>()
        for (index, round) in quest.rounds.enumerated() {
            let place = "round \(index + 1) (\(round.id ?? "?"))"
            need(round.title, "title", place)
            bound(round.title, "title", QuestValidator.maxTitleLength, place)
            let id = round.id ?? "r\(index + 1)"
            if seenIDs.contains(id) { error("\(place): duplicate round id (the saved answers would mix)") }
            seenIDs.insert(id)
            let cards = resolveCards(round.show, place)
            let count = cards.reduce(0) { $0 + $1.lines.count }
            if cards.isEmpty { error("\(place): no code shown (\"show\" is empty)") }
            if count > QuestValidator.maxLinesPerRound {
                error("\(place): \(count) lines shown (\(QuestValidator.maxLinesPerRound) at most): narrow it with \"range\" or split the round")
            } else if count > QuestValidator.warnLinesPerRound {
                warn("\(place): \(count) lines shown, above the ~\(QuestValidator.warnLinesPerRound) aimed at")
            }
            for criterion in round.criteria ?? [] where !criterionIDs.contains(criterion) {
                error("\(place): unknown criterion \(criterion)")
            }
            let question = resolveQuestion(round.question, cards: cards, place)
            rounds.append(PlayableRound(
                id: id, title: round.title?.value ?? "",
                hook: checkLinks(round.hook, place), intro: checkLinks(round.intro, place),
                criteria: round.criteria ?? [], cards: cards, question: question,
                capsule: capsule(round.capsule, place)))
        }

        // Boss
        var boss: PlayableBoss?
        if let b = quest.boss {
            let cards = resolveCards(b.show, "boss")
            if cards.isEmpty { error("boss: no code shown") }
            need(b.analysis, "analysis", "boss")
            let severity = QuestSeverity(rawValue: b.severity ?? "bloquant")
            if severity == nil || severity == .info { error("boss: severity \"\(b.severity ?? "")\" is invalid") }
            let nature = QuestNature(rawValue: b.nature ?? "fait")
            if nature == nil { error("boss: nature \"\(b.nature ?? "")\" is unknown (fait, risque, gout)") }
            let lines = lineAnswer(b.find?.answer, cards: cards, "boss.find")
            analysis.formUnion(lines)
            boss = PlayableBoss(
                title: b.title?.isBlank == false ? b.title!.value : "The boss",
                hook: checkLinks(b.hook, "boss"), intro: checkLinks(b.intro, "boss"), cards: cards,
                findPrompt: b.find?.prompt?.isBlank == false
                    ? checkLinks(b.find?.prompt, "boss.find") : "Click the line where it all happens.",
                lines: lines, severity: severity ?? .bloquant, nature: nature ?? .fait,
                fixPrompt: b.fixPrompt?.isBlank == false ? checkLinks(b.fixPrompt, "boss") : "How would you fix it?",
                analysis: checkLinks(b.analysis, "boss.analysis"), fix: checkLinks(b.fix, "boss.fix"),
                capsule: capsule(b.capsule, "boss"))
        } else {
            warn("boss: absent (recommended: the most important hot spot)")
        }

        // Quick read
        var quick: [PlayableQuest.QuickItem] = []
        for item in quest.quick ?? [] {
            guard let index = fileIndex(item.file) else {
                error("quick: file \"\(item.file ?? "")\" is not in the diff")
                continue
            }
            let file = files[index]
            quick.append(.init(file: file.path, reason: item.reason?.isBlank == false ? item.reason!.value : "No stake",
                               additions: file.additions, deletions: file.deletions))
            markWhole(index)
        }
        for (index, file) in files.enumerated() where file.isGenerated && !quick.contains(where: { $0.file == file.path }) {
            if shown[index] == nil {
                quick.append(.init(file: file.path, reason: "Generated file",
                                   additions: file.additions, deletions: file.deletions))
                markWhole(index)
            }
        }

        // The rest of the diff: every changed line shown nowhere
        var rest: [QuestCodeCard] = []
        for (index, file) in files.enumerated() {
            for (hunkIndex, hunk) in file.hunks.enumerated() {
                let seen = shown[index]?[hunkIndex] ?? []
                let missed = hunk.lines.indices.filter { hunk.lines[$0].kind != .context && !seen.contains($0) }
                guard let first = missed.first, let last = missed.last else { continue }
                let keep = Array(max(0, first - 3)...min(hunk.lines.count - 1, last + 3))
                rest.append(card(file: file, hunk: hunkIndex + 1, keep: keep))
                warn("hunk \(hunkIndex + 1) of \(file.path): \(missed.count) changed line(s) in no round, "
                     + "added to \"Rest of the diff\"")
            }
        }
        if !rest.isEmpty {
            rounds.append(PlayableRound(id: "rest", title: "Rest of the diff",
                                        hook: "The last changed lines, so nothing slips past you.",
                                        intro: "", criteria: [], cards: rest, question: nil, capsule: nil))
        }

        // Coverage, verdict, comments
        var coverage: [PlayableQuest.CoverageItem] = []
        for item in quest.coverage ?? [] {
            let criterion = item.criterion ?? ""
            if !criterionIDs.contains(criterion) { error("coverage: unknown criterion \(criterion)") }
            guard let status = QuestCoverageStatus(rawValue: item.status ?? "") else {
                error("coverage: status \"\(item.status ?? "")\" is invalid (couvert, partiel, absent)")
                continue
            }
            coverage.append(.init(criterion: criterion, status: status,
                                  proof: checkLinks(item.proof, "coverage \(criterion)")))
        }
        let missing = Set(criterionIDs).subtracting(coverage.map(\.criterion))
        if !missing.isEmpty { error("coverage: no status for \(missing.sorted().joined(separator: ", "))") }

        let recommendation = QuestRecommendation(rawValue: quest.verdict?.recommendation ?? "")
        if recommendation == nil {
            error("verdict: recommendation \"\(quest.verdict?.recommendation ?? "")\" is invalid (approuver, changements, discuter)")
        }
        need(quest.verdict?.summary, "summary", "verdict")

        var comments: [PlayableQuest.Comment] = []
        for (index, comment) in (quest.comments ?? []).enumerated() {
            let place = "comment \(index + 1)"
            let key = QuestLineKey(file: comment.file ?? "", side: comment.side ?? .right, number: comment.line ?? 0)
            if !known.contains(key) { error("\(place): \(key) is absent from the diff and the extracts") }
            let kind = QuestCommentKind(rawValue: comment.kind ?? "")
            if kind == nil {
                error("\(place): kind \"\(comment.kind ?? "")\" is invalid (bloquant, suggestion, question, détail)")
            }
            need(comment.body, "body", place)
            if kind == .bloquant || kind == .suggestion { analysis.insert(key) }
            comments.append(.init(key: key, kind: kind ?? .question, body: checkLinks(comment.body, place)))
        }

        let changed = files.filter { !$0.isGenerated }.reduce(0) { $0 + $1.additions + $1.deletions }
        if changed > QuestValidator.levelThreshold && meta.level == nil {
            warn("a PR of \(changed) changed lines: split it into levels (meta.level)")
        }

        var library: [QuestCodeCard] = []
        for file in files {
            for number in file.hunks.indices {
                library.append(card(file: file, hunk: number + 1, keep: Array(file.hunks[number].lines.indices)))
            }
        }
        library += extracts.values.sorted { $0.id < $1.id }

        let questionCount = rounds.filter { $0.question != nil }.count
        return PlayableQuest(
            title: meta.title?.value ?? "", repo: meta.repo ?? "", pr: meta.pr, url: meta.url ?? "",
            author: meta.author ?? "",
            headSHA: (meta.headSHA ?? "").isEmpty ? (headSHA ?? "") : meta.headSHA!,
            level: meta.level, ticketKey: meta.ticket?.key ?? "", ticketURL: meta.ticket?.url ?? "",
            need: needText, needInferred: quest.mission.needInferred ?? false,
            criteria: criteria, minutes: quest.mission.minutes ?? (4 * questionCount + 8),
            prediction: prediction, rounds: rounds, boss: boss, quick: quick, coverage: coverage,
            recommendation: recommendation ?? .discuter,
            verdictSummary: quest.verdict?.summary?.value ?? "",
            comments: comments, known: analysis, library: library,
            additions: files.reduce(0) { $0 + $1.additions }, deletions: files.reduce(0) { $0 + $1.deletions })
    }

    mutating func markWhole(_ index: Int) {
        for (hunkIndex, hunk) in files[index].hunks.enumerated() {
            shown[index, default: [:]][hunkIndex, default: []].formUnion(hunk.lines.indices)
        }
    }

    mutating func resolveQuestion(_ q: Quest.Question?, cards: [QuestCodeCard], _ place: String) -> PlayableQuestion? {
        guard let q else {
            error("\(place): no question")
            return nil
        }
        guard let type = QuestQuestionType(rawValue: q.type ?? "") else {
            error("\(place): question type \"\(q.type ?? "")\" is unknown (criterion, line, output, qcm, truefalse)")
            return nil
        }
        need(q.prompt, "prompt", place)
        need(q.explanation, "explanation", place)
        bound(q.explanation, "explanation", QuestValidator.maxTextLength, place)
        let severity = QuestSeverity(rawValue: q.severity ?? "info")
        if severity == nil { error("\(place): severity \"\(q.severity ?? "")\" is unknown") }
        let nature = QuestNature(rawValue: q.nature ?? "fait")
        if nature == nil { error("\(place): nature \"\(q.nature ?? "")\" is unknown (fait, risque, gout)") }
        var options: [QuestChoice] = []
        var answer: String?
        var lines = Set<QuestLineKey>()
        switch type {
        case .qcm, .output:
            let given = q.options ?? []
            if !(2...4).contains(given.count) { error("\(place): 2 to 4 options") }
            options = given.enumerated().map { index, option in
                QuestChoice(id: option.id ?? "\(index + 1)", text: checkLinks(option.text, place))
            }
            if case .id(let id)? = q.answer, options.contains(where: { $0.id == id }) {
                answer = id
            } else {
                error("\(place): the answer is not one of the options")
            }
        case .truefalse:
            options = [QuestChoice(id: "true", text: "True"), QuestChoice(id: "false", text: "Trap, it's false")]
            if case .bool(let flag)? = q.answer {
                answer = flag ? "true" : "false"
            } else {
                error("\(place): the answer of a \"truefalse\" is true or false")
            }
        case .criterion:
            options = criterionIDs.map { QuestChoice(id: $0, text: $0) } + [QuestChoice(id: "none", text: "No criterion of the ticket")]
            if case .id(let id)? = q.answer, criterionIDs.contains(id) || id == "none" {
                answer = id
            } else {
                error("\(place): the answer of a \"criterion\" is a criterion id or \"none\"")
            }
        case .line:
            if case .lines(let given)? = q.answer {
                lines = lineAnswer(given, cards: cards, place)
            } else {
                error("\(place): a line answer is {file, lines: […], side?}")
            }
            if severity?.isDefect == true { analysis.formUnion(lines) }
        }
        let givenHints = q.hints ?? []
        if givenHints.count > QuestScoring.maxHints {
            error("\(place): \(givenHints.count) hints (\(QuestScoring.maxHints) at most)")
        } else if givenHints.isEmpty {
            warn("\(place): no hints — the reviewer's hint button will ask the session instead")
        }
        var hints: [String] = []
        for (index, hint) in givenHints.prefix(QuestScoring.maxHints).enumerated() {
            let field = "hint \(index + 1)"
            need(hint, field, place)
            bound(hint, field, QuestValidator.maxHintLength, place)
            hints.append(checkLinks(hint, "\(place) \(field)"))
        }
        return PlayableQuestion(type: type, prompt: checkLinks(q.prompt, place), options: options, answer: answer,
                                lines: lines, explanation: checkLinks(q.explanation, place + " explanation"),
                                severity: severity ?? .info, nature: nature ?? .fait,
                                hints: hints.isEmpty ? nil : hints)
    }
}
