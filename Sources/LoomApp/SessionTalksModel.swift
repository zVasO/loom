import LoomAPI
import LoomCore
import Foundation
import os

// Talks between claude sessions ("Talk With…" on a session's row): the
// person links sessions, Loom introduces them to each other, then carries
// each message an agent writes with `talk.send` into its recipient's input —
// once that recipient's turn is over, never over a permission prompt.

/// What Loom holds for the talks: the links (kept across launches) and the
/// messages on their way.
@MainActor
@Observable
final class TalkCenter {
    static let storageKey = "loom.talks"

    private(set) var talks: SessionTalks

    /// What waits for each recipient: introductions and messages, typed
    /// together at its next free moment.
    @ObservationIgnored var inbox: [SessionID: [TalkItem]] = [:]
    @ObservationIgnored var deliveries: [SessionID: Task<Void, Never>] = [:]

    enum TalkItem {
        case introduction(String)
        case letter(SessionTalkPrompt.Letter)
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(SessionTalks.self, from: data) {
            talks = saved
        } else {
            talks = SessionTalks()
        }
    }

    /// Replaces the talks and keeps them for the next launch.
    func set(_ talks: SessionTalks) {
        self.talks = talks
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(talks) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

extension AppModel {

    private static let talkLog = Logger(subsystem: "app.loom", category: "talk")

    // MARK: - Who can be chosen

    /// A claude session in the "Talk With…" sheet.
    struct TalkCandidate: Identifiable, Equatable {
        let id: SessionID
        let title: String
        /// The session the workspace was born with (its row reads "Claude").
        let isMain: Bool
        let state: SessionState
        /// Running: it can read a message. A stopped one is resumed first.
        let isLive: Bool
    }

    /// A workspace card in the sheet: its head, then its claude sessions.
    struct TalkWorkspace: Identifiable, Equatable {
        let id: SessionID
        let title: String
        let badges: [String]
        let branch: String?
        let sessions: [TalkCandidate]
    }

    /// A project's workspaces, as the sidebar groups them.
    struct TalkGroup: Identifiable, Equatable {
        let id: String
        let projectName: String?
        let workspaces: [TalkWorkspace]
    }

    /// Every workspace with its claude sessions, grouped by project then
    /// sorted by title — the sidebar's cards, without their terminals and
    /// browsers.
    func talkCandidates() -> [TalkGroup] {
        let live = sessions.filter { !$0.isShell }
        let asleep = dormantSessions
        func candidate(_ id: SessionID, isMain: Bool) -> TalkCandidate? {
            if let item = live.first(where: { $0.id == id }) {
                return TalkCandidate(id: id, title: item.title, isMain: isMain, state: item.state,
                                     isLive: !item.isDormant && Self.talkCanRead(item.state))
            }
            if let record = asleep.first(where: { $0.id == id }) {
                return TalkCandidate(id: id, title: record.title, isMain: isMain, state: record.state, isLive: false)
            }
            return nil
        }
        struct Head { let id: SessionID; let title: String; let badges: [String]; let branch: String?; let project: ProjectID? }
        var seen = Set<SessionID>()
        let heads = (live.map { Head(id: $0.id, title: $0.title, badges: $0.badges, branch: $0.branch, project: $0.projectID) }
                     + asleep.map { Head(id: $0.id, title: $0.title, badges: $0.badges, branch: $0.branch, project: $0.projectID) })
            .filter { workspaceMembership.parent(of: $0.id) == nil && seen.insert($0.id).inserted }
        var groups: [String: (name: String?, workspaces: [TalkWorkspace])] = [:]
        for head in heads {
            guard let main = candidate(head.id, isMain: true) else { continue }
            let members = workspaceMembership.members(of: head.id)
                .compactMap { candidate($0, isMain: false) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            let name = project(head.project)?.name
            let key = head.project?.rawValue.uuidString ?? "—"
            groups[key, default: (name: name, workspaces: [])].workspaces.append(
                TalkWorkspace(id: head.id, title: head.title, badges: head.badges, branch: head.branch,
                              sessions: [main] + members))
        }
        return groups.map { entry in
            TalkGroup(id: entry.key, projectName: entry.value.name,
                      workspaces: entry.value.workspaces.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending })
        }
        .sorted { ($0.projectName ?? "\u{10FFFF}").localizedStandardCompare($1.projectName ?? "\u{10FFFF}") == .orderedAscending }
    }

    /// A state in which the process runs and will, sooner or later, free
    /// its input.
    static func talkCanRead(_ state: SessionState) -> Bool {
        switch state {
        case .starting, .working, .needsInput, .idle: return true
        case .draft, .completed, .failed, .interrupted, .archived: return false
        }
    }

    /// The session as its peers read it.
    func talkPeer(_ id: SessionID) -> SessionTalkPrompt.Peer {
        if let item = sessions.first(where: { $0.id == id }) {
            return .init(id: id, title: item.title, project: project(item.projectID)?.name, branch: item.branch)
        }
        let record = allRecords.first { $0.id == id }
        return .init(id: id, title: record?.title ?? "Session", project: project(record?.projectID)?.name,
                     branch: record?.branch)
    }

    func talkTitle(_ id: SessionID) -> String { talkPeer(id).title }

    /// The talks a session is in. Read only — a view may call it; the
    /// pruning of gone sessions happens on the person's and the agents' moves.
    func talks(of id: SessionID) -> [SessionTalk] {
        talkCenter.talks.talks(of: id)
    }

    /// Sessions archived or forgotten leave their talks.
    func pruneTalks() {
        let gone = Set(talkCenter.talks.talks.flatMap(\.members)).filter { id in
            !sessions.contains { $0.id == id } && !allRecords.contains { $0.id == id && $0.state != .archived }
        }
        guard !gone.isEmpty else { return }
        var talks = talkCenter.talks
        for id in gone {
            talks.remove(id)
            talkCenter.inbox[id] = nil
        }
        talkCenter.set(talks)
    }

    // MARK: - The person's moves

    /// Opens a talk from `opener` with `others` — every one of them running —
    /// and introduces them to each other. The same sessions already talking:
    /// a new round of messages, and the new topic.
    @discardableResult
    func startTalk(from opener: SessionID, with others: [SessionID], topic: String?) throws -> SessionTalk {
        pruneTalks()
        var talks = talkCenter.talks
        let talk = try talks.start(opener: opener, with: others, topic: topic)
        talkCenter.set(talks)
        let peers = talk.members.map(talkPeer)
        // The others first: the opener's first message must find them told.
        for member in talk.members.dropFirst() + [talk.opener] {
            enqueueTalk(.introduction(SessionTalkPrompt.introduction(for: member, talk: talk, peers: peers)),
                        to: member)
        }
        Self.talkLog.info("talk \(talk.id.uuidString, privacy: .public) opened with \(talk.members.count) sessions")
        return talk
    }

    /// Another round of messages for a paused talk.
    func resumeTalk(_ id: UUID) {
        var talks = talkCenter.talks
        talks.resume(id)
        talkCenter.set(talks)
        guard let talk = talks.talk(id) else { return }
        for member in talk.members {
            enqueueTalk(.introduction("[Loom] The person resumed your talk with "
                                      + talk.peers(of: member).map { "“\(talkTitle($0))”" }.joined(separator: ", ")
                                      + ": \(talk.remaining) more messages. Go on where you left off."),
                        to: member)
        }
    }

    /// Ends a talk: its sessions are told, and can no longer write to each other.
    func endTalk(_ id: UUID) {
        var talks = talkCenter.talks
        guard let talk = talks.end(id) else { return }
        talkCenter.set(talks)
        for member in talk.members where Self.talkCanRead(sessions.first(where: { $0.id == member })?.state ?? .completed) {
            // A message still on its way goes nowhere.
            talkCenter.inbox[member]?.removeAll {
                if case .letter(let letter) = $0 { return talk.contains(letter.from) }
                return false
            }
            enqueueTalk(.introduction("[Loom] The person ended your talk with "
                                      + talk.peers(of: member).map { "“\(talkTitle($0))”" }.joined(separator: ", ")
                                      + ". Do not write to them any more."),
                        to: member)
        }
    }

    // MARK: - The agents API

    func handleTalkRequest(_ method: APIMethod, _ request: APIRequest, scope: APIScope) throws -> APIResponse {
        guard case .session(let me) = scope else {
            throw APIError(code: .forbidden, message: "\(method.rawValue) answers the session's own token only")
        }
        pruneTalks()
        switch method {
        case .talkPeers:
            let talks = talkCenter.talks.talks(of: me).map { talk in
                APITalk(id: talk.id.uuidString, topic: talk.topic,
                        peers: talk.peers(of: me).map { id in
                            let peer = talkPeer(id)
                            let state = sessions.first { $0.id == id }?.state
                                ?? allRecords.first { $0.id == id }?.state ?? .completed
                            return APITalkPeer(id: id.rawValue.uuidString, title: peer.title,
                                               state: state.rawValue, project: peer.project, branch: peer.branch)
                        },
                        messagesLeft: talk.remaining)
            }
            return .ok(request.id, APITalkPeersResult(talks: talks))
        case .talkSend:
            let params = try request.decodeParams(APITalkSendParams.self)
            let recipients = try params.to.map { refs in
                try refs.map { ref -> SessionID in
                    guard let uuid = UUID(uuidString: ref.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                        throw APIError(code: .invalidParams, message: "to: \(ref) is not a session id (see loom_talk_peers)")
                    }
                    return SessionID(uuid)
                }
            }
            var talks = talkCenter.talks
            let targets: [SessionID]
            do {
                targets = try talks.send(from: me, to: recipients, text: params.text)
            } catch let problem as SessionTalks.Problem {
                switch problem {
                case .notInTalk: throw APIError(code: .forbidden, message: problem.description)
                case .notLinked: throw APIError(code: .notFound, message: problem.description)
                case .paused: throw APIError(code: .conflict, message: problem.description)
                case .noPeer, .tooMany, .emptyText, .textTooLong:
                    throw APIError(code: .invalidParams, message: problem.description)
                }
            }
            talkCenter.set(talks)
            let letter = SessionTalkPrompt.Letter(from: me, fromTitle: talkTitle(me),
                                                  text: params.text.trimmingCharacters(in: .whitespacesAndNewlines))
            var asleep: [String] = []
            for target in targets {
                if Self.talkCanRead(sessions.first(where: { $0.id == target })?.state ?? .completed) {
                    enqueueTalk(.letter(letter), to: target)
                } else {
                    asleep.append("“\(talkTitle(target))”")
                }
            }
            let names = targets.map { "“\(talkTitle($0))”" }.joined(separator: ", ")
            var message = "Sent to \(names): Loom types it into their input once their turn is over."
            if !asleep.isEmpty {
                message += " Not running, so it will not read it: \(asleep.joined(separator: ", "))."
            }
            let left = talks.talks(of: me).map(\.remaining).min() ?? 0
            message += " \(left) message\(left == 1 ? "" : "s") left before the talk pauses."
            return .ok(request.id, APITalkSendResult(to: targets.map(\.rawValue.uuidString), message: message))
        default:
            throw APIError(code: .unknownMethod, message: method.rawValue)
        }
    }

    // MARK: - Delivery

    private func enqueueTalk(_ item: TalkCenter.TalkItem, to recipient: SessionID) {
        talkCenter.inbox[recipient, default: []].append(item)
        guard talkCenter.deliveries[recipient] == nil else { return }
        talkCenter.deliveries[recipient] = Task { [weak self] in
            await self?.deliverTalk(to: recipient)
            self?.talkCenter.deliveries[recipient] = nil
        }
    }

    /// Types what waits for `recipient`, batch after batch, each at a free
    /// moment: idle, or its turn ended on a question (the message is then
    /// its answer). Never over a permission prompt; given up after half an
    /// hour, or when the session stops.
    private func deliverTalk(to recipient: SessionID) async {
        while !Task.isCancelled, !(talkCenter.inbox[recipient] ?? []).isEmpty {
            guard await awaitFreeInput(recipient, timeout: .seconds(1800)) else {
                let dropped = talkCenter.inbox.removeValue(forKey: recipient)?.count ?? 0
                Self.talkLog.warning("talk: \(dropped) item(s) for \(recipient.rawValue.uuidString, privacy: .public) dropped: never free")
                return
            }
            let items = talkCenter.inbox.removeValue(forKey: recipient) ?? []
            guard !items.isEmpty else { return }
            var parts: [String] = []
            var letters: [SessionTalkPrompt.Letter] = []
            for item in items {
                switch item {
                case .introduction(let text): parts.append(text)
                case .letter(let letter): letters.append(letter)
                }
            }
            if !letters.isEmpty { parts.append(SessionTalkPrompt.delivery(letters)) }
            guard await submitWhenReady(parts.joined(separator: "\n\n"), to: recipient, timeout: .seconds(60)) else {
                Self.talkLog.warning("talk: \(recipient.rawValue.uuidString, privacy: .public) never became ready")
                return
            }
            // Its turn starts: what comes next waits for it to end.
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Until the session's input is free (true), or it stops, or time is up.
    private func awaitFreeInput(_ id: SessionID, timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline, !Task.isCancelled {
            guard let item = sessions.first(where: { $0.id == id }), !item.isDormant,
                  Self.talkCanRead(item.state) else { return false }
            switch item.state {
            case .idle:
                return true
            case .needsInput:
                if await endedOnQuestion(id) { return true }
                try? await Task.sleep(for: .seconds(2))
            default:
                try? await Task.sleep(for: .seconds(1))
            }
        }
        return false
    }
}
