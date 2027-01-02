//
//  iTermSemanticTreeSession.swift
//  iTerm2SharedARC
//
//  One program's Semantic Tree Protocol (OSC 508) session: chunks, modes,
//  demands and actions. See §3 to §6 and §9 of https://osc508.github.io/spec/.
//

import Foundation
import os

/// When a program last asked whether trees are supported. The session's thread
/// writes it and the main thread reads it, because a snapshot can reach the
/// main thread after the text that the program draws.
class SemanticTreeQuestion {
    private let time = OSAllocatedUnfairLock(initialState: -TimeInterval.infinity)

    var askedAt: TimeInterval {
        get { time.withLock { $0 } }
        set { time.withLock { $0 = newValue } }
    }
}

/// What the main thread needs to present a tree. Immutable.
@objc(iTermSemanticTreeSnapshot)
class SemanticTreeSnapshot: NSObject {
    /// Nil if the program has no tree now.
    let tree: SemanticTree?
    /// Whether a program has a session, with or without a tree.
    @objc let sessionID: Int
    let acceptsNumericActions: Bool
    let acceptsTextActions: Bool
    /// The row of the screen that the cursor was on when the tree arrived.
    let cursorRow: Int
    /// Shared by all snapshots from one terminal session.
    let question: SemanticTreeQuestion?

    init(tree: SemanticTree?, sessionID: Int, acceptsNumericActions: Bool, acceptsTextActions: Bool, cursorRow: Int,
         question: SemanticTreeQuestion? = nil) {
        self.question = question
        self.tree = tree
        self.sessionID = sessionID
        self.acceptsNumericActions = acceptsNumericActions
        self.acceptsTextActions = acceptsTextActions
        self.cursorRow = cursorRow
    }
}

@objc(iTermSemanticTreeAnnouncement)
class SemanticTreeAnnouncement: NSObject {
    let text: String
    let assertive: Bool

    init(text: String, assertive: Bool) {
        self.text = text
        self.assertive = assertive
    }
}

/// Belongs to VT100ScreenMutableState and is only used where that may be.
@objc(iTermSemanticTreeSession)
class SemanticTreeSession: NSObject {
    @objc static let sessionMode = 2508
    @objc static let numericActionsMode = 2509
    @objc static let textActionsMode = 2510

    static let maxSequenceBytes = 4096
    /// What's between "ESC ] 508 ;" and "ESC \".
    static let maxBodyBytes = maxSequenceBytes - 8
    static let maxMessageBytes = 1024 * 1024
    static let maxEncodedBytes = 4 * ((maxMessageBytes + 2) / 3)
    static let chunkTimeout: TimeInterval = 1
    /// How long to wait for the full update that a demand asks for before asking
    /// again. It doubles every time (§8.4).
    static let demandRetry: TimeInterval = 2
    static let maxDemandRetry: TimeInterval = 60
    /// A program that sent a bad full update would most likely build the same
    /// tree again, so asking for another at once would loop forever.
    static let badTreeRetry: TimeInterval = 10
    static let badTreeTries = 3
    static let announcementsPerSecond = 4
    /// How long a synchronized update can hold trees back.
    static let maxHold: TimeInterval = 1

    /// Version 1, 4 KiB sequences, all three flags (numeric actions, text
    /// actions and bounds), and the session's key.
    static func capabilities(key: SemanticTreeSessionKey) -> String {
        "\u{1b}[?508;1;1;\(maxSequenceBytes / 1024);\(maxMessageBytes / 1024);\(SemanticTree.maxNodes);7;"
            + key.parts.map(String.init).joined(separator: ";") + "y"
    }

    /// Sends bytes to the program.
    @objc var send: ((Data) -> Void)?
    /// There's a new tree, no tree, or something to announce.
    @objc var changed: ((SemanticTreeSnapshot, [SemanticTreeAnnouncement]) -> Void)?
    /// Calls `poll` after some seconds.
    @objc var schedule: ((TimeInterval) -> Void)?
    /// Tests have to know the key.
    var makeKey: () -> SemanticTreeSessionKey = { .random() }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private struct Message {
        var kind: String
        var full: Bool
        var payload: SemanticTreeJSON
        var at: TimeInterval
        var cursorRow: Int
    }

    /// Outlives sessions, because it's about consumers and not programs.
    private(set) var wanted = false
    private(set) var tree: SemanticTree?
    /// 0 when there's no session.
    private var sessionID = 0
    private var lastSessionID = 0
    /// What every sequence has to repeat. Every session has a new one, also if
    /// the mode was already set.
    private var key: SemanticTreeSessionKey?
    private var numericActions = false
    private var textActions = false
    private var startedOnAlternateScreen = false
    private var cursorRow = 0
    private var assembler = Assembler()
    private var held: [Message] = []
    /// Waiting for a full update. Incremental ones are ignored meanwhile, so
    /// that those already on their way don't each ask for another.
    private var waiting = false
    private var retryAt: TimeInterval?
    private var retryDelay = demandRetry
    private var resynchronizing = false
    private var badTrees = 0
    private var announcedAt: [TimeInterval] = []
    /// The latest of those that were too many. It's sent on once a second has
    /// passed since the first of them (§12.7).
    private var lateAnnouncement: SemanticTreeAnnouncement?

    @objc var enabled: Bool { sessionID != 0 }
    private let question = SemanticTreeQuestion()

    // MARK: Lifecycle

    @objc(setMode:on:alternateScreen:)
    func setMode(_ mode: Int, on: Bool, alternateScreen: Bool) {
        if mode == Self.sessionMode {
            end()
            guard on else { return }
            lastSessionID += 1
            sessionID = lastSessionID
            startedOnAlternateScreen = alternateScreen
            let key = makeKey()
            self.key = key
            write(Self.capabilities(key: key))
            if wanted { demand(after: Self.demandRetry, resynchronizing: false) }
            publish()
            return
        }
        guard enabled else { return }
        if mode == Self.numericActionsMode {
            numericActions = on
        } else if mode == Self.textActionsMode {
            textActions = on
        }
        if tree != nil { publish() }
    }

    /// A program that asks is about to have a session, but it may draw its
    /// interface while it waits for the answer.
    @objc(programAskedAboutMode:)
    func programAsked(aboutMode mode: Int) {
        guard mode == Self.sessionMode, !enabled else { return }
        question.askedAt = now()
    }

    @objc(modeIsSet:)
    func modeIsSet(_ mode: Int) -> Bool {
        switch mode {
        case Self.sessionMode: return enabled
        case Self.numericActionsMode: return numericActions
        case Self.textActionsMode: return textActions
        default: return false
        }
    }

    /// The program isn't told. It has usually gone, and a shell would take a
    /// reply for typing (§6.5).
    @objc func end() {
        guard enabled else { return }
        sessionID = 0
        key = nil
        tree = nil
        numericActions = false
        textActions = false
        assembler = Assembler()
        held = []
        stopWaiting()
        badTrees = 0
        announcedAt = []
        lateAnnouncement = nil
        publish()
    }

    /// Ends one session, unless another has started since.
    @objc(endSessionWithID:)
    func end(sessionID: Int) {
        if sessionID == self.sessionID { end() }
    }

    @objc func didLeaveAlternateScreen() {
        if startedOnAlternateScreen { end() }
    }

    @objc func setWanted(_ wanted: Bool) {
        guard wanted != self.wanted else { return }
        self.wanted = wanted
        // The presenter needs the question before a program asks it.
        if wanted { publish() }
        guard enabled else { return }
        if wanted {
            demand(after: Self.demandRetry, resynchronizing: false)
        } else {
            stopWaiting()
            write("\u{1b}[?508;3y")
        }
    }

    private func stopWaiting() {
        waiting = false
        retryAt = nil
    }

    private func demand(after delay: TimeInterval, resynchronizing: Bool) {
        waiting = true
        self.resynchronizing = resynchronizing
        retry(after: delay)
        write(resynchronizing ? "\u{1b}[?508;2;1y" : "\u{1b}[?508;2y")
    }

    private func retry(after delay: TimeInterval) {
        retryDelay = delay
        retryAt = now() + delay
        schedule?(delay)
    }

    /// Does whatever is due by now. Calling it too often does no harm.
    @objc func poll() {
        guard enabled else { return }
        if let first = held.first, now() - first.at >= Self.maxHold { flush() }
        if lateAnnouncement != nil {
            let wait = announcementWait(at: now())
            if wait > 0.001 {
                schedule?(wait)
            } else {
                publish(takeLateAnnouncement(at: now()))
            }
        }
        guard let retryAt else { return }
        let left = retryAt - now()
        if left > 0.001 {
            schedule?(left)
        } else {
            demand(after: min(2 * retryDelay, Self.maxDemandRetry), resynchronizing: resynchronizing)
        }
    }

    // MARK: Receiving

    /// Takes what's between "OSC 508 ;" and ST.
    ///
    /// - Parameter hold: Whether output is synchronized (DEC mode 2026), so that
    ///   the message only takes effect at `flush`, along with its frame.
    @objc(receive:hold:cursorRow:)
    func receive(_ body: String, hold: Bool, cursorRow: Int) {
        // Stray output, such as a file that contains a tree, can't start one.
        guard enabled, let key else { return }
        let halves = body.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        let fields = Assembler.fields(halves[0])
        // Without the key it's text that was only printed, such as a file or a
        // log with a sequence in it. It's as if it wasn't there, so it doesn't
        // interrupt a message in chunks (§6.2).
        guard key.matches(fields["k"]) else { return }
        do {
            guard let part = try assembler.add(fields, payload: halves.count > 1 ? String(halves[1]) : "", bytes: body.utf8.count, now: now()) else { return }
            if part.full, let retryAt {
                // It isn't overdue yet. If the rest never comes, the retry does.
                self.retryAt = max(retryAt, now() + Self.demandRetry)
            }
            guard let encoded = part.encoded else { return }
            let payload = part.kind == "clear" ? .null : try Self.decode(encoded)
            held.append(Message(kind: part.kind, full: part.full, payload: payload, at: now(), cursorRow: cursorRow))
        } catch {
            log("discarded a message: \(error)")
            return
        }
        if hold {
            if held.count == 1 { schedule?(Self.maxHold) }
            // More than any frame needs.
            if held.count > 64 { flush() }
        } else {
            flush()
        }
    }

    /// Applies what a synchronized update held back.
    @objc func flush() {
        guard !held.isEmpty else { return }
        let messages = held
        held = []
        var announcements: [SemanticTreeAnnouncement] = []
        var changed = false
        for message in messages {
            switch message.kind {
            case "clear":
                changed = changed || tree != nil
                tree = nil
                stopWaiting()
            case "announce":
                announce(message, &announcements)
            default:
                if update(message) { changed = true }
            }
        }
        if changed || !announcements.isEmpty { publish(announcements) }
    }

    private func update(_ message: Message) -> Bool {
        let full = message.payload["full"]?.bool ?? false
        guard full == message.full else {
            log("discarded an update: f doesn't match full")
            return false
        }
        if !full && waiting { return false }
        do {
            tree = try SemanticTree.applying(message.payload, to: tree)
            cursorRow = message.cursorRow
            if full { stopWaiting() }
            return true
        } catch {
            log("rejected an update: full=\(full) \(error)")
        }
        guard full else {
            if wanted {
                demand(after: Self.demandRetry, resynchronizing: true)
            } else {
                waiting = true
            }
            return false
        }
        let hadTree = tree != nil
        tree = nil
        badTrees += 1
        waiting = true
        resynchronizing = true
        retryAt = nil
        if wanted && badTrees <= Self.badTreeTries { retry(after: Self.badTreeRetry) }
        return hadTree
    }

    private func announce(_ message: Message, _ announcements: inout [SemanticTreeAnnouncement]) {
        guard let sent = message.payload["text"]?.string, let text = try? SemanticTree.clean(sent) else {
            log("discarded an announcement")
            return
        }
        let announcement = SemanticTreeAnnouncement(text: text, assertive: message.payload["priority"]?.string == "assertive")
        if announcementWait(at: message.at) <= 0 { announcements += takeLateAnnouncement(at: message.at) }
        let wait = announcementWait(at: message.at)
        guard wait > 0 else {
            announcedAt.append(message.at)
            announcements.append(announcement)
            return
        }
        // Only the latest is news.
        if lateAnnouncement == nil { schedule?(wait) }
        lateAnnouncement = announcement
    }

    /// How long until there can be another one.
    private func announcementWait(at time: TimeInterval) -> TimeInterval {
        announcedAt.removeAll { time - $0 >= 1 }
        return announcedAt.count < Self.announcementsPerSecond ? 0 : announcedAt[0] + 1 - time
    }

    private func takeLateAnnouncement(at time: TimeInterval) -> [SemanticTreeAnnouncement] {
        guard let late = lateAnnouncement else { return [] }
        lateAnnouncement = nil
        announcedAt.append(time)
        return [late]
    }

    private func publish(_ announcements: [SemanticTreeAnnouncement] = []) {
        changed?(SemanticTreeSnapshot(tree: tree, sessionID: sessionID, acceptsNumericActions: numericActions,
                                      acceptsTextActions: textActions, cursorRow: cursorRow, question: question), announcements)
    }

    /// Decodes base64 with or without padding, and the JSON in it.
    private static func decode(_ encoded: String) throws -> SemanticTreeJSON {
        let bare = encoded.hasSuffix("==") ? encoded.dropLast(2) : encoded.hasSuffix("=") ? encoded.dropLast() : encoded[...]
        let bytes = bare.utf8.count
        guard bytes % 4 != 1, bare.utf8.count == encoded.utf8.count || encoded.utf8.count % 4 == 0,
              let data = Data(base64Encoded: bare + String(repeating: "=", count: (4 - bytes % 4) % 4)),
              data.count <= maxMessageBytes
        else { throw SemanticTreeError.incomplete }
        return try SemanticTree.decode(data)
    }

    // MARK: Actions

    /// Asks the program to do something with a node, if the node lists the
    /// action and the program can be sent it.
    @objc(performAction:data:onNode:)
    @discardableResult
    func perform(_ action: String, data: [String: Any], on id: UInt32) -> Bool {
        guard let node = tree?.nodes[id], !node.disabled else { return false }
        // Some parsers clamp parameters to 16 bits, so ids are sent as two.
        let prefix = "\u{1b}[?508;4;\(id >> 16);\(id & 0xffff)"
        if action == "custom" {
            guard numericActions, let custom = data["id"] as? Int, node.customActions.contains(where: { $0.id == custom })
            else { return false }
            write("\(prefix);\(SemanticTreeAction.custom);\(custom)y")
            return true
        }
        guard node.actions.contains(action) else { return false }
        if let code = SemanticTreeAction.numeric[action] {
            guard numericActions else { return false }
            write("\(prefix);\(code)y")
            return true
        }
        guard textActions else { return false }
        var data = data
        if let value = data["value"] as? String {
            data["value"] = Self.withoutControls(value, multiline: node.takesNewlines)
        }
        guard let json = try? JSONSerialization.data(withJSONObject: data) else { return false }
        write("\u{1b}]508;t=action:node=\(id):do=\(action);\(json.base64EncodedString())\u{1b}\\")
        return true
    }

    private static func withoutControls(_ text: String, multiline: Bool) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            switch $0.value {
            case 0x09, 0x0a: return multiline
            case 0...0x1f, 0x7f...0x9f: return false
            default: return true
            }
        }))
    }

    private func write(_ string: String) {
        send?(Data(string.utf8))
    }

    /// Never pass on anything that's in a message (§12.4).
    private func log(_ message: String) {
        RLog("OSC 508: \(message)")
    }
}

// MARK: - Key

/// Tells the program that started a session from text that is only printed. It's
/// sent to the program with the capabilities, where printed text can't see it
/// (§6.2). Never log it.
struct SemanticTreeSessionKey: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let parts: [UInt16]

    /// None of the parts is 0, because an empty parameter counts as 0 (§5).
    /// Swift's generator is the system's, which is a secure one.
    static func random() -> SemanticTreeSessionKey {
        SemanticTreeSessionKey(parts: (0..<3).map { _ in UInt16.random(in: 1...UInt16.max) })
    }

    /// Whether `text` is this key, written exactly as it should be.
    func matches(_ text: String?) -> Bool {
        text == parts.map(String.init).joined(separator: ".")
    }

    var description: String { "SemanticTreeSessionKey(hidden)" }
    var debugDescription: String { description }
}

// MARK: - Chunks

/// Puts messages that came in chunks back together (§3.3).
private struct Assembler {
    struct Part {
        var kind: String
        /// Whether it's part of a full update.
        var full: Bool
        /// The payload in base64, once all of it is there.
        var encoded: String?
    }

    private struct Params: Equatable {
        var kind: String
        var full: Bool
        var group: Int?
    }

    private struct Partial {
        var params: Params
        var next: Int
        var encoded: String
        var at: TimeInterval
    }

    private var partial: Partial?

    /// Returns nil for a sequence that's of no use. Losing a chunk loses the
    /// message, and what's still to come of it, because none of that has the
    /// index that's expected next.
    mutating func add(_ fields: [String: String], payload: String, bytes: Int, now: TimeInterval) throws -> Part? {
        guard let kind = fields["t"], ["update", "clear", "announce"].contains(kind) else { return nil }
        let params = Params(kind: kind, full: kind == "update" && fields["f"] == "1", group: Self.number(fields["i"]))
        let index = Self.number(fields["n"])
        let more = fields["m"] == "1"

        var old = partial
        partial = nil
        guard bytes <= SemanticTreeSession.maxBodyBytes else { throw SemanticTreeError.incomplete }
        if index == nil && !more { return Part(kind: kind, full: params.full, encoded: payload) }
        guard params.group != nil, let index else { return nil }
        if let o = old, o.params != params || o.next != index || now - o.at > SemanticTreeSession.chunkTimeout { old = nil }
        guard old != nil || index == 0 else { return nil }

        let encoded = (old?.encoded ?? "") + payload
        guard encoded.utf8.count <= SemanticTreeSession.maxEncodedBytes else { throw SemanticTreeError.incomplete }
        guard more else { return Part(kind: kind, full: params.full, encoded: encoded) }
        partial = Partial(params: params, next: index + 1, encoded: encoded, at: now)
        return Part(kind: kind, full: params.full, encoded: nil)
    }

    /// The well-formed pairs. The last one of a repeated key counts.
    static func fields(_ string: Substring) -> [String: String] {
        var result: [String: String] = [:]
        for pair in string.split(separator: ":") {
            let sides = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard sides.count == 2, (1...16).contains(sides[0].utf8.count),
                  sides[0].utf8.allSatisfy({ (0x61...0x7a).contains($0) }),
                  sides[1].utf8.allSatisfy(isValueByte)
            else { continue }
            if ["i", "n"].contains(sides[0]), number(String(sides[1])) == nil { continue }
            result[String(sides[0])] = String(sides[1])
        }
        return result
    }

    private static func isValueByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5a, 0x61...0x7a: return true
        default: return "_.,+/=-".utf8.contains(byte)
        }
    }

    private static func number(_ string: String?) -> Int? {
        guard let string, (1...10).contains(string.utf8.count), string.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              let value = Int(string), value < 1 << 31
        else { return nil }
        return value
    }
}
