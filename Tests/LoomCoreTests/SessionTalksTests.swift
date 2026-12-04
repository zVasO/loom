import Testing
import Foundation
import LoomCore

// Talks between claude sessions: who may write to whom, and when Loom pauses
// them for the person.

@Suite("SessionTalks — sessions the person linked to talk")
struct SessionTalksTests {

    private let a = SessionID(), b = SessionID(), c = SessionID(), d = SessionID()

    @Test("a talk opens from a session with the ones chosen, itself and duplicates left out")
    func ouverture() throws {
        var talks = SessionTalks()
        let talk = try talks.start(opener: a, with: [b, a, c, b], topic: "  le protocole  ")
        #expect(talk.members == [a, b, c])
        #expect(talk.opener == a)
        #expect(talk.topic == "le protocole")
        #expect(talks.peers(of: a) == [b, c])
        #expect(talks.peers(of: b) == [a, c])
        #expect(talks.peers(of: d).isEmpty)
        #expect(throws: SessionTalks.Problem.noPeer) { try talks.start(opener: a, with: [a], topic: nil) }
        let crowd = (0..<SessionTalks.maxMembers).map { _ in SessionID() }
        #expect(throws: SessionTalks.Problem.self) { try talks.start(opener: a, with: crowd, topic: nil) }
    }

    @Test("the same sessions twice: one talk, a fresh round, the new topic")
    func memeDiscussion() throws {
        var talks = SessionTalks()
        let first = try talks.start(opener: a, with: [b], topic: "x")
        _ = try talks.send(from: a, to: nil, text: "un")
        let again = try talks.start(opener: b, with: [a], topic: "y")
        #expect(again.id == first.id)
        #expect(talks.talks.count == 1)
        #expect(again.topic == "y")
        #expect(again.remaining == SessionTalks.messagesPerRound)
    }

    @Test("a message goes to a linked session, or to all; never to a stranger")
    func envoi() throws {
        var talks = SessionTalks()
        try talks.start(opener: a, with: [b, c], topic: nil)
        #expect(try talks.send(from: b, to: [a], text: "salut") == [a])
        #expect(try talks.send(from: b, to: nil, text: "à tous") == [a, c])
        #expect(throws: SessionTalks.Problem.notLinked(d)) { try talks.send(from: a, to: [b, d], text: "x") }
        #expect(throws: SessionTalks.Problem.notInTalk) { try talks.send(from: d, to: nil, text: "x") }
        #expect(throws: SessionTalks.Problem.emptyText) { try talks.send(from: a, to: nil, text: "  \n") }
        let long = String(repeating: "x", count: SessionTalks.maxTextLength + 1)
        #expect(throws: SessionTalks.Problem.textTooLong(long.count)) { try talks.send(from: a, to: nil, text: long) }
        #expect(talks.talks[0].sent == 2, "a refused message counts for nothing")
    }

    @Test("past its round the talk pauses, until the person resumes it")
    func pause() throws {
        var talks = SessionTalks()
        let talk = try talks.start(opener: a, with: [b], topic: nil)
        for _ in 0..<SessionTalks.messagesPerRound {
            _ = try talks.send(from: a, to: nil, text: "ping")
        }
        #expect(talks.talk(talk.id)?.isPaused == true)
        #expect(throws: SessionTalks.Problem.paused(sent: SessionTalks.messagesPerRound)) {
            try talks.send(from: b, to: nil, text: "pong")
        }
        talks.resume(talk.id)
        #expect(talks.talk(talk.id)?.remaining == SessionTalks.messagesPerRound)
        #expect(try talks.send(from: b, to: nil, text: "pong") == [a])
    }

    @Test("a session in two talks reaches both; each message counts in the talk that carries it")
    func deuxDiscussions() throws {
        var talks = SessionTalks()
        let ab = try talks.start(opener: a, with: [b], topic: nil)
        let ac = try talks.start(opener: a, with: [c], topic: nil)
        #expect(talks.peers(of: a) == [b, c])
        _ = try talks.send(from: a, to: [c], text: "x")
        #expect(talks.talk(ab.id)?.sent == 0)
        #expect(talks.talk(ac.id)?.sent == 1)
        _ = try talks.send(from: a, to: nil, text: "y")
        #expect(talks.talk(ab.id)?.sent == 1)
        #expect(talks.talk(ac.id)?.sent == 2)
        #expect(throws: SessionTalks.Problem.notLinked(c)) { try talks.send(from: b, to: [c], text: "z") }
    }

    @Test("a session that goes leaves its talks; a talk left alone ends")
    func depart() throws {
        var talks = SessionTalks()
        let ab = try talks.start(opener: a, with: [b], topic: nil)
        let acd = try talks.start(opener: a, with: [c, d], topic: nil)
        let ended = talks.remove(a)
        #expect(ended.map(\.id) == [ab.id])
        #expect(talks.talk(acd.id)?.members == [c, d])
        #expect(talks.end(acd.id) != nil)
        #expect(talks.talks.isEmpty)
    }

    @Test("kept across launches: the talks survive a JSON round trip")
    func persistance() throws {
        var talks = SessionTalks()
        try talks.start(opener: a, with: [b], topic: "t")
        _ = try talks.send(from: a, to: nil, text: "x")
        let data = try JSONEncoder().encode(talks)
        #expect(try JSONDecoder().decode(SessionTalks.self, from: data) == talks)
    }

    @Test("the introduction names the others and who speaks first; a delivery heads each message")
    func invites() throws {
        var talks = SessionTalks()
        let talk = try talks.start(opener: a, with: [b], topic: "Le format du socket")
        let peers = [SessionTalkPrompt.Peer(id: a, title: "App", project: "loom", branch: "main"),
                     SessionTalkPrompt.Peer(id: b, title: "CLI")]
        let opener = SessionTalkPrompt.introduction(for: a, talk: talk, peers: peers)
        #expect(opener.contains("“CLI”") && !opener.contains("“App” (session"))
        #expect(opener.contains("loom_talk_send"))
        #expect(opener.contains("You open the conversation"))
        let other = SessionTalkPrompt.introduction(for: b, talk: talk, peers: peers)
        #expect(other.contains("project loom, branch main"))
        #expect(other.contains("“App” opens the conversation"))
        let text = SessionTalkPrompt.delivery([.init(from: a, fromTitle: "App", text: "On garde JSON ?")])
        #expect(text.contains("[Loom] Message from “App” (session \(a.rawValue.uuidString)):\nOn garde JSON ?"))
    }
}
