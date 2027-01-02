//
//  SemanticTreeTests.swift
//  iTerm2 ModernTests
//
//  The Semantic Tree Protocol (OSC 508). Resources/SemanticTree has the
//  examples that every implementation shares, copied from the tests folder of
//  https://github.com/osc508/spec.
//

import XCTest
@testable import iTerm2SharedARC

@MainActor
final class SemanticTreeTests: XCTestCase {
    private final class Delegate: SpyingScreenDelegate {
        var reports = ""
        /// The last session's, which a program gets with the capabilities.
        var key: SemanticTreeSessionKey?
        var snapshot: SemanticTreeSnapshot?
        var announcements: [SemanticTreeAnnouncement] = []

        override func screenSendReport(_ data: Data) {
            let text = String(decoding: data, as: UTF8.self)
            reports += text
            let prefix = "\u{1b}[?508;1;"
            if text.hasPrefix(prefix) {
                let parts = text.dropFirst(prefix.count).dropLast().split(separator: ";").suffix(3).compactMap { UInt16($0) }
                key = SemanticTreeSessionKey(parts: parts)
            }
        }

        @objc(screenSemanticTreeDidChange:announcements:)
        func semanticTreeDidChange(_ snapshot: SemanticTreeSnapshot, announcements: [SemanticTreeAnnouncement]) {
            self.snapshot = snapshot
            self.announcements += announcements
        }
    }

    private let start = "\u{1b}[?2508h"
    /// The key that the shared examples have. `send` puts the session's there.
    private let exampleKey = "12345.54321.33333"
    private var delegate: Delegate?

    private func makeTerminal(wanted: Bool = true) -> (TerminalTestHarness, Delegate) {
        let delegate = Delegate()
        self.delegate = delegate
        let harness = TerminalTestHarness(delegate: delegate)
        harness.screen.performBlock(joinedThreads: { _, state, _ in state.setSemanticTreeWanted(wanted) })
        return (harness, delegate)
    }

    private func send(_ text: String, to harness: TerminalTestHarness) {
        // A program has to wait for the key before it can send anything.
        if text.contains(exampleKey), let started = text.range(of: start) {
            send(String(text[..<started.upperBound]), to: harness)
            send(String(text[started.upperBound...]), to: harness)
            return
        }
        let key = delegate?.key.map { $0.parts.map(String.init).joined(separator: ".") }
        harness.send(Array(text.replacingOccurrences(of: exampleKey, with: key ?? exampleKey).utf8))
        harness.sync()
    }

    private func update(_ json: String, full: Bool = true) -> String {
        "\u{1b}]508;t=update\(full ? ":f=1" : ""):k=\(exampleKey);\(Data(json.utf8).base64EncodedString())\u{1b}\\"
    }

    private var button: String {
        update(#"{"full":true,"seq":1,"root":1,"focus":2,"name":"t","nodes":[{"id":1,"role":"group","children":[2]},"#
               + #"{"id":2,"role":"button","label":"OK","actions":["click"]}]}"#)
    }

    private func examples(_ name: String) throws -> [[String: Any]] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/SemanticTree/\(name).json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
    }

    func testSharedUpdates() throws {
        for example in try examples("updates") {
            let name = example["name"] as? String ?? ""
            var tree: SemanticTree?
            for before in example["before"] as? [String] ?? [] {
                tree = try SemanticTree.applying(SemanticTree.decode(Data(before.utf8)), to: tree)
            }
            var result = "applied"
            do {
                let json = try XCTUnwrap(example["update"] as? String)
                let new = try SemanticTree.applying(SemanticTree.decode(Data(json.utf8)), to: tree)
                if let expected = example["expect"] {
                    XCTAssertTrue(matches(expected, dict(new)), name)
                }
            } catch SemanticTreeError.incomplete {
                result = "incomplete"
            } catch {
                result = "rejected"
            }
            XCTAssertEqual(result, example["result"] as? String, name)
        }
    }

    /// Three fields have new names since draft 0.3.22, and the old ones still work.
    func testNewAndOldNames() throws {
        func node(_ fields: String) throws -> SemanticTree.Node {
            let json = #"{"full":true,"seq":1,"root":1,"focus":1,"name":"t","nodes":[{"id":1,"role":"combobox","value":"ab",\#(fields)}]}"#
            let tree = try SemanticTree.applying(SemanticTree.decode(Data(json.utf8)), to: nil)
            return try XCTUnwrap(tree.nodes[1])
        }
        for fields in [
            #""active_descendant":7,"selection":{"anchor":1,"focus":2}"#,
            #""active":7,"sel":{"anchor":1,"focus":2}"#,
            // The new name wins.
            #""active_descendant":7,"active":8,"selection":{"anchor":1,"focus":2},"sel":{"anchor":0,"focus":0}"#,
        ] {
            let node = try node(fields)
            XCTAssertEqual(node.active, 7, fields)
            XCTAssertEqual(node.sel?.anchor, 1, fields)
            XCTAssertEqual(node.sel?.focus, 2, fields)
        }
        // Either one hides a password, whatever the other says.
        for fields in [
            #""secret":true"#, #""secret":"no""#, #""secret":true,"protected":false"#, #""secret":false,"protected":true"#,
        ] {
            let node = try node(fields)
            XCTAssertTrue(node.protected, fields)
            XCTAssertNil(node.value, fields)
        }
    }

    /// These go through the real parser and screen.
    func testSharedMessages() throws {
        for example in try examples("messages") {
            let name = example["name"] as? String ?? ""
            let (harness, delegate) = makeTerminal()
            // Every session has a new key. One as long as the example's fits in its place, also when
            // it's in several writes, and a sequence that's just too long stays too long.
            var key = ""
            while key.utf8.count != exampleKey.utf8.count {
                send(start, to: harness)
                key = try XCTUnwrap(delegate.key).parts.map(String.init).joined(separator: ".")
            }
            let writes = try XCTUnwrap(example["writes"] as? [[String: Any]])
            var bytes = Array(writes.map { $0["bytes"] as? String ?? "" }.joined()
                .replacingOccurrences(of: exampleKey, with: key).utf8)
            for write in writes {
                let after = num(write["after"] ?? 0) ?? 0
                if after > 0 { Thread.sleep(forTimeInterval: after / 1000) }
                let count = (write["bytes"] as? String ?? "").utf8.count
                harness.send(Array(bytes.prefix(count)))
                harness.sync()
                bytes.removeFirst(count)
            }
            let expected = try XCTUnwrap(example["expect"] as? [String: Any])
            XCTAssertEqual(delegate.snapshot?.tree?.seq, num(expected["seq"] ?? 0).map { Int($0) }, name)
            let announced = try XCTUnwrap(expected["announced"] as? [[String: Any]])
            XCTAssertEqual(delegate.announcements.map(\.text), announced.compactMap { $0["text"] as? String }, name)
            XCTAssertEqual(delegate.announcements.map(\.assertive), announced.map { $0["priority"] as? String == "assertive" }, name)
        }
    }

    func testDetection() throws {
        let (harness, delegate) = makeTerminal(wanted: false)
        send("\u{1b}[?2508$p\u{1b}[c", to: harness)
        XCTAssertTrue(delegate.reports.hasPrefix("\u{1b}[?2508;2$y"), delegate.reports.debugDescription)
        delegate.reports = ""
        send(start + "\u{1b}[?2508$p", to: harness)
        let key = try XCTUnwrap(delegate.key)
        XCTAssertEqual(key.parts.count, 3)
        XCTAssertFalse(key.parts.contains(0))
        XCTAssertEqual(delegate.reports, SemanticTreeSession.capabilities(key: key) + "\u{1b}[?2508;1$y")
        // Every session has its own, also if the mode was already set.
        send(start, to: harness)
        XCTAssertNotEqual(delegate.key, key)
    }

    func testTreesWithoutTheKeyAreIgnored() {
        let (harness, delegate) = makeTerminal()
        send(start, to: harness)
        delegate.reports = ""
        let old = button
        for wrong in [old.replacingOccurrences(of: ":k=\(exampleKey)", with: ""),
                      old.replacingOccurrences(of: exampleKey, with: "0.0.0"),
                      old.replacingOccurrences(of: exampleKey, with: "\(exampleKey):k=1.1.1")] {
            send(wrong, to: harness)
            XCTAssertNil(delegate.snapshot?.tree, wrong)
        }
        XCTAssertEqual(delegate.reports, "")
        send(old, to: harness)
        XCTAssertNotNil(delegate.snapshot?.tree)
    }

    func testDemandWhenSomeoneStartsListening() {
        let (harness, delegate) = makeTerminal(wanted: false)
        send(start, to: harness)
        delegate.reports = ""
        harness.screen.performBlock(joinedThreads: { _, state, _ in state.setSemanticTreeWanted(true) })
        harness.sync()
        XCTAssertEqual(delegate.reports, "\u{1b}[?508;2y")
    }

    func testActions() {
        let (harness, delegate) = makeTerminal()
        send(start + "\u{1b}[?2509h" + button, to: harness)
        delegate.reports = ""
        harness.screen.performBlock(joinedThreads: { _, state, _ in
            state.performSemanticTreeAction("click", data: [:], onNode: 2)
            state.performSemanticTreeAction("click", data: [:], onNode: 1)
            state.performSemanticTreeAction("dismiss", data: [:], onNode: 2)
        })
        harness.sync()
        XCTAssertEqual(delegate.reports, "\u{1b}[?508;4;0;2;1y")
    }

    func testWhatEndsASession() {
        for (name, bytes) in ["mode": "\u{1b}[?2508l", "RIS": "\u{1b}c", "DECSTR": "\u{1b}[!p",
                              "prompt": "\u{1b}]133;A\u{7}", "command end": "\u{1b}]133;D;0\u{7}"] {
            let (harness, delegate) = makeTerminal()
            send(start + button, to: harness)
            XCTAssertNotNil(delegate.snapshot?.tree, name)
            send(bytes, to: harness)
            XCTAssertNil(delegate.snapshot?.tree, name)
            XCTAssertEqual(delegate.snapshot?.sessionID, 0, name)
        }
    }

    func testLeavingTheAlternateScreen() {
        let (harness, delegate) = makeTerminal()
        send("\u{1b}[?1049h" + start + button, to: harness)
        XCTAssertNotNil(delegate.snapshot?.tree)
        send("\u{1b}[?1049l", to: harness)
        XCTAssertNil(delegate.snapshot?.tree)
        // A program that started on the main screen keeps its session.
        send(start + button + "\u{1b}[?1049h\u{1b}[?1049l", to: harness)
        XCTAssertNotNil(delegate.snapshot?.tree)
    }

    func testSynchronizedUpdate() {
        let (harness, delegate) = makeTerminal()
        send(start + "\u{1b}[?2026h" + button, to: harness)
        XCTAssertNil(delegate.snapshot?.tree)
        send("\u{1b}[?2026l", to: harness)
        XCTAssertNotNil(delegate.snapshot?.tree)
    }

    func testNothingWithoutASession() {
        let (harness, delegate) = makeTerminal()
        send(button, to: harness)
        XCTAssertNil(delegate.snapshot?.tree)
        XCTAssertEqual(delegate.reports, "")
    }

    // MARK: Presenting

    private final class View: NSView, SemanticTreePresenterDelegate {
        /// The size of the screen in cells of 10 by 20, if it matters where things are.
        var screen: (cols: Int, rows: Int)?
        override var isFlipped: Bool { true }
        func semanticTreeFrame(column: Int, row: Int, columns: Int, rows: Int) -> NSRect {
            screen == nil ? .zero : NSRect(x: column * 10, y: row * 20, width: columns * 10, height: rows * 20)
        }
        func semanticTreeScreenFrame() -> NSRect { screen.map { semanticTreeFrame(column: 0, row: 0, columns: $0.cols, rows: $0.rows) } ?? .zero }
        func semanticTreeSetWanted(_ wanted: Bool) {}
        private(set) var performed: [String] = []
        func semanticTreePerformAction(_ action: String, data: [String: Any], onNode node: UInt32) { performed.append("\(node) \(action)") }
    }

    /// A presenter with a clock that only `wait` moves.
    private final class Stage {
        let view = View()
        let presenter: SemanticTreePresenter
        private var time: TimeInterval = 100
        private var due: [(TimeInterval, () -> Void)] = []

        init() {
            presenter = SemanticTreePresenter(view: view)
            presenter.post = { _, _, _ in }
            presenter.now = { [unowned self] in time }
            presenter.later = { [unowned self] in due.append((time + $0, $1)) }
        }

        /// Puts the view in a window that never shows, and follows what the
        /// presenter does as if the user were in it.
        func listen() {
            window.isReleasedWhenClosed = false
            window.contentView = view
            presenter.isFocused = { [unowned self] in focused }
            presenter.sinceKey = { [unowned self] in time - keyAt }
            presenter.post = { [unowned self] element, notification, info in
                if let text = info?[.announcement] as? String {
                    urgent = info?[.priority] as? Int == NSAccessibilityPriorityLevel.high.rawValue
                    said.append("\(text) @\(Int(((time - keyAt) * 100).rounded()))")
                }
                if let text = info?[.announcement] as? String { told.append("\"\(text)\"") }
                if notification == .valueChanged { told.append("value") }
                if notification == .selectedTextChanged {
                    let parts = ["AXTextSelectionDirection", "AXTextSelectionGranularity"].compactMap { info?[.init(rawValue: $0)] as? Int }
                    told.append((["caret"] + parts.map(String.init)).joined(separator: " "))
                }
                if notification == .selectedChildrenChanged { selected = true }
                if let element = element as? SemanticTreeElement {
                    posted.append("\(element.node.id) \(notification.rawValue.replacingOccurrences(of: "AX", with: ""))")
                } else if element is View {
                    posted.append("view \(notification.rawValue.replacingOccurrences(of: "AX", with: ""))")
                }
            }
        }

        private lazy var window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        private var keyAt: TimeInterval = 0
        /// Each with how long after the last key, in hundredths of a second.
        private var said: [String] = []
        /// Whether the last announcement cut off what was being said.
        private(set) var urgent = false
        /// Whether the last update told the platform of another item, which
        /// makes VoiceOver read it right away.
        private(set) var selected = false
        /// What the last call of `show` told the platform about, as "id name".
        private(set) var posted: [String] = []
        /// What VoiceOver was told about a text and its caret, each with the
        /// direction and granularity if it has them, and what was announced.
        private var told: [String] = []
        var focused = true

        func press() { keyAt = time }

        /// Presses a key, by its code.
        func press(_ code: UInt16) {
            press()
            presenter.keyPressed(code)
        }

        func takeTold() -> [String] {
            defer { told = [] }
            return told
        }

        /// Shows a text with lines, and the caret in it.
        func show(text: String, _ caret: Int, anchor: Int? = nil) throws {
            let value = text.replacingOccurrences(of: "\n", with: #"\n"#)
            try show(nodes: #"[{"id":1,"role":"textbox","multiline":true,"value":"\#(value)","sel":{"anchor":\#(anchor ?? caret),"focus":\#(caret)}}]"#, focus: 1)
        }

        func heard(_ seconds: TimeInterval) -> [String] {
            said = []
            wait(seconds)
            return said
        }

        /// What was announced since the last call of `heard`, without the times.
        func spoken() -> [String] { said.map { $0.components(separatedBy: " @")[0] } }

        /// Shows a search field and its results, 20 ms after a key.
        func search(_ value: String, _ items: [(Int, String)], active: Int? = nil, focus: Int = 2, key: Bool = true) throws {
            if key {
                press()
                wait(0.02)
            }
            let active = (active ?? items.first?.0).map { #","active":\#($0)"# } ?? ""
            let options = items.enumerated().map { index, item in
                #",{"id":\#(item.0),"role":"option","label":"\#(item.1)","pos":\#(index + 1),"size":\#(items.count)}"#
            }
            selected = false
            try show(nodes: #"[{"id":1,"role":"group","children":[2,3,90]},{"id":90,"role":"button","label":"Other"},{"id":2,"role":"searchbox","label":"Search","value":"\#(value)","controls":[3]\#(active)},{"id":3,"role":"listbox","label":"Results","children":\#(items.map(\.0))}\#(options.joined())]"#, focus: focus)
        }

        /// Shows something 10 ms after a key or without one, 10 seconds after the
        /// last, and returns what was announced.
        func answers(_ key: UInt16?, _ nodes: String, focus: Int) throws -> [String] {
            wait(10)
            if let key { press(key) }
            _ = heard(0.01)
            posted = []
            try show(nodes: nodes, focus: focus)
            wait(1)
            return spoken()
        }

        /// How many things wait for their time.
        var waiting: Int { due.count }

        func show(nodes: String, focus: Int, asks: [(String, Bool)] = []) throws {
            posted = []
            let tree = try SemanticTree.applying(SemanticTree.decode(Data(
                #"{"full":true,"seq":1,"root":1,"focus":\#(focus),"name":"t","nodes":\#(nodes)}"#.utf8)), to: nil)
            presenter.update(SemanticTreeSnapshot(tree: tree, sessionID: 1, acceptsNumericActions: true,
                                                  acceptsTextActions: true, cursorRow: 0), announcements: asks.map { SemanticTreeAnnouncement(text: $0.0, assertive: $0.1) })
            presenter.refresh()
        }

        func show(_ label: String?, session: Int) throws {
            let tree = try label.map {
                try SemanticTree.applying(SemanticTree.decode(Data(
                    #"{"full":true,"seq":1,"root":1,"focus":1,"name":"t","nodes":[{"id":1,"role":"button","label":"\#($0)"}]}"#.utf8)), to: nil)
            }
            presenter.update(SemanticTreeSnapshot(tree: tree, sessionID: session, acceptsNumericActions: true,
                                                  acceptsTextActions: true, cursorRow: 0), announcements: [])
            presenter.refresh()
        }

        func wait(_ seconds: TimeInterval) {
            let end = time + seconds
            while let next = due.indices.min(by: { due[$0].0 < due[$1].0 }), due[next].0 <= end {
                let (at, work) = due.remove(at: next)
                time = at
                work()
            }
            time = end
        }
    }

    private func rows(_ range: ClosedRange<Int>) -> String { range.map { "row \($0)\n" }.joined() }

    private let down: UInt16 = 125, j: UInt16 = 38, enter: UInt16 = 36

    func testCaretMovesSayHowFarTheyWent() throws {
        let stage = Stage()
        stage.listen()
        func put(_ text: String, _ caret: Int, key: UInt16, anchor: Int? = nil) throws -> [String] {
            stage.wait(5)
            stage.press(key)
            _ = stage.takeTold()
            try stage.show(text: text, caret, anchor: anchor)
            return stage.takeTold()
        }
        _ = try put(rows(1...4), 0, key: down)
        // A character, a word, and the next line and the one before.
        XCTAssertEqual(try put(rows(1...4), 1, key: down), ["caret 4 1"])
        XCTAssertEqual(try put(rows(1...4), 4, key: down), ["caret 4 2"])
        XCTAssertEqual(try put(rows(1...4), 6, key: down), ["caret 4 3"])
        XCTAssertEqual(try put(rows(1...4), 0, key: down), ["caret 3 3"])
        // VoiceOver wouldn't read the line after a longer way, but has to know where the caret is.
        XCTAssertEqual(try put(rows(1...4), 18, key: down), ["caret", "\"row 4\""])
        // The next lines scroll in, at the same offset and then at another.
        XCTAssertEqual(try put(rows(2...5), 18, key: down), ["value", "caret", "\"row 5\""])
        XCTAssertEqual(try put(rows(1...4), 6, key: down), ["value", "caret", "\"row 2\""])
        // A page that has nothing in common with the last one.
        XCTAssertEqual(try put(rows(11...14), 7, key: down), ["value", "caret", "\"row 12\""])
        // What's selected is left to VoiceOver, and so is typing.
        XCTAssertEqual(try put(rows(11...14), 10, key: down, anchor: 7), ["caret"])
        XCTAssertEqual(try put(rows(11...14), 14, key: down), ["caret 4 3"])
        XCTAssertEqual(try put(rows(11...12) + "xrow 13\n" + rows(14...14), 15, key: 7), ["value", "caret"])
        // VoiceOver takes a letter for typing, so it wouldn't read the line.
        _ = try put(rows(1...4), 0, key: down)
        XCTAssertEqual(try put(rows(1...4), 6, key: j), ["caret", "\"row 2\""])
        XCTAssertEqual(try put(rows(1...4), 0, key: j), ["caret", "\"row 1\""])
        XCTAssertEqual(try put(rows(1...4), 1, key: j), ["caret 4 1"])
        // A new line at the bottom isn't a move.
        _ = try put(rows(1...4), 23, key: down)
        XCTAssertEqual(try put(rows(2...4) + "\n", 18, key: enter), ["value", "caret"])
        // Nobody has pressed a key for this one, so it's the program that does it.
        stage.wait(60)
        try stage.show(text: rows(2...4) + "\n", 0)
        XCTAssertEqual(stage.takeTold(), ["caret"])
    }

    func testANewDescriptionAnswersAKey() throws {
        let stage = Stage()
        stage.listen()
        func lines(_ text: String, key: UInt16? = 125, focus: Int = 2, role: String = "group", _ fields: String = "") throws -> [String] {
            try stage.answers(key, #"[{"id":1,"role":"document","children":[2,3]},{"id":2,"role":"\#(role)","label":"Log","description":"\#(text)"\#(fields)},{"id":3,"role":"button","label":"Close"}]"#, focus: focus)
        }
        _ = try lines("lines 1 to 8 of 59")
        XCTAssertEqual(try lines("lines 2 to 9 of 59"), ["lines 2 to 9 of 59"])
        XCTAssertTrue(stage.urgent)
        XCTAssertEqual(try lines("lines 2 to 9 of 59"), [])
        // One that changes by itself, or that the user isn't at, or that VoiceOver reads on arrival.
        XCTAssertEqual(try lines("lines 3 to 10 of 59", key: nil), [])
        XCTAssertEqual(try lines("lines 4 to 11 of 59", focus: 3), [])
        XCTAssertEqual(try lines("lines 5 to 12 of 59"), [])
        // VoiceOver says what else is new, and what the user types.
        _ = try lines("loud", role: "slider", #","num":1"#)
        XCTAssertEqual(try lines("louder", role: "slider", #","num":2"#), [])
        _ = try lines("2 letters left", key: 0, role: "textbox", #","value":"a""#)
        XCTAssertEqual(try lines("1 letter left", key: 0, role: "textbox", #","value":"ab""#), [])
    }

    /// VoiceOver doesn't read the value of a row.
    func testRowsSayWhetherTheyAreChecked() throws {
        let stage = Stage()
        stage.listen()
        let checked = SemanticWords.state("checked"), unchecked = SemanticWords.state("unchecked")
        func show(_ state: String, key: UInt16? = 49, role: String, focus: Int = 2, status: String = "") throws -> [String] {
            try stage.answers(key, #"[{"id":1,"role":"\#(role == "row" ? "table" : "tree")","children":[2,3,4]},{"id":2,"role":"\#(role)","label":"docs","checked":\#(state)},{"id":3,"role":"\#(role)","label":"notes"},{"id":4,"role":"status","label":"\#(status)"}]"#, focus: focus)
        }
        for role in ["treeitem", "row"] {
            _ = try show("false", role: role)
            XCTAssertEqual(try show("true", role: role), [checked])
            XCTAssertTrue(stage.urgent)
            XCTAssertEqual(stage.presenter.focused?.accessibilityCustomContent.first?.value, checked)
            XCTAssertEqual(try show(#""mixed""#, role: role), [SemanticWords.state("mixedChecked")])
            // With what the program says about it, and by itself.
            XCTAssertEqual(try show("false", role: role, status: "0 selected"), ["\(unchecked), 0 selected"])
            XCTAssertEqual(try show("true", key: nil, role: role, status: "0 selected"), [checked])
            // Not one that the user isn't at.
            XCTAssertEqual(try show("false", role: role, focus: 3, status: "0 selected"), [])
            XCTAssertEqual(stage.presenter.focused?.accessibilityCustomContent.contains { [checked, unchecked].contains($0.value) }, false)
        }
    }

    /// VoiceOver would only read the letters that differ.
    func testAChoiceInAComboBoxIsReadWhole() throws {
        let stage = Stage()
        stage.listen()
        func show(_ value: String, key: UInt16? = 125, active: String = "") throws -> [String] {
            try stage.answers(key, #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"combobox","label":"Color","value":"\#(value)","sel":{"anchor":0,"focus":0}\#(active)},{"id":3,"role":"listbox","children":[4]},{"id":4,"role":"option","label":"blue"}]"#, focus: 2)
        }
        _ = try show("red")
        XCTAssertEqual(try show("green"), ["green"])
        XCTAssertTrue(stage.urgent)
        // Typing is echoed, and one that changes by itself isn't an answer.
        XCTAssertEqual(try show("greens", key: 1), [])
        XCTAssertEqual(try show("red", key: nil), [])
        // VoiceOver reads the item.
        _ = try show("red", active: #","active":4"#)
        XCTAssertEqual(try show("blue", active: #","active":4"#), [])
    }

    /// VoiceOver would read the line of the caret in the field that the focus leaves.
    func testAFieldThatTheFocusLeavesKeepsQuiet() throws {
        let stage = Stage()
        stage.listen()
        func show(_ caret: Int, focus: Int) throws -> Bool {
            _ = try stage.answers(nil, #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"textbox","label":"Name","value":"Ada","sel":{"anchor":\#(caret),"focus":\#(caret)}},{"id":3,"role":"textbox","label":"City","value":"","sel":{"anchor":0,"focus":0}}]"#, focus: focus)
            return stage.posted.contains("2 SelectedTextChanged")
        }
        _ = try show(3, focus: 2)
        XCTAssertFalse(try show(0, focus: 3))
        // One that the user wasn't at, and the one that the user is at.
        XCTAssertTrue(try show(1, focus: 3))
        _ = try show(1, focus: 2)
        XCTAssertTrue(try show(2, focus: 2))
    }

    func testEmptyLinesAreSaid() throws {
        let stage = Stage()
        stage.listen()
        let text = "row 1\n\nrow 3\n"
        for key in [down, j] {
            try stage.show(text: text, 0)
            stage.wait(5)
            stage.press(key)
            _ = stage.takeTold()
            try stage.show(text: text, 6)
            XCTAssertEqual(stage.takeTold(), ["caret", "\"\(SemanticWords.blank)\""])
        }
    }

    func testATextThatScrollsUnderTheCaretIsToldWithTheNextMove() throws {
        let stage = Stage()
        stage.listen()
        try stage.show(text: rows(1...4), 12)
        stage.wait(5)
        stage.press(down)
        _ = stage.takeTold()
        try stage.show(text: rows(2...5), 6)
        XCTAssertEqual(stage.takeTold(), [])
        try stage.show(text: rows(2...5), 12)
        XCTAssertEqual(stage.takeTold(), ["value", "caret", "\"row 4\""])
    }

    func testAHeldKeySaysTheFirstLineAndTheLast() throws {
        let stage = Stage()
        stage.listen()
        func hold(_ key: UInt16) throws -> [String] {
            try stage.show(text: rows(10...13), 0)
            stage.wait(10)
            _ = stage.takeTold()
            // The caret goes down to the last line, and then the text scrolls.
            for i in 1...30 {
                stage.press(key)
                try stage.show(text: rows(10 + max(i - 3, 0)...13 + max(i - 3, 0)), min(i, 3) * 7)
                stage.wait(0.033)
            }
            return stage.takeTold()
        }
        XCTAssertEqual(try hold(j), ["caret", "\"row 11\""])
        stage.wait(0.1)
        XCTAssertEqual(stage.takeTold(), [])
        stage.wait(0.1)
        XCTAssertEqual(stage.takeTold(), ["value", "caret", "\"row 40\""])
        // Every line has its turn with an arrow key.
        XCTAssertEqual(try hold(down).filter { $0.hasPrefix("\"") }.count, 27)
    }

    func testTypingEndsTheWaitOfAMove() throws {
        let stage = Stage()
        stage.listen()
        func moveTwice() throws {
            try stage.show(text: rows(1...4), 0)
            stage.wait(10)
            stage.press(j)
            try stage.show(text: rows(1...4), 6)
            stage.wait(0.1)
            stage.press(j)
            _ = stage.takeTold()
            try stage.show(text: rows(1...4), 12)
            XCTAssertEqual(stage.takeTold(), [])
        }
        try moveTwice()
        try stage.show(text: rows(1...2) + "x" + rows(3...4), 13)
        XCTAssertEqual(stage.takeTold(), ["value", "caret"])
        stage.wait(1)
        XCTAssertEqual(stage.takeTold(), [])
        // Someone who has gone elsewhere doesn't hear it either.
        try moveTwice()
        stage.focused = false
        stage.wait(1)
        XCTAssertEqual(stage.takeTold(), [])
    }

    func testOptionsSayTheirNameAndWhetherTheyAreChecked() throws {
        func option(_ checked: String) throws -> SemanticTree.Node {
            let tree = try SemanticTree.applying(SemanticTree.decode(Data(
                #"{"full":true,"seq":1,"root":1,"focus":1,"name":"t","nodes":[{"id":1,"role":"option","label":"Basil"\#(checked)}]}"#.utf8)), to: nil)
            return try XCTUnwrap(tree.nodes[1])
        }
        for (field, value) in [(#","checked":false"#, 0), (#","checked":true"#, 1), (#","checked":"mixed""#, 2)] {
            let node = try option(field)
            XCTAssertEqual(node.platformRole.0, .checkBox)
            XCTAssertEqual(node.platformLabel, "Basil")
            XCTAssertEqual(node.platformValue as? NSNumber, NSNumber(value: value))
        }
        let plain = try option("")
        XCTAssertEqual(plain.platformRole.0, .staticText)
        XCTAssertNil(plain.platformLabel)
        XCTAssertEqual(plain.platformValue as? String, "Basil")
    }

    /// VoiceOver reads the name of a group, which these are, and not its value.
    func testCodeNotesLogsAndTimersAreNamedAfterTheirText() throws {
        for role in ["code", "note", "log", "timer"] { try checkText(of: role) }
        // Others keep their name.
        let stage = Stage()
        try stage.show(nodes: #"[{"id":1,"role":"group","children":[2]},{"id":2,"role":"figure","label":"Chart","value":"Sales"}]"#, focus: 1)
        XCTAssertEqual(try XCTUnwrap(stage.presenter.element(2)).accessibilityLabel(), "Chart")
    }

    private func checkText(of role: String) throws {
        // The others have no line breaks.
        let sent = ["code", "log"].contains(role) ? #"make\nmake install"# : "make install"
        let code = sent.replacingOccurrences(of: #"\n"#, with: "\n")
        let stage = Stage()
        let nodes = [
            #"{"id":1,"role":"document","children":[2,3,4,5,6,7,8,9]}"#,
            #"{"id":2,"role":"ROLE","value":"TEXT"}"#,
            #"{"id":3,"role":"ROLE","label":"Install","value":"TEXT"}"#,
            #"{"id":4,"role":"ROLE","label":"make","value":"make"}"#,
            #"{"id":5,"role":"ROLE","label":"Editor","value":"TEXT","sel":{"anchor":0,"focus":0}}"#,
            #"{"id":6,"role":"ROLE","label":"Key","value":"hunter2","protected":true}"#,
            #"{"id":7,"role":"ROLE","label":"Live","value":"make","live":"polite"}"#,
            #"{"id":8,"role":"text","label":"Build"}"#,
            #"{"id":9,"role":"ROLE","labelled_by":[8],"value":"make"}"#,
        ]
        try stage.show(nodes: "[\(nodes.joined(separator: ","))]".replacingOccurrences(of: "ROLE", with: role).replacingOccurrences(of: "TEXT", with: sent), focus: 2)
        func element(_ id: UInt32) throws -> SemanticTreeElement { try XCTUnwrap(stage.presenter.element(id)) }
        let labels = try [2, 3, 4, 5, 6, 7, 9].map { try element($0).accessibilityLabel() }
        XCTAssertEqual(labels, [code, "Install, \(code)", "make", "Editor", "Key", "Live, make", "Build, make"], role)
        // Its text can still be read by character and line.
        XCTAssertEqual(try element(2).accessibilityValue() as? String, code)
        XCTAssertEqual(try element(2).accessibilityNumberOfCharacters(), code.utf16.count)
    }

    /// A clock that ticks and a log that grows would never stop talking.
    func testTextThatChangesIsNoNewTitle() throws {
        for role in ["code", "note", "log", "timer"] {
            for label in ["", #","label":"Name""#] {
                for focus in [2, 3] {
                    let stage = Stage()
                    stage.listen()
                    func show(_ text: String, _ label: String) throws {
                        try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"\#(role)","value":"\#(text)"\#(label)},{"id":3,"role":"button","label":"Other"}]"#, focus: focus)
                    }
                    try show("0:01", label)
                    _ = stage.heard(10)
                    try show("0:02", label)
                    XCTAssertEqual(stage.posted, ["2 ValueChanged"], role)
                    XCTAssertEqual(stage.heard(10), [], role)
                    let name = try XCTUnwrap(stage.presenter.element(2)).accessibilityLabel()
                    XCTAssertEqual(name, label.isEmpty ? "0:02" : "Name, 0:02", role)
                    // A new label still is.
                    try show("0:02", #","label":"New""#)
                    XCTAssertEqual(stage.posted, ["2 TitleChanged"], role)
                    XCTAssertEqual(stage.heard(10).map { $0.prefix(5) }, focus == 2 ? ["New @"] : [], role)
                }
            }
        }
    }

    /// The ids of a list of elements that assistive technology gets.
    private func ids(_ elements: [Any]?) -> [UInt32]? {
        (elements as? [SemanticTreeElement])?.map(\.node.id)
    }

    func testCellsHaveHeaders() throws {
        // The same with and without saying where each cell is.
        for placed in [true, false] {
            let stage = Stage()
            func cell(_ id: Int, _ role: String, _ row: Int, _ col: Int) -> String {
                #"{"id":\#(id),"role":"\#(role)","label":"\#(id)"\#(placed ? #","row":\#(row),"col":\#(col)"# : "")}"#
            }
            let cells = [cell(11, "columnheader", 0, 0), cell(12, "columnheader", 0, 1), cell(21, "rowheader", 1, 0),
                         cell(22, "gridcell", 1, 1), cell(31, "rowheader", 2, 0), cell(32, "gridcell", 2, 1)]
            try stage.show(nodes: #"[{"id":1,"role":"grid","children":[10,20,30],"rows":3,"cols":2},{"id":10,"role":"row","children":[11,12]},{"id":20,"role":"row","children":[21,22]},{"id":30,"role":"row","children":[31,32]},\#(cells.joined(separator: ","))]"#, focus: 22)
            func element(_ id: UInt32) throws -> SemanticTreeElement { try XCTUnwrap(stage.presenter.element(id)) }
            let columns = #selector(SemanticTreeElement.accessibilityColumnHeaderUIElements)
            let rows = #selector(SemanticTreeElement.accessibilityRowHeaderUIElements)
            XCTAssertEqual(ids(try element(1).accessibilityColumnHeaderUIElements()), [11, 12])
            XCTAssertEqual(ids(try element(1).accessibilityRowHeaderUIElements()), [21, 31])
            XCTAssertEqual(ids(try element(32).accessibilityColumnHeaderUIElements()), [12])
            XCTAssertEqual(ids(try element(32).accessibilityRowHeaderUIElements()), [31])
            XCTAssertEqual(ids(try element(31).accessibilityColumnHeaderUIElements()), [11])
            XCTAssertTrue(try element(32).isAccessibilitySelectorAllowed(columns))
            XCTAssertTrue(try element(32).isAccessibilitySelectorAllowed(rows))
            // No header is its own, and rows have none.
            XCTAssertFalse(try element(31).isAccessibilitySelectorAllowed(rows))
            XCTAssertFalse(try element(12).isAccessibilitySelectorAllowed(columns))
            XCTAssertFalse(try element(12).isAccessibilitySelectorAllowed(rows))
            XCTAssertFalse(try element(30).isAccessibilitySelectorAllowed(columns))
            XCTAssertEqual(try element(32).accessibilityRowIndexRange(), NSRange(location: 2, length: 1))
            XCTAssertEqual(try element(32).accessibilityColumnIndexRange(), NSRange(location: 1, length: 1))
            XCTAssertIdentical(try element(1).accessibilityCell(forColumn: 1, row: 2) as? SemanticTreeElement, try element(32))
            XCTAssertNil(try element(1).accessibilityCell(forColumn: 2, row: 2))
        }
    }

    func testHeadersFollowTheTable() throws {
        // A long table that has scrolled, two header rows, and a table in a cell.
        let stage = Stage()
        func show(_ rows: String) throws {
            try stage.show(nodes: #"[{"id":1,"role":"table","children":[\#(rows)],"rows":50001},{"id":2,"role":"rowgroup","children":[10,20]},{"id":10,"role":"row","children":[11,12]},{"id":11,"role":"columnheader"},{"id":12,"role":"columnheader"},{"id":20,"role":"row","children":[21,22]},{"id":21,"role":"columnheader"},{"id":22,"role":"columnheader"},{"id":30,"role":"row","children":[31,32],"row":900},{"id":31,"role":"cell"},{"id":32,"role":"cell","children":[40]},{"id":40,"role":"table","children":[41]},{"id":41,"role":"row","children":[42]},{"id":42,"role":"cell"}]"#, focus: 1)
        }
        func element(_ id: UInt32) throws -> SemanticTreeElement { try XCTUnwrap(stage.presenter.element(id)) }
        try show("2,30")
        XCTAssertEqual(ids(try element(32).accessibilityColumnHeaderUIElements()), [12, 22])
        XCTAssertEqual(try element(32).accessibilityRowIndexRange().location, 900)
        XCTAssertEqual(ids(try element(42).accessibilityColumnHeaderUIElements()), [])
        XCTAssertEqual(ids(try element(1).accessibilityRowHeaderUIElements()), [])
        try show("30")
        XCTAssertEqual(ids(try element(32).accessibilityColumnHeaderUIElements()), [])
        XCTAssertFalse(try element(32).isAccessibilitySelectorAllowed(#selector(SemanticTreeElement.accessibilityColumnHeaderUIElements)))
    }

    func testACellComesWithItsNewHeaders() throws {
        let stage = Stage()
        stage.listen()
        func show(_ focus: UInt32, first: Int = 1, email: String = "Email") throws -> [String] {
            let rows = [first, first + 1].map { row in
                #"{"id":\#(row)0,"role":"row","row":\#(row),"children":[\#(row)1,\#(row)2,\#(row)3]},{"id":\#(row)1,"role":"rowheader","label":"Name \#(row)"},{"id":\#(row)2,"role":"gridcell","label":"Mail \#(row)"},{"id":\#(row)3,"role":"gridcell","label":"City \#(row)","description":"Capital"}"#
            }
            // A header's text can be inside it.
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,9]},{"id":9,"role":"button","label":"Close"},{"id":2,"role":"grid","rows":9,"cols":3,"children":[3,\#(first)0,\#(first + 1)0]},{"id":3,"role":"row","row":0,"children":[4,5,6]},{"id":4,"role":"columnheader","label":"Name"},{"id":5,"role":"columnheader","children":[7]},{"id":7,"role":"text","value":"\#(email)"},{"id":6,"role":"columnheader","label":"City"},\#(rows.joined(separator: ","))]"#, focus: Int(focus))
            return try content(focus)
        }
        func content(_ id: UInt32) throws -> [String] {
            try XCTUnwrap(stage.presenter.element(id)).accessibilityCustomContent.map(\.value)
        }
        XCTAssertEqual(try show(12), ["Email, Name 1"])
        XCTAssertEqual(try show(13), ["City", "Capital"])
        stage.wait(0.6)
        XCTAssertEqual(try show(23), ["Name 2", "Capital"])
        // Nothing else has them, and they stay for a second after the last move.
        XCTAssertEqual(try content(12), [])
        stage.wait(0.6)
        XCTAssertEqual(try show(23), ["Name 2", "Capital"])
        stage.wait(0.5)
        XCTAssertEqual(try show(23), ["Capital"])
        // A header isn't its own.
        XCTAssertEqual(try show(21), ["Name"])
        XCTAssertEqual(try show(11), [])
        XCTAssertEqual(try show(5), [])
        // To another row and column at once, and then the header changes.
        XCTAssertEqual(try show(22), ["Name 2"])
        XCTAssertEqual(try show(13), ["City, Name 1", "Capital"])
        XCTAssertEqual(try show(12), ["Email"])
        XCTAssertEqual(try show(12, email: "Address"), ["Address"])
        // The table scrolls, and the cell that had the focus is gone.
        XCTAssertEqual(try show(32, first: 3), ["Email, Name 3"])
        XCTAssertEqual(try show(42, first: 3), ["Name 4"])
        // Coming back is like the first time.
        XCTAssertEqual(try show(9, first: 3), [])
        XCTAssertEqual(try show(42, first: 3), ["Email, Name 4"])
        stage.focused = false
        XCTAssertEqual(try show(42, first: 3), ["Email, Name 4"])
        stage.focused = true
        XCTAssertEqual(try show(43, first: 3), ["City, Name 4", "Capital"])
    }

    func testATableOfNamedRowsIsAnOutline() throws {
        for named in [true, false] {
            let stage = Stage()
            stage.listen()
            func show(_ current: Int, focus: Int? = nil) throws {
                let rows = [10, 20].map { id in
                    #"{"id":\#(id),"role":"row","children":[\#(id + 1)],"selected":\#(id == current)\#(named ? #","label":"Row \#(id)""# : "")},{"id":\#(id + 1),"role":"gridcell","label":"Cell \#(id)"}"#
                }
                try stage.show(nodes: #"[{"id":1,"role":"grid","children":[2,10,20],"rows":3,"cols":1},{"id":2,"role":"row","children":[3]},{"id":3,"role":"columnheader","label":"Name"},\#(rows.joined(separator: ","))]"#, focus: focus ?? current)
            }
            func element(_ id: UInt32) throws -> SemanticTreeElement { try XCTUnwrap(stage.presenter.element(id)) }
            try show(10)
            XCTAssertEqual(try element(1).accessibilityRole(), named ? .outline : .table)
            XCTAssertEqual(try element(10).accessibilityRole(), .row)
            XCTAssertEqual(try element(10).accessibilitySubrole(), .tableRow)
            // The cells stay in the row, with their headers.
            XCTAssertEqual(ids(try element(10).accessibilityChildren()), [11])
            XCTAssertEqual(ids(try element(11).accessibilityColumnHeaderUIElements()), [3])
            XCTAssertIdentical(try element(1).accessibilityCell(forColumn: 0, row: 2) as? SemanticTreeElement, try element(21))
            // The focus says which row it is, so the selection doesn't have to.
            try show(20)
            XCTAssertTrue(stage.posted.contains("20 FocusedUIElementChanged"))
            XCTAssertEqual(stage.posted.contains("1 SelectedRowsChanged"), !named)
            XCTAssertEqual(ids(try element(1).accessibilitySelectedRows()), [20])
            // The row with the focus stays, and another one is selected.
            try show(10, focus: 20)
            XCTAssertTrue(stage.posted.contains("1 SelectedRowsChanged"))
        }
    }

    /// VoiceOver only says that a row opens or closes if it's directly in the outline.
    func testNestedRowsAreLikeAFlatList() throws {
        for grouped in [false, true] {
            let stage = Stage()
            stage.listen()
            func show(open: Bool, current: Int) throws {
                let inside = !open ? "" : grouped ? "9" : "4,5"
                let more = !open ? "" : #",{"id":4,"role":"treeitem","label":"button","selected":\#(current == 4)},{"id":5,"role":"treeitem","label":"menu"}"#
                    + (grouped ? #",{"id":9,"role":"group","children":[4,5]}"# : "")
                try stage.show(nodes: #"[{"id":1,"role":"tree","label":"Files","children":[2,7]},{"id":2,"role":"treeitem","label":"src","expanded":true,"pos":1,"size":2,"children":[3,6,8]},{"id":3,"role":"treeitem","label":"components","expanded":\#(open),"selected":\#(current == 3),"pos":1,"size":2,"children":[\#(inside)]},{"id":6,"role":"treeitem","label":"app","pos":2,"size":2},{"id":7,"role":"treeitem","label":"README","pos":2,"size":2},{"id":8,"role":"button","label":"Delete"}\#(more)]"#, focus: current)
            }
            func element(_ id: UInt32) throws -> SemanticTreeElement { try XCTUnwrap(stage.presenter.element(id)) }
            try show(open: false, current: 3)
            XCTAssertEqual(ids(try element(1).accessibilityChildren()), [2, 3, 6, 7])
            XCTAssertEqual(ids(try element(1).accessibilityRows()), [2, 3, 6, 7])
            XCTAssertEqual(ids(try element(2).accessibilityChildren()), [8])
            XCTAssertIdentical(try element(3).accessibilityParent() as? SemanticTreeElement, try element(1))
            XCTAssertIdentical(try element(8).accessibilityParent() as? SemanticTreeElement, try element(2))
            try show(open: true, current: 3)
            XCTAssertTrue(stage.posted.contains("3 RowExpanded"))
            XCTAssertEqual(ids(try element(1).accessibilityChildren()), [2, 3, 4, 5, 6, 7])
            XCTAssertEqual(ids(try element(3).accessibilityChildren()), [])
            XCTAssertEqual(ids(try element(3).accessibilityDisclosedRows() as? [Any]), [4, 5])
            XCTAssertIdentical(try element(4).accessibilityParent() as? SemanticTreeElement, try element(1))
            XCTAssertIdentical(try element(4).accessibilityDisclosedByRow() as? SemanticTreeElement, try element(3))
            XCTAssertEqual(try [2, 3, 4, 7].map { try element($0).accessibilityDisclosureLevel() }, [0, 1, 2, 0])
            // The program doesn't say how deep they are, and they still do.
            XCTAssertTrue(try element(4).isAccessibilitySelectorAllowed(#selector(SemanticTreeElement.accessibilityDisclosureLevel)))
            XCTAssertEqual(try [2, 3, 4, 5, 6, 7].map { try element($0).accessibilityIndex() }, [0, 1, 2, 3, 4, 5])
            // The outline's selection changes, and not the folder's.
            try show(open: true, current: 4)
            XCTAssertTrue(stage.posted.contains("1 SelectedRowsChanged"))
            XCTAssertFalse(stage.posted.contains("2 SelectedChildrenChanged"))
            XCTAssertFalse(stage.posted.contains("3 SelectedChildrenChanged"))
            try show(open: false, current: 3)
            XCTAssertTrue(stage.posted.contains("3 RowCollapsed"))
        }
    }

    /// A button that shows or hides something says so, as in browsers.
    func testAnythingCanOpenAndClose() throws {
        for (role, opened, closed) in [("button", "ExpandedChanged", "ExpandedChanged"), ("treeitem", "RowExpanded", "RowCollapsed"), ("row", "RowExpanded", "RowCollapsed")] {
            let stage = Stage()
            stage.listen()
            func show(_ expanded: String) throws -> [String] {
                try stage.show(nodes: #"[{"id":1,"role":"group","children":[2]},{"id":2,"role":"\#(role)","label":"Details"\#(expanded)}]"#, focus: 2)
                return stage.posted.filter { $0.contains("xpanded") || $0.contains("ollapsed") }
            }
            XCTAssertEqual(try show(#","expanded":false"#), [])
            XCTAssertEqual(try show(#","expanded":true"#), ["2 \(opened)"])
            XCTAssertEqual(try show(#","expanded":true"#), [])
            XCTAssertEqual(try show(#","expanded":false"#), ["2 \(closed)"])
            // Now it's a button that doesn't open anything.
            XCTAssertEqual(try show(""), [])
        }
    }

    func testOpeningAndClosingIsSaid() throws {
        let opened = SemanticWords.state("expanded"), closed = SemanticWords.state("collapsed")
        for (role, value, isSaid) in [("button", "", true), ("link", "", true), ("treeitem", "", false), ("row", "", false), ("combobox", #","value":"b""#, false)] {
            let stage = Stage()
            stage.listen()
            func said(_ expanded: Bool, status: String = "Ready", focus: Int = 2) throws -> [String] {
                _ = stage.heard(5)
                try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3,4]},{"id":2,"role":"\#(role)","label":"Details","expanded":\#(expanded)\#(value)},{"id":3,"role":"button","label":"Other"},{"id":4,"role":"status","label":"\#(status)"}]"#, focus: focus)
                return stage.spoken()
            }
            _ = try said(false)
            XCTAssertEqual(try said(true), isSaid ? [opened] : [], role)
            XCTAssertEqual(try said(true), [], role)
            // VoiceOver only says the last of two, so it's all in one.
            XCTAssertEqual(try said(false, status: "Closed"), isSaid ? ["\(closed), Closed"] : ["Closed"], role)
            // Not one that the user isn't at.
            _ = try said(false, status: "Closed", focus: 3)
            XCTAssertFalse(try said(true, status: "Closed", focus: 3).contains { $0.contains(opened) }, role)
        }
    }

    func testOutlineRowsSayWhichOneTheyAre() throws {
        let stage = Stage()
        func places(_ nodes: String) throws -> [[String]] {
            try stage.show(nodes: "[\(nodes)]", focus: 1)
            return try [2, 3, 4, 5].map { try XCTUnwrap(stage.presenter.element($0)).accessibilityCustomContent.map(\.value) }
        }
        // Rows inside rows, with the places that the program sends.
        XCTAssertEqual(
            try places(#"{"id":1,"role":"tree","children":[2,5]},{"id":2,"role":"treeitem","pos":1,"size":2,"children":[3,4]},{"id":3,"role":"treeitem","pos":7,"size":90},{"id":4,"role":"treeitem","pos":8,"size":90,"description":"modified"},{"id":5,"role":"treeitem","pos":2,"size":2}"#),
            [["1 of 2"], ["7 of 90"], ["modified", "8 of 90"], ["2 of 2"]])
        // Without them they're counted, the same way in a flat list.
        let counted = [["1 of 2"], ["1 of 2"], ["2 of 2"], ["2 of 2"]]
        XCTAssertEqual(try places(#"{"id":1,"role":"tree","children":[2,5]},{"id":2,"role":"treeitem","children":[3,4]},{"id":3,"role":"treeitem"},{"id":4,"role":"treeitem"},{"id":5,"role":"treeitem"}"#), counted)
        XCTAssertEqual(try places(#"{"id":1,"role":"tree","children":[2,3,4,5]},{"id":2,"role":"treeitem","level":1},{"id":3,"role":"treeitem","level":2},{"id":4,"role":"treeitem","level":2},{"id":5,"role":"treeitem","level":1}"#), counted)
    }

    func testMenuItemsHaveAMarkIfTheyCanBeChecked() throws {
        let attribute = NSAccessibility.Attribute(rawValue: "AXMenuItemMarkChar")
        let stage = Stage()
        func mark(_ role: String, _ checked: String) throws -> String? {
            try stage.show(nodes: #"[{"id":1,"role":"menu","children":[2]},{"id":2,"role":"\#(role)","label":"Word Wrap"\#(checked)}]"#, focus: 2)
            let item = try XCTUnwrap(stage.presenter.element(2))
            let value = item.accessibilityAttributeValue(attribute) as? String
            XCTAssertEqual(item.accessibilityAttributeNames().contains(attribute), value != nil, role)
            return value
        }
        for role in ["menuitemcheckbox", "menuitemradio"] {
            XCTAssertEqual(try mark(role, #","checked":true"#), "✓", role)
            XCTAssertEqual(try mark(role, #","checked":false"#), "", role)
        }
        XCTAssertEqual(try mark("menuitemcheckbox", #","checked":"mixed""#), "-")
        // Others have none: an ordinary item, and what isn't in a menu.
        XCTAssertNil(try mark("menuitem", ""))
        XCTAssertNil(try mark("checkbox", #","checked":true"#))
    }

    func testOnlyWhatHasASetterIsSettable() throws {
        let stage = Stage()
        func settable(_ fields: String) throws -> [Bool] {
            try stage.show(nodes: #"[{"id":1,"role":"treeitem","label":"src"\#(fields)}]"#, focus: 1)
            let element = try XCTUnwrap(stage.presenter.element(1))
            return ["AXFocused", "AXTitle", "AXNoSuchThing", "AXValue", "AXExpanded", "AXDisclosing"].map {
                element.accessibilityIsAttributeSettable(.init(rawValue: $0))
            }
        }
        XCTAssertEqual(try settable(""), [true, false, false, false, false, false])
        XCTAssertEqual(try settable(#","expanded":false,"actions":["expand"]"#), [true, false, false, false, true, true])
        XCTAssertEqual(try settable(#","actions":["set_value"]"#), [true, false, false, true, false, false])
    }

    func testAClosedMenuOnlyMovesTheFocus() throws {
        let stage = Stage()
        stage.listen()
        func layoutChanges(_ open: Bool, _ focus: Int, more: Bool = false) throws -> Bool {
            let menu = #",{"id":3,"role":"menu","label":"File","children":[4,5]},{"id":4,"role":"menuitem","label":"Open"},{"id":5,"role":"menuitem","label":"Rename"}"#
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2\#(open ? ",3" : "")\#(more ? ",6" : "")]},{"id":2,"role":"menuitem","label":"File"}\#(open ? menu : "")\#(more ? #",{"id":6,"role":"button","label":"New"}"# : "")]"#, focus: focus)
            return stage.posted.contains("view LayoutChanged")
        }
        XCTAssertTrue(try layoutChanges(false, 2), "the first tree")
        XCTAssertTrue(try layoutChanges(true, 4), "the menu opens")
        XCTAssertFalse(try layoutChanges(true, 5))
        XCTAssertFalse(try layoutChanges(false, 2), "what had the focus is gone")
        XCTAssertTrue(stage.posted.contains("2 FocusedUIElementChanged"))
        XCTAssertTrue(stage.posted.contains("5 UIElementDestroyed"))
        // The menu goes while the focus is outside of it, or something new comes.
        XCTAssertTrue(try layoutChanges(true, 2))
        XCTAssertTrue(try layoutChanges(false, 2))
        XCTAssertTrue(try layoutChanges(false, 2, more: true))
        // Nobody hears of the focus in a terminal that isn't in use.
        XCTAssertTrue(try layoutChanges(true, 5))
        stage.focused = false
        XCTAssertTrue(try layoutChanges(false, 2))
    }

    func testErrorsAndBusyStatesAreReported() throws {
        let invalid = NSAccessibility.Attribute(rawValue: "AXInvalid"), busy = NSAccessibility.Attribute(rawValue: "AXElementBusy")
        let multiselectable = NSAccessibility.Attribute(rawValue: "AXIsMultiSelectable")
        let stage = Stage()
        stage.listen()
        /// Shows them, and returns which element had which of the two changes.
        func show(field: String = "", list: String = "") throws -> [String] {
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"textbox","label":"Port","value":"80a"\#(field)},{"id":3,"role":"listbox","label":"Hosts"\#(list)}]"#, focus: 2)
            return stage.posted.filter { $0.contains("Invalid") || $0.contains("Busy") }
        }
        func value(_ id: UInt32, _ attribute: NSAccessibility.Attribute) throws -> Any? {
            let element = try XCTUnwrap(stage.presenter.element(id)), value = element.accessibilityAttributeValue(attribute)
            XCTAssertEqual(element.accessibilityAttributeNames().contains(attribute), value != nil, "\(id) \(attribute.rawValue)")
            return value
        }
        XCTAssertEqual(try show(), [])
        for id: UInt32 in [2, 3] {
            XCTAssertEqual(try value(id, invalid) as? String, "false")
            XCTAssertEqual(try value(id, busy) as? Bool, false)
        }
        // Only something with rows can have several of them selected.
        XCTAssertEqual(try value(3, multiselectable) as? Bool, false)
        XCTAssertNil(try value(2, multiselectable))

        XCTAssertEqual(try show(field: #","invalid":true"#), ["2 InvalidStatusChanged"])
        XCTAssertEqual(try value(2, invalid) as? String, "true")
        XCTAssertEqual(try value(3, invalid) as? String, "false")
        // It's still invalid, which isn't news.
        XCTAssertEqual(try show(field: #","invalid":true"#, list: #","busy":true,"multiselectable":true"#), ["3 ElementBusyChanged"])
        XCTAssertEqual(try value(3, busy) as? Bool, true)
        XCTAssertEqual(try value(2, busy) as? Bool, false)
        XCTAssertEqual(try value(3, multiselectable) as? Bool, true)

        XCTAssertEqual(try show().sorted(), ["2 InvalidStatusChanged", "3 ElementBusyChanged"])
        XCTAssertEqual(try value(2, invalid) as? String, "false")
        XCTAssertEqual(try value(3, busy) as? Bool, false)
        XCTAssertEqual(try value(3, multiselectable) as? Bool, false)
    }

    func testNumbersToSetAreNotPercentages() throws {
        let stage = Stage()
        func said(_ role: String, _ num: String, _ fields: String = "") throws -> String? {
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2]},{"id":2,"role":"\#(role)","label":"Hours","num":\#(num),"min":-10,"max":20000\#(fields)}]"#, focus: 2)
            let element = try XCTUnwrap(stage.presenter.element(2))
            // The number and its limits are there too, whatever the text is.
            XCTAssertEqual((element.accessibilityValue() as? NSNumber)?.doubleValue, Double(num), role)
            XCTAssertEqual((element.accessibilityMinValue() as? NSNumber)?.doubleValue, -10, role)
            XCTAssertEqual((element.accessibilityMaxValue() as? NSNumber)?.doubleValue, 20000, role)
            return element.accessibilityValueDescription()
        }
        for role in ["spinbutton", "slider"] {
            for number in ["7", "0", "-5", "2.5", "12000"] {
                XCTAssertEqual(try said(role, number), number, role)
            }
            XCTAssertEqual(try said(role, "7.0"), "7", role)
            XCTAssertEqual(try said(role, "0.30000000000000004"), "0.3", role)
            XCTAssertEqual(try said(role, "7", #","value":"7 in the morning""#), "7 in the morning", role)
        }
        for role in ["progressbar", "meter"] {
            XCTAssertNil(try said(role, "3"), role)
            XCTAssertEqual(try said(role, "3", #","value":"3 of 10 files""#), "3 of 10 files", role)
        }
    }

    /// VoiceOver heeds neither the attributes nor the notifications, so the words are
    /// in the content, and are announced for the element that the user is in.
    func testErrorsAndBusyStatesAreSaid() throws {
        let invalid = SemanticWords.invalid, busy = SemanticWords.busy
        let stage = Stage()
        stage.listen()
        func said(_ fields: String = "", status: String = "Ready", focus: Int = 2) throws -> [String] {
            _ = stage.heard(5)
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3,4]},{"id":2,"role":"textbox","label":"Port","description":"A number"\#(fields)},{"id":3,"role":"button","label":"Other","invalid":true},{"id":4,"role":"status","label":"\#(status)"}]"#, focus: focus)
            return stage.spoken()
        }
        func content() throws -> [String] { try XCTUnwrap(stage.presenter.element(2)).accessibilityCustomContent.map(\.value) }
        let both = #","invalid":true,"busy":true"#

        _ = try said()
        XCTAssertEqual(try content(), ["A number"])
        XCTAssertEqual(try said(both), ["\(invalid), \(busy)"])
        XCTAssertEqual(try content(), [invalid, busy, "A number"])
        // Nothing is said when it ends.
        XCTAssertEqual(try said(), [])
        XCTAssertEqual(try content(), ["A number"])

        XCTAssertEqual(try said(#","invalid":true"#), [invalid])
        XCTAssertEqual(try said(#","invalid":true"#), [])
        XCTAssertEqual(try said(both), [busy])
        XCTAssertEqual(try said(), [])
        // VoiceOver only says the last of two, so it's all in one.
        XCTAssertEqual(try said(#","invalid":true"#, status: "Not connected: 2 to fix"), ["\(invalid), Not connected: 2 to fix"])
        // Where the focus moves to, the content says it.
        XCTAssertFalse(try said(focus: 3).contains { $0.contains(invalid) })
    }

    func testAStatusWaitsForTheFocusToMove() throws {
        let stage = Stage()
        stage.listen()
        func show(_ focus: Int, _ text: String, role: String = "status", menu: String = "File") throws -> [String] {
            let before = stage.spoken().count
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3,5]},{"id":2,"role":"button","label":"Actions"},{"id":3,"role":"menu","label":"\#(menu)","children":[4,6]},{"id":4,"role":"menuitem","label":"Open"},{"id":5,"role":"\#(role)","label":"\#(text)"},{"id":6,"role":"menuitem","label":"Save"}]"#, focus: focus)
            return Array(stage.spoken().dropFirst(before))
        }
        func wait(_ seconds: TimeInterval = 1) -> [String] {
            let before = stage.spoken().count
            stage.wait(seconds)
            return Array(stage.spoken().dropFirst(before))
        }
        _ = try show(2, "Ready")
        _ = wait()
        // After what has the focus now, and once.
        XCTAssertEqual(try show(4, "Ready"), [])
        XCTAssertEqual(wait(), ["File"])
        XCTAssertEqual(try show(2, "Opened"), [])
        XCTAssertEqual(wait(), ["Opened"])
        XCTAssertEqual(wait(), [])
        // In one with the name of the place, as VoiceOver only says the last of two.
        XCTAssertEqual(try show(4, "Choose"), [])
        XCTAssertEqual(wait(), ["File, Choose"])
        // Without a move it's said right away.
        XCTAssertEqual(try show(4, "Hurry"), ["Hurry"])
        XCTAssertEqual(wait(), [])
        // If the focus moves on, it waits again and isn't lost.
        XCTAssertEqual(try show(6, "Two left"), [])
        XCTAssertEqual(wait(0.1), [])
        XCTAssertEqual(try show(4, "Two left"), [])
        XCTAssertEqual(wait(0.1), [])
        XCTAssertEqual(wait(), ["Two left"])
        // One that has changed since isn't said, not even if it changes back.
        XCTAssertEqual(try show(6, "Saving"), [])
        XCTAssertEqual(try show(6, "Saved"), [])
        XCTAssertEqual(wait(), ["Saved"])
        XCTAssertEqual(try show(6, "Saving"), ["Saving"])
        XCTAssertEqual(wait(), [])
        // Nor is an alert lost.
        _ = try show(4, "Fine", role: "alert")
        _ = wait()
        XCTAssertEqual(try show(6, "Failed", role: "alert"), [])
        XCTAssertEqual(wait(), ["Failed"])
    }

    /// What a program starts with isn't news, a change inside two live regions is
    /// said once, and one that comes with a focus move waits for it, even an alert.
    func testLiveRegions() throws {
        let stage = Stage()
        stage.listen()
        func said(_ line: String, _ upload: String, _ alert: String, focus: Int = 2) throws -> [String] {
            _ = stage.heard(5)
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3,4,7]},{"id":2,"role":"button","label":"Birch"},{"id":3,"role":"button","label":"Cedar"},{"id":4,"role":"log","live":"polite","children":[5,6]},{"id":5,"role":"text","label":"\#(line)"},{"id":6,"role":"text","live":"assertive","label":"\#(upload)"},{"id":7,"role":"alert","label":"\#(alert)"}]"#, focus: focus)
            return stage.spoken()
        }
        XCTAssertEqual(try said("Started", "40%", "Offline"), [])
        XCTAssertEqual(try said("Started", "50%", "Offline"), ["50%"])
        XCTAssertEqual(try said("Nearly done", "50%", "Offline"), ["Nearly done"])
        XCTAssertEqual(try said("Nearly done", "50%", "Online", focus: 3), [])
        stage.wait(0.2)
        XCTAssertEqual(stage.spoken(), ["Online"])
        XCTAssertEqual(try said("Nearly done", "50%", "Offline", focus: 3), ["Offline"])
        // If the focus moves on before then, it isn't lost, and it's said once.
        XCTAssertEqual(try said("Done", "50%", "Offline"), [])
        try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3,4]},{"id":2,"role":"button","label":"Birch"},{"id":3,"role":"button","label":"Cedar"},{"id":4,"role":"log","live":"polite","children":[5]},{"id":5,"role":"text","label":"Done"}]"#, focus: 3)
        stage.wait(5)
        XCTAssertEqual(stage.spoken(), ["Done"])
    }

    /// VoiceOver doesn't say the name of what's around the element that gets the focus.
    func testNamedPlacesAreSaidOnTheWayIn() throws {
        for role in ["group", "figure", "tabpanel"] {
            let stage = Stage()
            stage.listen()
            func said(_ focus: Int) throws -> [String] {
                _ = stage.heard(5)
                try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"button","label":"Start"},{"id":3,"role":"\#(role)","label":"Visitors","children":[4]},{"id":4,"role":"list","children":[5,6]},{"id":5,"role":"listitem","label":"Monday"},{"id":6,"role":"listitem","label":"Tuesday"}]"#, focus: focus)
                stage.wait(2)
                return stage.spoken()
            }
            XCTAssertEqual(try said(2), [], role)
            XCTAssertEqual(try said(5), ["Visitors"], role)
            XCTAssertEqual(try said(6), [], role)
        }
    }

    /// VoiceOver only says the last of several at once.
    func testWhatComesAtOnceIsOneAnnouncement() throws {
        let stage = Stage()
        stage.listen()
        func said(_ count: String, _ state: String = "Ready", asks: [(String, Bool)] = [], checked: Bool = false, focus: Int = 2, role: String = "status") throws -> [String] {
            _ = stage.heard(5)
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3,4,5]},{"id":2,"role":"checkbox","label":"Basil","checked":\#(checked)},{"id":3,"role":"status","label":"\#(count)"},{"id":4,"role":"\#(role)","label":"\#(state)"},{"id":5,"role":"button","label":"Other"}]"#, focus: focus, asks: asks)
            return stage.spoken()
        }
        func later() -> [String] {
            stage.wait(1)
            return stage.spoken()
        }
        // What a program says as it starts comes after what has the focus.
        XCTAssertEqual(try said("0 packed", asks: [("Welcome", false)]), [])
        XCTAssertEqual(later(), ["Welcome"])
        XCTAssertEqual(try said("1 packed", "Saved", asks: [("Synced", false), ("Shared", false)]), ["1 packed, Saved, Synced, Shared"])
        XCTAssertFalse(stage.urgent)
        // It's urgent if any of it is, and the same words are said once.
        XCTAssertEqual(try said("2 packed", "Lost", asks: [("Lost", false)], role: "alert"), ["2 packed, Lost"])
        XCTAssertTrue(stage.urgent)
        XCTAssertEqual(try said("2 packed", "Found", asks: [("Hurry", true)]), ["Found, Hurry"])
        XCTAssertTrue(stage.urgent)
        // All of it waits for "checked", and for an element that gets the focus.
        XCTAssertEqual(try said("3 packed", "Full", asks: [("Synced", false)], checked: true), [])
        XCTAssertEqual(later(), ["3 packed, Full, Synced"])
        XCTAssertEqual(try said("4 packed", "Full", asks: [("Hurry", true)], checked: true, focus: 5), [])
        XCTAssertEqual(later(), ["4 packed, Hurry"])
        XCTAssertFalse(stage.urgent)
        // Programs send an announcement on its own, and the tree that it belongs to right after.
        _ = try said("4 packed", "Full", checked: true)
        XCTAssertEqual(try said("4 packed", "Full", asks: [("Synced", false)], checked: true), [])
        stage.wait(0.02)
        try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3,4]},{"id":2,"role":"checkbox","label":"Basil","checked":false},{"id":3,"role":"status","label":"5 packed"},{"id":4,"role":"status","label":"Full"}]"#, focus: 2)
        XCTAssertEqual(stage.spoken(), [])
        XCTAssertEqual(later(), ["5 packed, Synced"])
        // It's said soon if no tree comes.
        XCTAssertEqual(try said("5 packed", "Full", asks: [("Saved", false)]), [])
        stage.wait(0.06)
        XCTAssertEqual(stage.spoken(), ["Saved"])
    }

    /// §12.7. The latest text is always said.
    func testLiveRegionsThatChangeAllTheTimeAreLimited() throws {
        let stage = Stage()
        stage.listen()
        func show(_ percent: Int) throws {
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"button","label":"Stop"},{"id":3,"role":"status","label":"\#(percent)%"}]"#, focus: 2)
        }
        try show(0)
        _ = stage.heard(5)
        for percent in 1...60 {
            try show(percent)
            stage.wait(0.05)
        }
        stage.wait(5)
        // Three seconds.
        XCTAssertTrue((9...14).contains(stage.spoken().count))
        XCTAssertEqual(stage.spoken().last, "60%")
    }

    /// The latest of a burst comes once the second is over, even if the ones before
    /// it were taken long ago.
    func testTheLastAnnouncementOfABurstIsNotLost() {
        let session = SemanticTreeSession()
        var time = 100.0, polls: [TimeInterval] = [], said: [String] = []
        session.now = { time }
        session.makeKey = { SemanticTreeSessionKey(parts: [12345, 54321, 33333]) }
        session.schedule = { polls.append(time + $0) }
        session.changed = { said += $1.map(\.text) }
        func announce(_ text: String) {
            session.receive("t=announce:k=\(exampleKey);\(Data(#"{"text":"\#(text)"}"#.utf8).base64EncodedString())", hold: false, cursorRow: 0)
        }
        func wait(_ seconds: TimeInterval) {
            let end = time + seconds
            while let next = polls.min(), next <= end {
                polls.removeAll { $0 == next }
                time = next
                session.poll()
            }
            time = end
        }
        session.setMode(SemanticTreeSession.sessionMode, on: true, alternateScreen: false)
        for text in 1...7 { announce("\(text)") }
        XCTAssertEqual(said, ["1", "2", "3", "4"])
        wait(0.5)
        XCTAssertEqual(said.count, 4)
        wait(0.6)
        XCTAssertEqual(said, ["1", "2", "3", "4", "7"])
        wait(5)
        XCTAssertEqual(said.count, 5)
        announce("8")
        XCTAssertEqual(said.last, "8")
        // Not from a program that has gone.
        for text in 1...7 { announce("\(text)") }
        session.end()
        said = []
        wait(5)
        XCTAssertEqual(said, [])
    }

    /// What's wrong is in the description, which can come from another node.
    func testTheMessageComesWithTheError() throws {
        let invalid = SemanticWords.invalid
        let stage = Stage()
        stage.listen()
        func said(_ message: String?, by other: Bool = false, alert: String = "", hint: String = "") throws -> [String] {
            _ = stage.heard(5)
            let text = message ?? hint
            let described = other ? #""described_by":[3]"# : #""description":"\#(text)""#
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3,4]},{"id":2,"role":"textbox","label":"Port","invalid":\#(message != nil),\#(described)},{"id":3,"role":"text","label":"\#(text)"},{"id":4,"role":"alert","label":"\#(alert)"}]"#, focus: 2)
            return stage.spoken()
        }
        for other in [false, true] {
            _ = try said(nil, by: other)
            XCTAssertEqual(try said("Not a number", by: other), ["\(invalid), Not a number"])
            XCTAssertEqual(try said("Not a number", by: other), [])
            // The user tried again, and it's something else.
            XCTAssertEqual(try said("Too high", by: other), ["Too high"])
            XCTAssertEqual(try said(nil, by: other), [])
            // An alert says it as well.
            XCTAssertEqual(try said("Too low", by: other, alert: "Port: Too low"), ["\(invalid), Port: Too low"])
            XCTAssertEqual(try said(nil, by: other), [])
        }
        // A hint isn't what's wrong.
        XCTAssertEqual(try said(nil, hint: "A number"), [])
        XCTAssertEqual(try said("A number"), [invalid])
    }

    /// The platform's value is the state or the level of these.
    func testAValueBesideAStateIsInTheContent() throws {
        let stage = Stage()
        func content(_ fields: String) throws -> [String] {
            try stage.show(nodes: #"[{"id":1,"label":"Wrap",\#(fields)}]"#, focus: 1)
            return try XCTUnwrap(stage.presenter.element(1)).accessibilityCustomContent.map(\.value)
        }
        for fields in [#""role":"checkbox","checked":true"#, #""role":"button","pressed":false"#, #""role":"tab","selected":true"#, #""role":"heading","level":2"#] {
            XCTAssertEqual(try content(fields + #","value":"80 columns","description":"For text""#), ["80 columns", "For text"], fields)
            XCTAssertEqual(try content(fields + #","value":"Wrap""#), [], fields)
        }
        // The platform says it itself.
        XCTAssertEqual(try content(#""role":"textbox","value":"80 columns""#), [])
        // VoiceOver reads neither the value nor the content of a menu item.
        try stage.show(nodes: #"[{"id":1,"role":"menu","children":[2]},{"id":2,"role":"menuitemcheckbox","label":"Wrap","value":"80","description":"For text","checked":true}]"#, focus: 1)
        XCTAssertEqual(stage.presenter.element(2)?.accessibilityLabel(), "Wrap, 80, For text")
    }

    func testNamesFromOthersAreReported() throws {
        let stage = Stage()
        stage.listen()
        func show(_ name: String) throws -> Bool {
            try stage.show(nodes: #"[{"id":1,"role":"group","labelled_by":[2],"children":[2,3]},{"id":2,"role":"text","label":"\#(name)"},{"id":3,"role":"textbox","value":"","labelled_by":[2]}]"#, focus: 3)
            XCTAssertEqual(stage.presenter.element(3)?.accessibilityLabel(), name)
            XCTAssertEqual(stage.presenter.root?.accessibilityLabel(), "t, \(name)")
            return stage.posted.contains("3 TitleChanged")
        }
        XCTAssertFalse(try show("Server"))
        XCTAssertTrue(try show("Host"))
        XCTAssertFalse(try show("Host"))
    }

    /// Without this, VoiceOver doesn't follow the caret in a field that the program
    /// lets nobody else change.
    /// VoiceOver's cursor can get to text that's scrolled out of view.
    func testWhatTheCursorGetsToIsScrolledIntoView() throws {
        let stage = Stage()
        stage.listen()
        func show(_ shown: ClosedRange<Int>) throws {
            let lines = (2...4).map { #"{"id":\#($0),"role":"text","label":"Line \#($0)",\#(shown.contains($0) ? #""bounds":[0,\#($0 - shown.lowerBound),10,1]"# : #""actions":["scroll_into_view"]"#)}"# }
            try stage.show(nodes: #"[{"id":1,"role":"region","children":[2,3,4,5]},\#(lines.joined(separator: ",")),{"id":5,"role":"textbox","label":"Message","actions":["focus","set_value"]}]"#, focus: 5)
        }
        func element(_ id: UInt32) throws -> SemanticTreeElement { try XCTUnwrap(stage.presenter.element(id)) }
        let scrollToVisible = NSAccessibility.Action(rawValue: "AXScrollToVisible")
        try show(3...4)
        let above = try element(2), shown = try element(3)
        // What's in view stays where it is, and nothing gets the program's focus.
        try element(5).setAccessibilityFocused(true)
        shown.setAccessibilityFocused(true)
        above.setAccessibilityFocused(false)
        XCTAssertEqual(stage.view.performed, [])
        // VoiceOver does both as its cursor gets there, which is one landing.
        above.accessibilityPerformAction(scrollToVisible)
        above.setAccessibilityFocused(true)
        above.accessibilityPerformAction(scrollToVisible)
        XCTAssertEqual(stage.view.performed, ["2 scroll_into_view"])
        try show(2...3)
        XCTAssertTrue(try element(2) === above)
        XCTAssertTrue(stage.posted.contains("2 Moved"))
        XCTAssertFalse(stage.posted.contains("3 Moved") || stage.posted.contains("2 FocusedUIElementChanged"))
        XCTAssertEqual(stage.posted.filter { $0 == "view LayoutChanged" }.count, 1)
        // The user scrolls on by themselves, which doesn't move the cursor.
        try show(3...4)
        above.setAccessibilityFocused(true)
        XCTAssertEqual(stage.view.performed.count, 1)
        // Another visit is another landing, and so is another request later on.
        shown.setAccessibilityFocused(true)
        above.setAccessibilityFocused(true)
        XCTAssertEqual(stage.view.performed.count, 2)
        stage.wait(2)
        above.accessibilityPerformAction(scrollToVisible)
        XCTAssertEqual(stage.view.performed, Array(repeating: "2 scroll_into_view", count: 3))
    }

    /// VoiceOver goes up and down by where things are.
    func testTextOutOfViewIsAboveOrBelowTheView() throws {
        let stage = Stage()
        stage.listen()
        stage.view.screen = (60, 10)
        func text(_ id: Int, _ bounds: String?) -> String {
            #"{"id":\#(id),"role":"text","label":"Line \#(id)",\#(bounds.map { #""bounds":[\#($0)]"# } ?? #""actions":["scroll_into_view"]"#)}"#
        }
        func frames(_ ids: ClosedRange<UInt32>) throws -> [NSRect] { try ids.map { try XCTUnwrap(stage.presenter.element($0)).accessibilityFrame() } }
        // Line 7 and 8 are on the screen, near its top, and the first group isn't at all.
        func show(_ shown: [Int: String]) throws {
            try stage.show(nodes: #"[{"id":1,"role":"region","children":[2,3],"bounds":[2,1,40,4]},{"id":2,"role":"group","children":[4,5]},{"id":3,"role":"group","children":[6,7,8,9,10],"bounds":[2,1,40,4]},"#
                + (4...10).map { text($0, shown[$0]) }.joined(separator: ",") + "]", focus: 1)
        }
        try show([7: "4,1,30,1", 8: "4,4,30,1"])
        let all = try frames(4...10), area = try frames(3...3)[0]
        // Each is below the one before it, and as high and wide as a row on the screen.
        XCTAssertTrue(zip(all, all.dropFirst()).allSatisfy { $0.minY >= $1.maxY }, "\(all)")
        XCTAssertTrue(all.allSatisfy { $0.size == all[3].size && $0.minX == all[3].minX }, "\(all)")
        XCTAssertTrue(all[2].minY == area.maxY && all[5].maxY == area.minY, "\(all)")
        XCTAssertEqual(try frames(2...2)[0], all[0].union(all[1]))
        // The mouse doesn't find them there.
        XCTAssertNotEqual(stage.presenter.hitTest(NSPoint(x: all[2].midX, y: all[2].midY))?.node.id, 6)
        // VoiceOver draws its outline before the program has scrolled, so what its cursor gets
        // to is at the edge that it comes in at. That's not for long if nothing happens.
        try XCTUnwrap(stage.presenter.element(5)).setAccessibilityFocused(true)
        XCTAssertEqual(try frames(5...5)[0].maxY, area.maxY)
        stage.wait(2)
        XCTAssertEqual(try frames(4...10), all)
        // With nothing on the screen they are below the area, and not in it.
        try show([:])
        XCTAssertTrue(try frames(6...10).allSatisfy { $0.maxY <= area.minY })
        // Without the action there's no way to get there, and it has no place.
        try stage.show(nodes: #"[{"id":1,"role":"region","children":[2,3],"bounds":[2,1,40,4]},{"id":2,"role":"text","label":"Far"},\#(text(3, "4,1,30,1"))]"#, focus: 1)
        XCTAssertEqual(try frames(2...2), try frames(1...1))
    }

    func testTextOutOfViewOffersToScrollThere() throws {
        let stage = Stage()
        try stage.show(nodes: #"[{"id":1,"role":"region","children":[2,3,4]},{"id":2,"role":"text","label":"Above","actions":["scroll_into_view"]},{"id":3,"role":"text","label":"Shown"},{"id":4,"role":"button","label":"Run","actions":["click","scroll_into_view"]}]"#, focus: 4)
        let names = NSSelectorFromString("accessibilityActionNames")
        let above = try XCTUnwrap(stage.presenter.element(2)), run = try XCTUnwrap(stage.presenter.element(4))
        XCTAssertTrue(above.responds(to: names))
        XCTAssertEqual(above.accessibilityActionNames().map(\.rawValue), ["AXScrollToVisible"])
        // A button would lose its press, and VoiceOver's cursor scrolls there anyway.
        XCTAssertFalse(run.responds(to: names) || stage.presenter.element(3)?.responds(to: names) == true)
        above.accessibilityPerformAction(.press)
        XCTAssertEqual(stage.view.performed, [])
        run.setAccessibilityFocused(true)
        XCTAssertEqual(stage.view.performed, ["4 scroll_into_view"])
    }

    func testFieldsToTypeInAreSettable() throws {
        let stage = Stage()
        for (fields, settable, placeholder) in [
            (#""role":"textbox","placeholder":"Name""#, true, "Name"), (#""role":"searchbox","value":"a","placeholder":"Name""#, true, nil),
            (#""role":"textbox","readonly":true"#, false, nil), (#""role":"textbox","disabled":true"#, false, nil),
            (#""role":"combobox","value":"a""#, false, nil), (#""role":"combobox","value":"a","actions":["set_value","set_selection"]"#, true, nil),
            (#""role":"text","value":"a""#, false, nil),
        ] as [(String, Bool, String?)] {
            try stage.show(nodes: #"[{"id":1,"label":"Search",\#(fields)}]"#, focus: 1)
            let element = try XCTUnwrap(stage.presenter.element(1))
            XCTAssertEqual(element.accessibilityIsAttributeSettable(.value), settable, fields)
            XCTAssertEqual(element.accessibilityIsAttributeSettable(.selectedTextRange), settable, fields)
            XCTAssertEqual(element.accessibilityPlaceholderValue(), placeholder, fields)
        }
    }

    /// VoiceOver says neither the name nor the number of a splitter.
    func testSplittersAndScrollBarsWithANumberAreLikeSliders() throws {
        let stage = Stage()
        stage.listen()
        func show(_ role: String, _ bounds: String, _ num: String = #","num":40,"min":20,"max":80"#) throws -> SemanticTreeElement {
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2]},{"id":2,"role":"\#(role)","label":"Files","bounds":[\#(bounds)]\#(num)}]"#, focus: 2)
            return try XCTUnwrap(stage.presenter.element(2))
        }
        let orientation = #selector(NSAccessibilityElement.accessibilityOrientation)
        for (role, name) in [("separator", NSAccessibility.Role.splitter), ("scrollbar", .scrollBar)] {
            var bar = try show(role, "30,0,1,5")
            XCTAssertEqual(bar.accessibilityRole(), .slider)
            XCTAssertEqual(bar.accessibilityRoleDescription(), name.description(with: nil))
            XCTAssertEqual(bar.accessibilityLabel(), "Files")
            XCTAssertEqual(bar.accessibilityValueDescription(), "40")
            XCTAssertEqual(bar.accessibilityOrientation(), .vertical)
            XCTAssertTrue(bar.isAccessibilitySelectorAllowed(orientation))
            // It goes along with what it sets.
            _ = try show(role, "40,0,1,5", #","num":50,"min":20,"max":80"#)
            XCTAssertEqual(stage.posted.sorted(), ["2 Moved", "2 ValueChanged"])
            _ = try show(role, "40,0,1,6", #","num":50,"min":20,"max":80"#)
            XCTAssertEqual(stage.posted.sorted(), ["2 Moved", "2 Resized"])
            bar = try show(role, "0,5,20,1")
            XCTAssertEqual(bar.accessibilityOrientation(), .horizontal)
            // One that only divides.
            bar = try show(role, "0,5,20,1", "")
            XCTAssertEqual(bar.accessibilityRole(), name)
            XCTAssertNil(bar.accessibilityValueDescription())
        }
        XCTAssertFalse(try show("button", "0,5,20,1", "").isAccessibilitySelectorAllowed(orientation))
    }

    /// VoiceOver's cursor passes over a group that has a value and no name.
    func testLiveRegionsAreNamedAfterTheirText() throws {
        let stage = Stage()
        stage.listen()
        func label(_ role: String, _ fields: String) throws -> String? {
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"\#(role)",\#(fields)},{"id":3,"role":"text","label":"Oven"}]"#, focus: 1)
            return try XCTUnwrap(stage.presenter.element(2)).accessibilityLabel()
        }
        for (role, live) in [("status", ""), ("alert", ""), ("log", #","live":"polite""#), ("timer", #","live":"polite""#), ("group", #","live":"assertive""#)] {
            XCTAssertEqual(try label(role, #""label":"Ready""# + live), "Ready", role)
            XCTAssertEqual(try label(role, #""value":"Ready""# + live), "Ready", role)
            XCTAssertEqual(try label(role, #""label":"State","value":"Ready""# + live), "State, Ready", role)
            XCTAssertEqual(try label(role, #""label":"State","value":"Ready","protected":true"# + live), "State", role)
            XCTAssertEqual(try label(role, #""labelled_by":[3],"value":"Ready""# + live), "Oven, Ready", role)
            // It's announced, so it isn't a new title too.
            _ = try label(role, #""value":"Ready""# + live)
            _ = try label(role, #""value":"Done""# + live)
            XCTAssertEqual(stage.posted, ["2 ValueChanged"], role)
        }
        // A static text is read from its value, and a button only has its name.
        XCTAssertNil(try label("text", #""label":"40%","live":"polite""#))
        XCTAssertEqual(try label("button", #""label":"Stop","live":"polite""#), "Stop")
    }

    /// The time is up: the button that the user is on turns from Pause into Start.
    func testAStatusComesWithANewName() throws {
        for role in ["status", "alert"] {
            let stage = Stage()
            stage.listen()
            func show(_ name: String, _ state: String) throws {
                try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"button","label":"\#(name)"},{"id":3,"role":"\#(role)","label":"\#(state)"}]"#, focus: 2)
            }
            func heard() -> [String] { stage.heard(2).map { String($0.prefix { $0 != "@" }) } }
            try show("Pause", "")
            stage.wait(20)
            try show("Start", "Your tea is ready")
            XCTAssertEqual(heard(), ["Start, Your tea is ready "], role)
            XCTAssertEqual(stage.urgent, role == "alert")
            stage.wait(20)
            // The name can change back before it's said.
            try show("Pause", "Cold")
            try show("Start", "Cold")
            XCTAssertEqual(heard(), ["Cold "], role)
        }
    }

    /// VoiceOver would finish its hint first, which takes seconds.
    func testANewNameInterruptsAfterAKeyPress() throws {
        let stage = Stage()
        stage.listen()
        func isUrgent(_ label: String, key: Bool = true, pressed: Bool = false) throws -> Bool {
            stage.wait(10)
            if key { stage.press() }
            try stage.show(nodes: #"[{"id":1,"role":"button","label":"\#(label)","pressed":\#(pressed)}]"#, focus: 1)
            XCTAssertEqual(stage.heard(1).count, 1)
            return stage.urgent
        }
        try stage.show(nodes: #"[{"id":1,"role":"button","label":"Play","pressed":false}]"#, focus: 1)
        XCTAssertTrue(try isUrgent("Pause"))
        // One that changes by itself waits its turn, and so does one that would cut
        // off what else the key did.
        XCTAssertFalse(try isUrgent("Play", key: false))
        XCTAssertFalse(try isUrgent("Pause", pressed: true))
    }

    /// It tells people which arrow keys to press.
    func testWhatTheProgramSaysAboutOrientationComesFirst() throws {
        let orientation = #selector(NSAccessibilityElement.accessibilityOrientation)
        let stage = Stage()
        for (fields, want) in [
            (#""role":"slider","orientation":"vertical""#, .vertical), (#""role":"slider","orientation":"vertical","bounds":[0,0,20,1]"#, .vertical),
            (#""role":"slider","orientation":"horizontal","bounds":[0,0,1,9]"#, .horizontal), (#""role":"slider","bounds":[0,0,20,1]"#, .horizontal),
            (#""role":"tablist","orientation":"vertical""#, .vertical), (#""role":"listbox","orientation":"horizontal""#, .horizontal),
            (#""role":"slider""#, .unknown), (#""role":"tablist","bounds":[0,0,9,9]"#, .unknown),
            (#""role":"slider","orientation":"undefined""#, .unknown), (#""role":"slider","orientation":true"#, .unknown),
            (#""role":"button","orientation":"vertical""#, .unknown),
        ] as [(String, NSAccessibilityOrientation)] {
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2]},{"id":2,"label":"Volume",\#(fields)}]"#, focus: 1)
            let element = try XCTUnwrap(stage.presenter.element(2))
            XCTAssertEqual(element.accessibilityOrientation(), want, fields)
            XCTAssertEqual(element.isAccessibilitySelectorAllowed(orientation), want != .unknown, fields)
        }
    }

    /// As browsers say it.
    func testButtonsSayWhatTheyOpen() throws {
        let hasPopup = NSAccessibility.Attribute(rawValue: "AXHasPopup"), popupValue = NSAccessibility.Attribute(rawValue: "AXPopupValue")
        let stage = Stage()
        for (fields, role, popup) in [
            (#""role":"button","has_popup":"menu""#, .popUpButton, "menu"), (#""role":"button""#, .button, nil),
            (#""role":"button","pressed":true,"has_popup":"dialog""#, .checkBox, "dialog"),
            (#""role":"menuitem","has_popup":"menu""#, .menuItem, "menu"),
            (#""role":"button","has_popup":"tooltip""#, .button, nil), (#""role":"button","has_popup":true"#, .button, nil),
        ] as [(String, NSAccessibility.Role, String?)] {
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2]},{"id":2,"label":"Sort",\#(fields)}]"#, focus: 1)
            let element = try XCTUnwrap(stage.presenter.element(2))
            XCTAssertEqual(element.accessibilityRole(), role, fields)
            XCTAssertEqual(element.accessibilityAttributeNames().contains(popupValue), popup != nil, fields)
            XCTAssertEqual(element.accessibilityAttributeValue(hasPopup) as? Bool, popup == nil ? nil : true, fields)
            XCTAssertEqual(element.accessibilityAttributeValue(popupValue) as? String, popup, fields)
        }
    }

    /// VoiceOver's cursor doesn't move the program's focus, so a press does that for what can't be clicked.
    func testPressingWhatOnlyTakesTheFocusFocusesIt() throws {
        let stage = Stage()
        try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"textbox","label":"Name","actions":["focus"]},{"id":3,"role":"button","label":"OK","actions":["click","focus"]}]"#, focus: 3)
        let field = try XCTUnwrap(stage.presenter.element(2)), button = try XCTUnwrap(stage.presenter.element(3))
        XCTAssertTrue(field.accessibilityPerformPress())
        XCTAssertTrue(button.accessibilityPerformPress())
        XCTAssertEqual(stage.view.performed, ["2 focus", "3 click"])
    }

    func testOnlySomeElementsCanBePartlyChecked() throws {
        let stage = Stage()
        for (role, checked) in [("radio", .off), ("menuitemradio", .off), ("switch", .off), ("checkbox", .mixed), ("menuitemcheckbox", .mixed),
                                ("option", .mixed), ("treeitem", .mixed)] as [(String, SemanticTree.Checked)] {
            try stage.show(nodes: #"[{"id":1,"role":"\#(role)","checked":"mixed"}]"#, focus: 1)
            XCTAssertEqual(stage.presenter.element(1)?.node.checked, checked, role)
        }
    }

    func testCountsWaitForATickedItem() throws {
        let stage = Stage()
        stage.listen()
        func waits(basil: Bool, thyme: Bool, count: String, focus: Int = 2, role: String = "status") throws -> Bool {
            stage.wait(10)
            try stage.show(nodes: #"[{"id":1,"role":"listbox","children":[2,3,4]},{"id":2,"role":"option","label":"Basil","checked":\#(basil)},{"id":3,"role":"option","label":"Thyme","checked":\#(thyme)},{"id":4,"role":"\#(role)","label":"\#(count)"}]"#, focus: focus)
            return stage.waiting > 0
        }
        XCTAssertFalse(try waits(basil: false, thyme: false, count: "0 packed"))
        XCTAssertTrue(try waits(basil: true, thyme: false, count: "1 packed"))
        // Not a count by itself, nor with another item's state.
        XCTAssertFalse(try waits(basil: true, thyme: false, count: "one packed"))
        XCTAssertFalse(try waits(basil: true, thyme: true, count: "2 packed"))
        // An alert would cut "checked" off as well, so it waits, but not without a tick.
        XCTAssertFalse(try waits(basil: true, thyme: true, count: "Full", role: "alert"))
        XCTAssertTrue(try waits(basil: false, thyme: true, count: "Not full", role: "alert"))
    }

    func testAComboBoxIsATextFieldWhileTheUserIsInItsList() throws {
        let stage = Stage()
        let nodes = #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"combobox","label":"Fruit","value":"b","controls":[3]},{"id":3,"role":"listbox","children":[4]},{"id":4,"role":"option","label":"Banana"}]"#
        let name = NSAccessibility.Role.comboBox.description(with: nil)
        try stage.show(nodes: nodes, focus: 2)
        let field = try XCTUnwrap(stage.presenter.focused)
        XCTAssertEqual(field.accessibilityRole(), .comboBox)
        XCTAssertEqual(field.accessibilityRoleDescription(), name)
        try stage.show(nodes: nodes, focus: 4)
        XCTAssertEqual(field.accessibilityRole(), .textField)
        XCTAssertEqual(field.accessibilityRoleDescription(), name)
    }

    func testAnItemIsSaidAgainAfterTyping() throws {
        let stage = Stage()
        // The list has no name, so nothing else waits to be said.
        func waits(_ value: String, focus: Int) throws -> Bool {
            stage.wait(10)
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3]},{"id":2,"role":"combobox","label":"Fruit","value":"\#(value)","controls":[3]},{"id":3,"role":"listbox","children":[4,5]},{"id":4,"role":"option","label":"Blackberry"},{"id":5,"role":"option","label":"Blueberry"}]"#, focus: focus)
            return stage.waiting > 0
        }
        XCTAssertFalse(try waits("b", focus: 2))
        XCTAssertFalse(try waits("b", focus: 5))
        XCTAssertFalse(try waits("bl", focus: 2))
        XCTAssertTrue(try waits("bl", focus: 5))
        // Another item is said by VoiceOver itself.
        XCTAssertFalse(try waits("b", focus: 2))
        XCTAssertFalse(try waits("b", focus: 4))
        // So is the same one, within the list.
        XCTAssertFalse(try waits("b", focus: 5))
        XCTAssertFalse(try waits("b", focus: 4))
    }

    func testASuggestionIsSaidAfterTyping() throws {
        let stage = Stage()
        stage.listen()
        try stage.search("", [(4, "agents"), (5, "mcps"), (6, "skills")])
        XCTAssertEqual(stage.heard(10).count, 1)
        // New ids, and an item that was in the list already.
        try stage.search("m", [(7, "mcps"), (8, "models")])
        XCTAssertFalse(stage.selected)
        XCTAssertEqual(stage.heard(10), ["mcps, 1 of 2 @25"])
        try stage.search("mo", [(8, "models")])
        XCTAssertEqual(stage.heard(10), ["models, 1 of 1 @25"])
        // The same item gets another id.
        try stage.search("mod", [(9, "models")])
        XCTAssertFalse(stage.selected)
        XCTAssertEqual(stage.heard(10), [])
        // The arrow keys move through the list, also if they fill it in.
        try stage.search("m", [(10, "mcps"), (11, "models")])
        _ = stage.heard(10)
        for (value, active) in [("m", 11), ("mcps", 10)] {
            try stage.search(value, [(10, "mcps"), (11, "models")], active: active)
            XCTAssertTrue(stage.selected)
            XCTAssertEqual(stage.heard(10), [])
        }
    }

    func testASuggestionWaitsUntilTheTypingPauses() throws {
        let stage = Stage()
        stage.listen()
        let all = [(10, "agents"), (11, "skills"), (12, "stats")], few = [(11, "skills"), (12, "stats")], one = [(11, "skills")]
        func start() throws {
            try stage.search("", all)
            _ = stage.heard(5)
        }
        // A burst that keeps the first suggestion, with new ids or the same.
        for ids in [[20, 21, 22], [30, 30, 30]] {
            try start()
            for (id, value) in zip(ids, ["s", "sk", "ski"]) {
                try stage.search(value, [(id, "skills")])
                XCTAssertEqual(stage.heard(0.12), [])
            }
            XCTAssertEqual(stage.heard(5), ["skills, 1 of 1 @25"])
        }
        // Another one with each letter, and a list that opens on the first.
        try stage.search("", [])
        _ = stage.heard(5)
        for (value, name) in [("s", "skills"), ("st", "stats"), ("sta", "status")] {
            try stage.search(value, [(40, name)])
            XCTAssertEqual(stage.heard(0.18), [])
        }
        XCTAssertEqual(stage.heard(5), ["status, 1 of 1 @25"])
        // The next letter cuts it off, so it's said again.
        try start()
        try stage.search("s", few)
        XCTAssertEqual(stage.heard(0.3), ["skills, 1 of 2 @25"])
        try stage.search("sk", one)
        XCTAssertEqual(stage.heard(5), ["skills, 1 of 1 @25"])
        // It isn't when it was said in full.
        try stage.search("ski", one)
        XCTAssertEqual(stage.heard(5), [])
        // Return, a list that closes and another focus cancel it.
        try start()
        try stage.search("s", few)
        XCTAssertEqual(stage.heard(0.1), [])
        stage.press()
        XCTAssertEqual(stage.heard(5), [])
        for closes in [true, false] {
            try start()
            try stage.search("s", few)
            XCTAssertEqual(stage.heard(0.1), [])
            try stage.search("s", closes ? [] : few, focus: closes ? 2 : 90)
            XCTAssertEqual(stage.heard(5), [])
        }
    }

    func testACountComesAfterTheSuggestion() throws {
        let stage = Stage()
        stage.listen()
        func show(_ value: String, _ id: Int, _ count: Int) throws {
            stage.press()
            try stage.show(nodes: #"[{"id":1,"role":"group","children":[2,3,4]},{"id":2,"role":"searchbox","label":"Search","value":"\#(value)","controls":[3],"active":\#(id)},{"id":3,"role":"listbox","children":[\#(id)]},{"id":\#(id),"role":"option","label":"item \#(id)"},{"id":4,"role":"status","label":"\#(count) results"}]"#, focus: 2)
        }
        try show("", 10, 9)
        _ = stage.heard(5)
        try show("s", 11, 5)
        XCTAssertEqual(stage.heard(0.1), [])
        try show("sk", 12, 2)
        XCTAssertEqual(stage.heard(5), ["item 12, 2 results @25"])
    }

    func testNextProgramTakesOver() throws {
        let stage = Stage()
        try stage.show("One", session: 1)
        let one = try XCTUnwrap(stage.presenter.root)
        try stage.show(nil, session: 0)
        stage.wait(0.2)
        XCTAssertTrue(stage.presenter.root === one, "the raw screen isn't shown in between")
        XCTAssertTrue(stage.presenter.lingers)
        try stage.show("Two", session: 2)
        let two = try XCTUnwrap(stage.presenter.root)
        XCTAssertEqual(two.node.label, "Two")
        XCTAssertFalse(two === one, "the same id in another program is another control")
        XCTAssertFalse(stage.presenter.lingers)
        stage.wait(2)
        XCTAssertTrue(stage.presenter.root === two)
    }

    func testNoProgramTakesOver() throws {
        let stage = Stage()
        try stage.show("One", session: 1)
        try stage.show(nil, session: 0)
        stage.wait(0.4)
        XCTAssertNil(stage.presenter.root)
        XCTAssertFalse(stage.presenter.lingers)
        XCTAssertFalse(stage.presenter.replacesText)
    }

    func testClearedTreeGoesAtOnce() throws {
        let stage = Stage()
        try stage.show("One", session: 1)
        try stage.show(nil, session: 1)
        XCTAssertNil(stage.presenter.root)
    }
}

// MARK: - Comparing trees with JSON

private func num(_ v: Any) -> Double? { (v as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue } }
private func b(_ v: Any?) -> Bool? { (v as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil } }
private func dict(_ n: SemanticTree.Node) -> [String: Any] {
    var d: [String: Any] = ["id": Int(n.id), "role": n.role, "children": n.children.map { Int($0) }, "actions": n.actions,
        "custom_actions": n.customActions.map { ["id": $0.id, "label": $0.label] as [String: Any] },
        "busy": n.busy, "disabled": n.disabled, "required": n.required, "invalid": n.invalid, "protected": n.protected, "secret": n.protected,
        "multiline": n.multiline, "multiselectable": n.multiselectable, "readonly": n.readonly,
        "labelled_by": n.labelledBy.map { Int($0) }, "described_by": n.describedBy.map { Int($0) }, "controls": n.controls.map { Int($0) }]
    let o: [String: Any?] = ["label": n.label, "value": n.value, "description": n.description, "placeholder": n.placeholder, "selected": n.selected,
        "checked": n.checked.map { $0 == .mixed ? "mixed" as Any : ($0 == .on) as Any }, "expanded": n.expanded, "pressed": n.pressed, "has_popup": n.hasPopup?.rawValue,
        "orientation": n.orientation?.rawValue,
        "num": n.num, "min": n.min, "max": n.max, "step": n.step, "pos": n.pos, "size": n.size, "level": n.level, "rows": n.rows, "cols": n.cols,
        "row": n.row, "col": n.col, "live": n.live?.rawValue, "active": n.active.map { Int($0) }, "active_descendant": n.active.map { Int($0) }, "lang": n.lang,
        "sel": n.sel.map { ["anchor": $0.anchor, "focus": $0.focus] }, "selection": n.sel.map { ["anchor": $0.anchor, "focus": $0.focus] }, "bounds": n.bounds.map { [$0.col, $0.row, $0.cols, $0.rows] }]
    for (k, v) in o { if let v { d[k] = v } }
    return d
}
private func dict(_ t: SemanticTree) -> [String: Any] {
    var d: [String: Any] = ["name": t.name, "seq": t.seq, "root": Int(t.root), "focus": Int(t.focus), "presentation": t.replacesText ? "replace" : "supplement",
        "nodes": Dictionary(uniqueKeysWithValues: t.nodes.map { (String($0.key), dict($0.value)) })]
    if let r = t.region { d["region"] = ["rows": r.rows, "cursor": r.cursor] }
    return d
}
private func matches(_ want: Any, _ got: Any?) -> Bool {
    if want is NSNull { return got == nil || b(got) == false || (got as? [Any])?.isEmpty == true }
    guard let got else { return b(want) == false || (want as? [Any])?.isEmpty == true }
    if let w = want as? [String: Any] { guard let g = got as? [String: Any] else { return false }; return w.allSatisfy { matches($0.value, g[$0.key]) } }
    if let w = want as? [Any] { guard let g = got as? [Any], g.count == w.count else { return false }; return zip(w, g).allSatisfy { matches($0, $1) } }
    if let w = b(want) { return b(got) == w }
    if let w = want as? String { return got as? String == w }
    return num(want) != nil && num(want) == num(got)
}
