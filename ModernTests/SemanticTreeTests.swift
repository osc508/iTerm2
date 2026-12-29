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
            send(start, to: harness)
            for write in try XCTUnwrap(example["writes"] as? [[String: Any]]) {
                let after = num(write["after"] ?? 0) ?? 0
                if after > 0 { Thread.sleep(forTimeInterval: after / 1000) }
                send(write["bytes"] as? String ?? "", to: harness)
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
        func semanticTreeFrame(column: Int, row: Int, columns: Int, rows: Int) -> NSRect { .zero }
        func semanticTreeScreenFrame() -> NSRect { .zero }
        func semanticTreeSetWanted(_ wanted: Bool) {}
        func semanticTreePerformAction(_ action: String, data: [String: Any], onNode node: UInt32) {}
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
            presenter.isFocused = { true }
            presenter.sinceKey = { [unowned self] in time - keyAt }
            presenter.post = { [unowned self] element, notification, info in
                if let text = info?[.announcement] as? String { said.append("\(text) @\(Int(((time - keyAt) * 100).rounded()))") }
                if notification == .selectedChildrenChanged { selected = true }
            }
        }

        private lazy var window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        private var keyAt: TimeInterval = 0
        /// Each with how long after the last key, in hundredths of a second.
        private var said: [String] = []
        /// Whether the last update told the platform of another item, which
        /// makes VoiceOver read it right away.
        private(set) var selected = false

        func press() { keyAt = time }

        func heard(_ seconds: TimeInterval) -> [String] {
            said = []
            wait(seconds)
            return said
        }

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

        /// How many things wait for their time.
        var waiting: Int { due.count }

        func show(nodes: String, focus: Int) throws {
            let tree = try SemanticTree.applying(SemanticTree.decode(Data(
                #"{"full":true,"seq":1,"root":1,"focus":\#(focus),"name":"t","nodes":\#(nodes)}"#.utf8)), to: nil)
            presenter.update(SemanticTreeSnapshot(tree: tree, sessionID: 1, acceptsNumericActions: true,
                                                  acceptsTextActions: true, cursorRow: 0), announcements: [])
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

    func testCountsWaitForATickedItem() throws {
        let stage = Stage()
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
        // An alert doesn't wait.
        XCTAssertFalse(try waits(basil: true, thyme: true, count: "Full", role: "alert"))
        XCTAssertFalse(try waits(basil: false, thyme: true, count: "Not full", role: "alert"))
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
        XCTAssertEqual(stage.heard(5), ["item 12 @25", "2 results @30"])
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
        "busy": n.busy, "disabled": n.disabled, "hidden": n.hidden, "required": n.required, "invalid": n.invalid, "protected": n.protected, "secret": n.protected,
        "multiline": n.multiline, "multiselectable": n.multiselectable, "readonly": n.readonly,
        "labelled_by": n.labelledBy.map { Int($0) }, "described_by": n.describedBy.map { Int($0) }, "controls": n.controls.map { Int($0) }]
    let o: [String: Any?] = ["label": n.label, "value": n.value, "description": n.description, "placeholder": n.placeholder, "selected": n.selected,
        "checked": n.checked.map { $0 == .mixed ? "mixed" as Any : ($0 == .on) as Any }, "expanded": n.expanded, "pressed": n.pressed,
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
