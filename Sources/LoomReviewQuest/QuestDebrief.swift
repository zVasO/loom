import Foundation

/// The debrief's comments, built once when it first shows: the analysis'
/// own, the reviewer's findings, and the boss fix when no comment of the
/// analysis already sits on the boss's line. The reviewer then keeps,
/// drops or rewrites each before publishing.
public enum QuestDebrief {

    public static func comments(_ quest: PlayableQuest, _ progress: QuestProgress) -> [QuestDebriefComment] {
        var result: [QuestDebriefComment] = []
        for (index, comment) in quest.comments.enumerated() {
            result.append(QuestDebriefComment(id: "analysis-\(index)", key: comment.key, kind: comment.kind,
                                              body: comment.body, origin: .analysis))
        }
        let analysed = Set(quest.comments.map(\.key))
        for finding in progress.findings where finding.kept && !analysed.contains(finding.key) {
            let note = finding.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty else { continue }
            result.append(QuestDebriefComment(id: "finding-\(finding.id.uuidString)", key: finding.key,
                                              kind: kind(for: finding.severity), body: note, origin: .finding))
        }
        if let boss = quest.boss, let line = boss.lines.sorted().first,
           boss.lines.isDisjoint(with: analysed) {
            let written = progress.boss.fix.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = boss.fix.isEmpty ? written : boss.fix
            if !body.isEmpty {
                result.append(QuestDebriefComment(id: "boss", key: line, kind: kind(for: boss.severity),
                                                  body: body, origin: .boss))
            }
        }
        return result.sorted { $0.key < $1.key }
    }

    /// The kind of comment a severity becomes.
    public static func kind(for severity: QuestSeverity) -> QuestCommentKind {
        switch severity {
        case .bloquant: .bloquant
        case .question: .question
        case .important, .mineur: .suggestion
        case .info: .detail
        }
    }
}
