import Foundation

/// The conversations the person opened between claude sessions ("Talk
/// With…" on a session's row): who may write to whom, and how many messages
/// are left before Loom pauses the talk and hands it back to the person.
///
/// A link, not a channel: the messages themselves are typed into the
/// recipient's input by the app, once its turn is over. This model only
/// decides whether a message may go and to whom — the agents API's
/// `talk.send` asks it first, and nothing reaches a session it does not list.
public struct SessionTalk: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    /// The sessions in the talk, the one it was opened from first.
    public private(set) var members: [SessionID]
    /// What the person asked them to talk about, if anything.
    public var topic: String?
    /// Messages sent since the talk began.
    public private(set) var sent: Int
    /// Messages allowed before the talk pauses; the person grants another
    /// round from the menu.
    public private(set) var budget: Int

    public init(id: UUID = UUID(), members: [SessionID], topic: String?, budget: Int) {
        self.id = id
        self.members = members
        self.topic = topic
        self.sent = 0
        self.budget = budget
    }

    /// The session it was opened from.
    public var opener: SessionID { members[0] }

    /// Out of messages: nobody writes until the person resumes it.
    public var isPaused: Bool { sent >= budget }

    public var remaining: Int { max(0, budget - sent) }

    public func contains(_ id: SessionID) -> Bool { members.contains(id) }

    /// The other sessions of the talk, in order.
    public func peers(of id: SessionID) -> [SessionID] { members.filter { $0 != id } }

    mutating func count() { sent += 1 }

    mutating func grant(_ messages: Int) { budget = sent + messages }

    /// False when the session was not a member.
    mutating func remove(_ id: SessionID) -> Bool {
        let before = members.count
        members.removeAll { $0 == id }
        return members.count != before
    }
}

public struct SessionTalks: Codable, Equatable, Sendable {

    public private(set) var talks: [SessionTalk]

    /// Messages in a round: past them the talk pauses, so two agents never
    /// loop on each other without the person seeing it.
    public static let messagesPerRound = 20
    /// Sessions in one talk, the opener included.
    public static let maxMembers = 8
    /// One message, in characters: a note between colleagues, not a file.
    public static let maxTextLength = 8_000
    public static let maxTopicLength = 2_000

    public init(_ talks: [SessionTalk] = []) {
        self.talks = talks
    }

    public enum Problem: Error, Equatable, Sendable, CustomStringConvertible {
        /// No other session chosen.
        case noPeer
        case tooMany(Int)
        /// The caller is in no talk.
        case notInTalk
        /// The recipient is in none of the caller's talks.
        case notLinked(SessionID)
        /// The talk is out of messages until the person resumes it.
        case paused(sent: Int)
        case emptyText
        case textTooLong(Int)

        public var description: String {
            switch self {
            case .noPeer:
                return "choose at least one other session"
            case .tooMany(let count):
                return "a talk holds \(SessionTalks.maxMembers) sessions at most (\(count) chosen)"
            case .notInTalk:
                return "the person has not linked this session with any other: they do it from Loom "
                    + "(right click on a session › Talk With…)"
            case .notLinked(let id):
                return "session \(id.rawValue.uuidString) is not in a talk with you (see loom_talk_peers)"
            case .paused(let sent):
                return "the talk is paused after \(sent) messages: the person resumes it from Loom "
                    + "when they want it to go on. Tell them where you stand instead"
            case .emptyText:
                return "the message is empty"
            case .textTooLong(let count):
                return "a message holds \(SessionTalks.maxTextLength) characters at most (\(count)): "
                    + "say it shorter, or point to a file"
            }
        }
    }

    // MARK: Reading

    public func talk(_ id: UUID) -> SessionTalk? { talks.first { $0.id == id } }

    /// The talks a session takes part in, oldest first.
    public func talks(of id: SessionID) -> [SessionTalk] { talks.filter { $0.contains(id) } }

    /// Every session `id` may write to, each once, in the order the talks
    /// list them.
    public func peers(of id: SessionID) -> [SessionID] {
        var seen = Set<SessionID>()
        return talks(of: id).flatMap { $0.peers(of: id) }.filter { seen.insert($0).inserted }
    }

    // MARK: Writing

    /// Opens a talk between `opener` and `others` (the opener and duplicates
    /// left out of them). The same sessions already talking: that talk is
    /// answered, its topic replaced when a new one is given and a fresh
    /// round granted — never a second talk between the same people.
    @discardableResult
    public mutating func start(opener: SessionID, with others: [SessionID], topic: String?) throws -> SessionTalk {
        var seen: Set<SessionID> = [opener]
        let peers = others.filter { seen.insert($0).inserted }
        guard !peers.isEmpty else { throw Problem.noPeer }
        let members = [opener] + peers
        guard members.count <= Self.maxMembers else { throw Problem.tooMany(members.count) }
        let cleanTopic = Self.clean(topic, limit: Self.maxTopicLength)
        if let index = talks.firstIndex(where: { Set($0.members) == Set(members) }) {
            if let cleanTopic { talks[index].topic = cleanTopic }
            talks[index].grant(Self.messagesPerRound)
            return talks[index]
        }
        let talk = SessionTalk(members: members, topic: cleanTopic, budget: Self.messagesPerRound)
        talks.append(talk)
        return talk
    }

    /// Who a message from `sender` goes to — `recipients` nil or empty: all
    /// its peers — and the talks it counts against, one message each. Throws
    /// before counting anything: a message goes to all its recipients or to
    /// none of them.
    public mutating func send(from sender: SessionID, to recipients: [SessionID]?,
                              text: String) throws -> [SessionID] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Problem.emptyText }
        guard trimmed.count <= Self.maxTextLength else { throw Problem.textTooLong(trimmed.count) }
        let mine = talks(of: sender)
        guard !mine.isEmpty else { throw Problem.notInTalk }
        let targets: [SessionID]
        if let recipients, !recipients.isEmpty {
            var seen = Set<SessionID>()
            targets = recipients.filter { $0 != sender && seen.insert($0).inserted }
            guard !targets.isEmpty else { throw Problem.notLinked(sender) }
        } else {
            targets = peers(of: sender)
        }
        // Each recipient through the first talk that holds both.
        var touched: [UUID] = []
        for target in targets {
            guard let talk = mine.first(where: { $0.contains(target) }) else { throw Problem.notLinked(target) }
            if !touched.contains(talk.id) { touched.append(talk.id) }
        }
        for id in touched {
            if let talk = self.talk(id), talk.isPaused { throw Problem.paused(sent: talk.sent) }
        }
        for id in touched {
            if let index = talks.firstIndex(where: { $0.id == id }) { talks[index].count() }
        }
        return targets
    }

    /// Another round of messages for a paused (or running) talk.
    public mutating func resume(_ id: UUID) {
        guard let index = talks.firstIndex(where: { $0.id == id }) else { return }
        talks[index].grant(Self.messagesPerRound)
    }

    /// Ends a talk: its sessions can no longer write to each other.
    @discardableResult
    public mutating func end(_ id: UUID) -> SessionTalk? {
        guard let index = talks.firstIndex(where: { $0.id == id }) else { return nil }
        return talks.remove(at: index)
    }

    /// A session leaves every talk (archived, forgotten); a talk left with
    /// one session ends. Answers the talks that ended.
    @discardableResult
    public mutating func remove(_ session: SessionID) -> [SessionTalk] {
        var ended: [SessionTalk] = []
        for index in talks.indices.reversed() {
            guard talks[index].remove(session) else { continue }
            if talks[index].members.count < 2 { ended.append(talks.remove(at: index)) }
        }
        return Array(ended.reversed())
    }

    static func clean(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(limit))
    }
}

/// What Loom types into a session of a talk: the introduction when the
/// person opens it, then each batch of messages. English, like every
/// prompt Loom gives an agent; the agents answer in the person's language.
public enum SessionTalkPrompt {

    /// A session as its peers read it.
    public struct Peer: Equatable, Sendable {
        public var id: SessionID
        public var title: String
        public var project: String?
        public var branch: String?
        public init(id: SessionID, title: String, project: String? = nil, branch: String? = nil) {
            self.id = id
            self.title = title
            self.project = project
            self.branch = branch
        }

        var line: String {
            var details: [String] = []
            if let project { details.append("project \(project)") }
            if let branch { details.append("branch \(branch)") }
            let tail = details.isEmpty ? "" : " — " + details.joined(separator: ", ")
            return "- “\(title)” (session \(id.rawValue.uuidString))\(tail)"
        }
    }

    /// One message waiting for its recipient.
    public struct Letter: Equatable, Sendable {
        public var from: SessionID
        public var fromTitle: String
        public var text: String
        public init(from: SessionID, fromTitle: String, text: String) {
            self.from = from
            self.fromTitle = fromTitle
            self.text = text
        }
    }

    /// Typed into each session when the person opens the talk. The opener
    /// speaks first when there is a topic; the others wait for it.
    public static func introduction(for member: SessionID, talk: SessionTalk, peers: [Peer]) -> String {
        let others = peers.filter { $0.id != member }
        let isOpener = member == talk.opener
        var lines = [
            "[Loom] The person linked you with \(others.count == 1 ? "another claude session" : "\(others.count) other claude sessions") so you can talk:",
        ]
        lines += others.map(\.line)
        lines.append("")
        lines.append("Write to them with the loom_talk_send tool (`to`: a session id, or omitted for all of them; "
                     + "`loom talk send <id|all> <text>` in a shell). Their messages arrive here, in your input, "
                     + "once your turn is over, headed “[Loom] Message from …”. loom_talk_peers lists who you "
                     + "talk with. Keep messages short and self-contained: they do not see your screen or your files "
                     + "unless they share your folder.")
        lines.append("The talk pauses after \(talk.remaining) messages in all; the person resumes it if they want more.")
        if let topic = talk.topic {
            lines.append("")
            lines.append("What the person wants you to talk about:")
            lines.append(topic)
            lines.append("")
            if isOpener {
                lines.append("You open the conversation: send your first message now.")
            } else {
                let opener = peers.first { $0.id == talk.opener }?.title ?? "The session it was opened from"
                lines.append("“\(opener)” opens the conversation: answer its message when it arrives. "
                             + "Until then, carry on with what you were doing.")
            }
        } else {
            lines.append("")
            lines.append(isOpener
                ? "The person will tell you what to discuss; until then, carry on with what you were doing."
                : "Nothing to do until a message arrives: carry on with what you were doing.")
        }
        return lines.joined(separator: "\n")
    }

    /// One or more messages, typed together into the recipient's input.
    public static func delivery(_ letters: [Letter]) -> String {
        var blocks = letters.map { letter in
            "[Loom] Message from “\(letter.fromTitle)” (session \(letter.from.rawValue.uuidString)):\n\(letter.text)"
        }
        blocks.append("(Answer with loom_talk_send when an answer helps; you need not answer every message.)")
        return blocks.joined(separator: "\n\n")
    }
}
