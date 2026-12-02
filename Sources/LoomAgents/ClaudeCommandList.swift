import Darwin
import Foundation
import LoomCore

/// The commands and skills claude itself offers after a `/`, asked of claude
/// rather than guessed from its folders: its own commands for this version,
/// the skills it ships, those synced from claude.ai, the plugins', the
/// user's and the project's — what its terminal menu lists.
///
/// claude is started as a program talks to it (`--input-format stream-json`)
/// and sent the `initialize` request alone: it answers with its commands
/// and exits once its input closes. No message is sent, so nothing reaches
/// the model, and no transcript is kept.
public enum ClaudeCommandList {

    /// One command as claude lists it.
    public struct Entry: Equatable, Sendable {
        public var name: String
        public var description: String
        public var argumentHint: String?
        public var aliases: [String]
        /// One of claude's own, or a skill it ships.
        public var builtIn: Bool
        /// Where claude says it comes from, as the end of its description
        /// reads: ` (user)`, ` (project)`, ` (claude.ai sync)`.
        public var origin: String?

        public init(name: String, description: String, argumentHint: String? = nil,
                    aliases: [String] = [], builtIn: Bool = false, origin: String? = nil) {
            self.name = name
            self.description = description
            self.argumentHint = argumentHint
            self.aliases = aliases
            self.builtIn = builtIn
            self.origin = origin
        }
    }

    static let requestID = "loom-commands"

    /// Print mode, spoken to in JSON lines; no transcript; the user's hooks
    /// kept out of a session nobody hosts.
    public static let arguments = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--no-session-persistence", "--settings", ClaudeOneShot.noHooksSettings,
    ]

    static var request: Data {
        Data((#"{"type":"control_request","request_id":"\#(requestID)","request":{"subtype":"initialize"}}"#
              + "\n").utf8)
    }

    // MARK: - Pure

    /// The commands of the `initialize` answer among claude's output lines;
    /// nil when there is none.
    public static func parse(stdout: Data) -> [Entry]? {
        for line in stdout.split(separator: UInt8(ascii: "\n")) {
            guard line.count > 20,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "control_response",
                  let response = object["response"] as? [String: Any],
                  response["request_id"] as? String == requestID,
                  let body = response["response"] as? [String: Any],
                  let commands = body["commands"] as? [[String: Any]] else { continue }
            return commands.compactMap(entry(from:))
        }
        return nil
    }

    private static func entry(from object: [String: Any]) -> Entry? {
        guard let rawName = object["name"] as? String else { return nil }
        let name = rawName.hasPrefix("/") ? String(rawName.dropFirst()) : rawName
        guard !name.isEmpty else { return nil }
        let origin = (object["descriptionEnding"] as? String)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 }
        // The menu's short line when claude has one; else the description,
        // less the origin it ends with (the row says it apart).
        var description = (object["menuDescription"] as? String) ?? (object["description"] as? String) ?? ""
        if object["menuDescription"] == nil, let ending = object["descriptionEnding"] as? String,
           !ending.isEmpty, description.hasSuffix(ending) {
            description = String(description.dropLast(ending.count))
        }
        let hint = (object["argumentHint"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Entry(name: name, description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                     argumentHint: hint,
                     aliases: (object["aliases"] as? [String]) ?? [],
                     builtIn: object["builtin"] as? Bool ?? false,
                     origin: origin)
    }

    /// claude's list, completed by what its folders say of each command
    /// (a skill or a command, the project's or the user's) and by those of
    /// its own that only its terminal offers (`/resume`, `/permissions`):
    /// it lists them for programs no more than the chat can show them.
    ///
    /// The project's, the user's and the plugins' come first, in the order
    /// the folders give them, then the others claude listed, then claude's
    /// own, by name.
    public static func merge(_ entries: [Entry], scanned: [SlashCommand]) -> [SlashCommand] {
        var known: [String: SlashCommand] = [:]
        for command in scanned where known[command.name] == nil { known[command.name] = command }
        let builtIns = Dictionary(SlashCommandCatalog.builtIns.map { ($0.name, $0) },
                                  uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var listed: [SlashCommand] = []
        for entry in entries where seen.insert(entry.name).inserted {
            listed.append(command(for: entry, scanned: known[entry.name], builtIn: builtIns[entry.name]))
        }
        // A name claude runs by another name now (`/cost` is `/usage`) is
        // not offered twice.
        let taken = seen.union(entries.flatMap(\.aliases))
        let terminalOnly = SlashCommandCatalog.builtIns.filter {
            $0.opensInTerminal && !taken.contains($0.name)
        }
        let order = Dictionary(scanned.enumerated().map { ($0.element.name, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        let custom = listed.filter { $0.kind != .builtIn }
        let fromFolders = custom.filter { order[$0.name] != nil }
            .sorted { order[$0.name]! < order[$1.name]! }
        let others = custom.filter { order[$0.name] == nil }
        let own = (listed.filter { $0.kind == .builtIn } + terminalOnly).sorted { $0.name < $1.name }
        return fromFolders + others + own
    }

    private static func command(for entry: Entry, scanned: SlashCommand?, builtIn: SlashCommand?) -> SlashCommand {
        if var command = scanned, command.kind != .builtIn {
            if !entry.description.isEmpty { command.description = entry.description }
            command.argumentHint = entry.argumentHint ?? command.argumentHint
            command.aliases = entry.aliases
            return command
        }
        if entry.builtIn {
            return SlashCommand(name: entry.name,
                                description: entry.description.isEmpty ? (builtIn?.description ?? "") : entry.description,
                                argumentHint: entry.argumentHint ?? builtIn?.argumentHint,
                                kind: .builtIn, source: .builtIn,
                                opensInTerminal: builtIn?.opensInTerminal ?? false,
                                aliases: entry.aliases)
        }
        let origin = entry.origin?.lowercased() ?? ""
        let plugin = entry.name.contains(":") && !origin.contains("sync")
            ? entry.name.split(separator: ":", maxSplits: 1).first.map(String.init) : nil
        let source: SlashCommand.Source = origin.contains("project") ? .project
            : (plugin != nil || origin.contains("plugin")) ? .plugin : .user
        return SlashCommand(name: entry.name, description: entry.description,
                            argumentHint: entry.argumentHint,
                            kind: origin.contains("command") ? .command : .skill,
                            source: source, plugin: plugin, aliases: entry.aliases)
    }

    // MARK: - Run

    /// Asks claude, in `workingDirectory`, for its commands. nil if it
    /// could not be started, did not answer within `timeout`, or answered
    /// something else (a claude too old to know the request).
    public static func fetch(executable: URL, workingDirectory: URL, timeout: TimeInterval = 15,
                             environment base: [String: String] = ProcessInfo.processInfo.environment) async -> [Entry]? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = ClaudeOneShot.environment(from: base)
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let output: Data? = await withCheckedContinuation { continuation in
            do {
                try ProcessDrain.launch(process, stdout: stdout, stderr: stderr) { _, out, _ in
                    continuation.resume(returning: out)
                }
            } catch {
                continuation.resume(returning: nil)
                return
            }
            let writer = stdin.fileHandleForWriting
            let payload = Self.request
            DispatchQueue.global(qos: .userInitiated).async {
                // The request, then the end of the input: claude answers it and goes.
                try? writer.write(contentsOf: payload)
                try? writer.close()
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                guard process.isRunning else { return }
                process.terminate()
                let pid = process.processIdentifier
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 3) {
                    if process.isRunning { kill(pid, SIGKILL) }
                }
            }
        }
        return output.flatMap(parse(stdout:))
    }
}
