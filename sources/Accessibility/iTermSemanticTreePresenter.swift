//
//  iTermSemanticTreePresenter.swift
//  iTerm2SharedARC
//
//  Presents the trees of the Semantic Tree Protocol (OSC 508) to assistive
//  technology. See https://osc508.github.io/spec/.
//

import AppKit

extension SemanticTree.Node {
    var isTextField: Bool {
        role == "textbox" || role == "searchbox" || (role == "combobox" && (value != nil || sel != nil) && !readonly)
    }

    /// Whether it's a field to type in, and nothing else. In a combo box, VoiceOver
    /// says the name of the field instead of the item that the user gets to if its
    /// text can be set.
    var isEditable: Bool { isTextField && role != "combobox" && !readonly && !disabled }

    var isTable: Bool { role == "table" || role == "grid" }

    var isCell: Bool {
        ["cell", "gridcell", "columnheader", "rowheader"].contains(role)
    }

    var isDialog: Bool {
        role == "dialog" || role == "alertdialog"
    }

    /// Whether users think of it as a part of the interface that they can be in,
    /// so that its name helps when they get there.
    var isPlace: Bool {
        ["region", "group", "listbox", "list", "tree", "table", "grid", "menu", "toolbar", "radiogroup", "figure", "tabpanel"].contains(role)
    }

    /// Whether it's one of a list, which the focus goes through with the arrow keys.
    var isItem: Bool {
        ["option", "treeitem", "row", "menuitem", "menuitemcheckbox", "menuitemradio"].contains(role)
    }

    var liveness: SemanticTree.Live {
        if let live { return live }
        switch role {
        case "alert": return .assertive
        case "status": return .polite
        default: return .off
        }
    }

    /// The platform's role and subrole. Those without a constant are the ones
    /// that WebKit and Chromium use, which VoiceOver knows.
    var platformRole: (NSAccessibility.Role, NSAccessibility.Subrole?) {
        // Groups have no caret on this platform.
        if sel != nil, ["document", "code", "log"].contains(role) { return (.textArea, nil) }
        switch role {
        case "region": return (.group, .init(rawValue: "AXLandmarkRegion"))
        case "heading": return (.init(rawValue: "AXHeading"), nil)
        case "text": return (.staticText, nil)
        case "separator": return (isSettable ? .slider : .splitter, nil)
        case "toolbar": return (.toolbar, nil)
        case "document": return (.group, .init(rawValue: "AXDocument"))
        case "log": return (.group, .init(rawValue: "AXApplicationLog"))
        case "status": return (.group, .init(rawValue: "AXApplicationStatus"))
        case "alert": return (.group, .init(rawValue: "AXApplicationAlert"))
        case "timer": return (.group, .init(rawValue: "AXApplicationTimer"))
        case "note": return (.group, .init(rawValue: "AXDocumentNote"))
        case "code": return (.group, .init(rawValue: "AXCodeStyleGroup"))
        case "image": return (.image, nil)
        case "terminal": return (.textArea, nil)
        case "button":
            if pressed != nil { return (.checkBox, .toggle) }
            return (hasPopup == nil ? .button : .popUpButton, nil)
        case "link": return (.link, nil)
        case "checkbox": return (.checkBox, nil)
        case "switch": return (.checkBox, .switch)
        case "radio": return (.radioButton, nil)
        case "radiogroup": return (.radioGroup, nil)
        case "textbox", "searchbox":
            if protected { return (.textField, .secureTextField) }
            if role == "searchbox" { return (.textField, .searchField) }
            return (multiline ? .textArea : .textField, nil)
        case "combobox": return (isTextField ? .comboBox : .popUpButton, nil)
        case "slider": return (.slider, nil)
        case "spinbutton": return (.incrementor, nil)
        case "progressbar": return (.progressIndicator, nil)
        case "meter": return (.levelIndicator, nil)
        case "scrollbar": return (isSettable ? .slider : .scrollBar, nil)
        case "list", "listbox": return (.list, nil)
        // A static text says its value, which can't be both the name and
        // whether it's checked.
        case "option": return (checked == nil ? .staticText : .checkBox, nil)
        case "menu": return (.menu, nil)
        case "menubar": return (.menuBar, nil)
        case "menuitem", "menuitemcheckbox", "menuitemradio": return (.menuItem, nil)
        case "tablist": return (.tabGroup, nil)
        case "tab": return (.radioButton, .tabButtonSubrole)
        case "tree": return (.outline, nil)
        case "treeitem": return (.row, .outlineRow)
        case "table", "grid": return (.table, nil)
        case "row": return (.row, .tableRow)
        case "cell", "gridcell", "columnheader", "rowheader": return (.cell, nil)
        case "dialog": return (.group, .init(rawValue: "AXApplicationDialog"))
        case "alertdialog": return (.group, .init(rawValue: "AXApplicationAlertDialog"))
        case "tooltip": return (.group, .init(rawValue: "AXUserInterfaceTooltip"))
        default: return (.group, nil)
        }
    }

    /// Whether the platform reads this from its value rather than its label.
    private var readsValue: Bool {
        checked == nil && (role == "text" || role == "option" || liveness != .off)
    }

    /// Whether it's a live region other than a plain text. VoiceOver's cursor passes over a
    /// group with a value and no name, so these need both.
    private var isLiveElement: Bool { readsValue && role != "text" && role != "option" }

    var platformLabel: String? { withText(ownLabel) }

    /// The label without the text that may come after it.
    var ownLabel: String? {
        if isMenuItem, let label { return [label, value == label ? nil : value, description].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") }
        return value == nil && readsValue ? nil : label
    }

    var isTextGroup: Bool { ["code", "note", "log", "timer"].contains(role) }

    /// A name with what a piece of code, a note, a log, a timer or a live region says after it. They're
    /// groups on this platform, and VoiceOver reads the name of a group rather than its
    /// text. With a caret, it reads the line that the caret is on.
    func withText(_ name: String?) -> String? {
        let name = isLiveElement ? label ?? name : name
        guard isTextGroup || isLiveElement && platformRole.0 == .group, sel == nil,
              let text = platformText, !text.isEmpty else { return name }
        guard let name, !name.isEmpty, name != text else { return text }
        return "\(name), \(text)"
    }

    var hasSelection: Bool { sel.map { $0.anchor != $0.focus } ?? false }

    /// The line that the caret is on, without its end.
    var caretLine: String {
        let text = platformText ?? ""
        let line = SemanticText.line(at: SemanticText.utf16Offset(sel?.focus ?? 0, in: text), in: text)
        return (text as NSString).substring(with: SemanticText.lines(text)[line]).trimmingCharacters(in: .newlines)
    }

    /// Whether there's text with a caret to follow. Programs that show a text to
    /// read or edit, rather than a field, say where the caret is in it.
    var hasCaret: Bool { isTextField || sel != nil }

    /// The value as text, for roles that have one.
    var platformText: String? {
        protected ? nil : value ?? (readsValue ? label : nil)
    }

    var platformValue: Any? {
        if let checked {
            switch checked {
            case .off: return NSNumber(value: 0)
            case .on: return NSNumber(value: 1)
            case .mixed: return NSNumber(value: 2)
            }
        }
        if let pressed { return NSNumber(value: pressed ? 1 : 0) }
        // Tabs are radio buttons on this platform, so being selected is
        // their value.
        if role == "tab" { return NSNumber(value: selected == true ? 1 : 0) }
        if role == "heading", let level { return NSNumber(value: level) }
        if let num { return NSNumber(value: num) }
        return platformText ?? (isTextField ? "" : nil)
    }

    var isMenuItem: Bool { platformRole.0 == .menuItem }

    var isRow: Bool { platformRole.0 == .row }

    /// Whether it's a splitter or a scroll bar with a number. VoiceOver says neither the
    /// name nor the number of the platform's own splitters, and not the number of
    /// its scroll bars. It does for a slider, which these are but for what they're called.
    var isSettable: Bool { (role == "separator" || role == "scrollbar") && num != nil }

    /// Which way it goes. If the program doesn't say, the shape does for some. Cells are
    /// about twice as tall as they're wide.
    var platformOrientation: NSAccessibilityOrientation {
        if let orientation { return orientation == .vertical ? .vertical : .horizontal }
        guard ["separator", "scrollbar", "slider"].contains(role), let bounds else { return .unknown }
        return bounds.rows * 2 > bounds.cols ? .vertical : .horizontal
    }

    /// The value, where the platform's own value is a state or a level and so
    /// can't say it.
    var valueBesideState: String? {
        guard checked != nil || pressed != nil || role == "tab" || (role == "heading" && level != nil) else { return nil }
        return protected || value == label ? nil : value
    }

    /// The character that a menu shows beside an item that can be checked. It's
    /// empty beside one that isn't. VoiceOver doesn't read a menu item's value.
    var menuItemMark: String? {
        guard isMenuItem, let checked else { return nil }
        switch checked {
        case .off: return ""
        case .on: return "✓"
        case .mixed: return "-"
        }
    }

    /// Whether the parts that VoiceOver says by itself when they change are the same.
    func hasSameState(as other: Self) -> Bool {
        checked == other.checked && pressed == other.pressed && expanded == other.expanded && selected == other.selected
    }

    /// The position in words, for announcements.
    var position: String? {
        guard let pos, let size else { return nil }
        return "\(pos) of \(size)"
    }
}

/// Offsets in programs' text count code points, and the platform's count
/// UTF-16 code units.
enum SemanticText {
    static func utf16Offset(_ scalars: Int, in text: String) -> Int {
        text.unicodeScalars.prefix(max(scalars, 0)).reduce(0) { $0 + UTF16.width($1) }
    }

    static func scalarOffset(_ utf16: Int, in text: String) -> Int {
        var left = utf16
        var count = 0
        for scalar in text.unicodeScalars {
            left -= UTF16.width(scalar)
            if left < 0 { break }
            count += 1
        }
        return count
    }

    /// The lines of the text, each with the newline that ends it.
    static func lines(_ text: String) -> [NSRange] {
        let ns = text as NSString
        var lines: [NSRange] = []
        var start = 0
        while true {
            let newline = ns.range(of: "\n", range: NSRange(location: start, length: ns.length - start))
            guard newline.location != NSNotFound else { break }
            lines.append(NSRange(location: start, length: NSMaxRange(newline) - start))
            start = NSMaxRange(newline)
        }
        lines.append(NSRange(location: start, length: ns.length - start))
        return lines
    }

    static func line(at offset: Int, in text: String) -> Int {
        let lines = lines(text)
        return lines.firstIndex { offset < NSMaxRange($0) } ?? lines.count - 1
    }
}

/// How the caret got from one place in a text to another. VoiceOver can only
/// guess that from the offsets, and guesses wrong when it's further than a line.
struct SemanticCaretMove: Equatable {
    /// How many lines down, or up if it's negative.
    var lines = 0
    /// How many characters forward in the same line, or back if it's negative.
    var characters = 0
    /// Whether the program sent another part of a longer text, such as the lines
    /// that are visible now. Nobody edited anything then.
    var isOtherPart = false

    var isMove: Bool { lines != 0 || characters != 0 }

    /// Nil if the text was edited.
    init?(from old: SemanticTree.Node, to new: SemanticTree.Node) {
        guard new.hasCaret, !new.protected, let from = old.sel?.focus, let to = new.sel?.focus else { return nil }
        let before = old.platformText ?? "", after = new.platformText ?? ""
        var shift = 0
        if before != after {
            guard new.multiline || !new.isTextField, let shifted = Self.shift(from: before, to: after) else { return nil }
            shift = shifted
            isOtherPart = true
        }
        let start = SemanticText.utf16Offset(from, in: before), end = SemanticText.utf16Offset(to, in: after)
        let line = SemanticText.line(at: end, in: after)
        lines = line - SemanticText.line(at: start, in: before) - shift
        guard lines == 0 else { return }
        // It's the same line, so count from where it starts, wherever that is now.
        let column = start - SemanticText.lines(before)[line - shift].location
        let whole = SemanticText.lines(after)[line]
        let position = end - whole.location
        let passed = NSRange(location: whole.location + min(column, position), length: abs(position - column))
        guard NSMaxRange(passed) <= NSMaxRange(whole) else { return }
        characters = (after as NSString).substring(with: passed).count * (position < column ? -1 : 1)
    }

    /// How many lines further down the lines of one part are in another, if both
    /// are parts of the same text. A part that only grew or shrank was edited.
    private static func shift(from old: String, to new: String) -> Int? {
        let old = parts(old), new = parts(new)
        func overlap(_ first: [Substring], _ second: [Substring]) -> Int? {
            (1..<max(first.count, 1)).first { skip in
                let common = first.count - skip
                return common < second.count && first[skip...].elementsEqual(second[..<common])
                    && second[..<common].contains { !$0.allSatisfy(\.isWhitespace) }
            }
        }
        if let down = overlap(old, new) { return -down }
        if let up = overlap(new, old) { return up }
        // Far enough away to have no line in common, so there's no telling which
        // way. In a short text, it's more likely that all of it was replaced.
        guard min(old.count, new.count) > 3, Set(old).isDisjoint(with: Set(new)) else { return nil }
        return -old.count
    }

    private static func parts(_ text: String) -> [Substring] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.last == "" ? lines.dropLast() : lines
    }

    /// What WebKit says about a move, in the values of its AXObjectCacheMac.mm.
    var info: [NSAccessibility.NotificationUserInfoKey: Any] {
        let isBack = lines < 0 || characters < 0
        return [
            .init(rawValue: "AXTextStateChangeType"): 2, // the selection moved
            .init(rawValue: "AXTextSelectionDirection"): isBack ? 3 : 4, // previous or next
            .init(rawValue: "AXTextSelectionGranularity"): lines != 0 ? 3 : abs(characters) == 1 ? 1 : 2, // line, character or word
        ]
    }
}

/// Decides when to say that a node the user is at has a new name. Such a node
/// keeps its element, so nothing makes the platform read it again.
struct SemanticRenames {
    /// What a screen reader says about a node, apart from its state.
    struct Text: Equatable {
        let role: String
        let name: String
        let value: String?
        let description: String?
        /// The description and position.
        let help: String?

        /// The name, and what else is new along with it.
        func news(since old: Text) -> String {
            [name, value == old.value ? nil : value, help == old.help ? nil : help]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    /// Lets VoiceOver begin on a focused element first, as with dialogs, and
    /// lets an update that comes in parts arrive.
    static let delay: TimeInterval = 0.15
    /// The least time between two, after a key press and without one. Names that
    /// change by themselves, such as a percentage, would never stop talking.
    static let gapAfterKey: TimeInterval = 0.5
    static let gap: TimeInterval = 5
    /// How long typing has to stop before a suggestion is said, or the echo of
    /// the next letter cuts it off.
    static let pause: TimeInterval = 0.25
    /// Roughly how long a character takes to say. Nothing tells when VoiceOver
    /// is done.
    static let timePerCharacter: TimeInterval = 0.05

    private var known: [UInt32: Text] = [:]
    private var saidAt = -TimeInterval.infinity
    /// When the next one is said.
    private(set) var due: TimeInterval?
    /// The suggestion that was said last, and when VoiceOver may be done with it.
    private var suggestion: (name: String, until: TimeInterval)?

    /// Takes the nodes the user is at now, and returns how long to wait before
    /// calling `say`, if there's something new to wait for.
    mutating func update(_ nodes: [UInt32: Text], now: TimeInterval, keyAt: TimeInterval, waitsForPause: Bool = false) -> TimeInterval? {
        // The user went elsewhere, so what was said before is over.
        if known.keys.allSatisfy({ nodes[$0] == nil }) { saidAt = -.infinity }
        // The platform reads a node when the user gets to it.
        known = nodes.reduce(into: [:]) { result, node in
            let old = known[node.key]
            result[node.key] = old?.role == node.value.role ? old : node.value
        }
        guard nodes.contains(where: { known[$0.key]?.name != $0.value.name }) else { return nil }
        let next = max(now + Self.delay, saidAt + (keyAt <= saidAt ? Self.gap : waitsForPause ? 0 : Self.gapAfterKey))
        // A key press can bring it forward, and then the later call does nothing.
        if let due, due <= next { return nil }
        due = next
        return next - now
    }

    /// The user typed, and another item is current. It's said like the same item
    /// with a new name, as long as anything about it is new.
    mutating func replace(_ old: UInt32?, with id: UInt32, saying text: Text) {
        let before = old.flatMap { known[$0] }
        let isSame = before?.name == text.name && before?.value == text.value && before?.description == text.description
        known[id] = isSame ? text : Text(role: text.role, name: "", value: nil, description: nil, help: nil)
    }

    /// Say a suggestion again if it was still being said when the user typed.
    mutating func typed(_ id: UInt32, _ text: Text, now: TimeInterval) -> Bool {
        guard let suggestion, suggestion.name == text.name, now < suggestion.until else { return false }
        known[id] = Text(role: text.role, name: "", value: nil, description: nil, help: nil)
        return true
    }

    /// A suggestion is being said now.
    mutating func saying(_ id: UInt32, _ text: Text, now: TimeInterval) {
        known[id] = text
        let length = [text.name, text.value, text.help].compactMap { $0?.count }.reduce(0, +)
        suggestion = (text.name, now + Double(length) * Self.timePerCharacter)
    }

    /// Don't say a suggestion after all, unless the user types on.
    mutating func cancel(_ id: UInt32, _ text: Text) {
        known[id] = text
        suggestion = (text.name, .infinity)
    }

    /// Whether what's waiting is a node with something new to say, and its turn
    /// has come.
    func isDue(_ id: UInt32, _ text: Text, now: TimeInterval) -> Bool {
        guard let due, now >= due - 0.01 else { return false }
        return known[id].map { $0.role == text.role && $0.name != text.name } ?? false
    }

    /// Whether a new name waits for its time.
    var isWaiting: Bool { due != nil }

    mutating func postpone(until time: TimeInterval) {
        due = time
    }

    /// What to say, given what the nodes say by now.
    mutating func say(_ nodes: [UInt32: Text], now: TimeInterval) -> [String] {
        // Timers may be a little early.
        guard let due, now >= due - 0.01 else { return [] }
        self.due = nil
        var said: [String] = []
        for (id, text) in nodes.sorted(by: { $0.key < $1.key }) {
            guard let old = known[id], old.role == text.role, old.name != text.name else { continue }
            known[id] = text
            let news = text.news(since: old)
            if !news.isEmpty { said.append(news) }
        }
        if !said.isEmpty { saidAt = now }
        return said
    }
}

/// Where the cells of a table are, and which headers belong to them.
///
/// Programs say where a cell is with `row` and `col`, which count from 0. Where
/// they don't, a cell comes after the one before it. A column header heads every
/// cell in its column, and a row header every cell in its row. The protocol has
/// no cells that span several rows or columns.
struct SemanticTable {
    struct Cell {
        let element: SemanticTreeElement
        let row: Int
        let col: Int

        var isColumnHeader: Bool { element.node.role == "columnheader" }
        var isRowHeader: Bool { element.node.role == "rowheader" }
    }

    private(set) var cells: [Cell] = []
    private var nextRow = 0

    let id: UInt32

    init(_ table: SemanticTreeElement) {
        id = table.node.id
        addRows(in: table)
    }

    var columnHeaders: [SemanticTreeElement] { cells.filter(\.isColumnHeader).map(\.element) }
    var rowHeaders: [SemanticTreeElement] { cells.filter(\.isRowHeader).map(\.element) }

    func cell(_ element: SemanticTreeElement) -> Cell? {
        cells.first { $0.element === element }
    }

    func cell(row: Int, col: Int) -> SemanticTreeElement? {
        cells.first { $0.row == row && $0.col == col }?.element
    }

    func columnHeaders(at col: Int) -> [SemanticTreeElement] {
        cells.filter { $0.isColumnHeader && $0.col == col }.map(\.element)
    }

    func rowHeaders(at row: Int) -> [SemanticTreeElement] {
        cells.filter { $0.isRowHeader && $0.row == row }.map(\.element)
    }

    /// A header isn't its own, so column headers have no column headers.
    func columnHeaders(of element: SemanticTreeElement) -> [SemanticTreeElement] {
        guard let cell = cell(element), !cell.isColumnHeader else { return [] }
        return columnHeaders(at: cell.col)
    }

    func rowHeaders(of element: SemanticTreeElement) -> [SemanticTreeElement] {
        guard let cell = cell(element), !cell.isRowHeader else { return [] }
        return rowHeaders(at: cell.row)
    }

    /// Rows may be grouped. What's inside a cell, such as another table, isn't
    /// part of this one.
    private mutating func addRows(in element: SemanticTreeElement) {
        for child in element.elements {
            switch child.node.role {
            case "row": addRow(child)
            case "rowgroup", "group", "generic": addRows(in: child)
            default: break
            }
        }
    }

    private mutating func addRow(_ element: SemanticTreeElement) {
        let found = Self.cells(in: element)
        let row = element.node.row ?? found.lazy.compactMap(\.node.row).first ?? nextRow
        nextRow = row + 1
        var nextCol = 0
        for cell in found {
            let col = cell.node.col ?? nextCol
            nextCol = col + 1
            cells.append(Cell(element: cell, row: cell.node.row ?? row, col: col))
        }
    }

    private static func cells(in element: SemanticTreeElement) -> [SemanticTreeElement] {
        element.elements.flatMap { child -> [SemanticTreeElement] in
            if child.node.isCell { return [child] }
            return ["group", "generic"].contains(child.node.role) ? cells(in: child) : []
        }
    }
}

/// What a presenter needs from the text view it works for.
@objc(iTermSemanticTreePresenterDelegate)
protocol SemanticTreePresenterDelegate: AnyObject {
    /// Where some cells are, in the view's coordinates. The row counts from the
    /// top of the screen, not of the scrollback buffer.
    func semanticTreeFrame(column: Int, row: Int, columns: Int, rows: Int) -> NSRect
    /// Where the whole screen is, without the scrollback buffer.
    func semanticTreeScreenFrame() -> NSRect
    /// Says whether there's anyone to send trees to.
    func semanticTreeSetWanted(_ wanted: Bool)
    func semanticTreePerformAction(_ action: String, data: [String: Any], onNode node: UInt32)
}

/// Presents a program's OSC 508 tree to assistive technology, in place of or
/// beside the text of the session it runs in.
@objc(iTermSemanticTreePresenter)
class SemanticTreePresenter: NSObject {
    typealias View = NSView & SemanticTreePresenterDelegate

    private(set) weak var view: View?
    /// Nil when the program has no tree.
    private(set) var snapshot: SemanticTreeSnapshot?
    private var latest: SemanticTreeSnapshot?
    private var elements: [UInt32: SemanticTreeElement] = [:]
    /// The element that VoiceOver's cursor got to last, whether the program was asked to
    /// show it, and when.
    private weak var reached: SemanticTreeElement?
    private var scrolledToReached = false
    private var reachedAt = -TimeInterval.infinity
    /// How long a program has to scroll to it.
    private static let scrollTime: TimeInterval = 1
    /// What `placesOutOfView` found in this tree.
    private var knownPlacesOutOfView: [UInt32: PlaceOutOfView]?
    /// How often the focus has moved, and what live regions said as it did, until
    /// VoiceOver has begun on the focused element.
    private var focusMoves = 0
    private var held: [UInt32: String] = [:]
    /// What else waits to be said: what the focused control did, the message
    /// about what's wrong with it, and what the program asked for.
    private var opening: [String] = []
    private var problem: String?
    /// What the focused control says now that VoiceOver doesn't say by itself. Only
    /// the latest counts, such as the last of the lines that a held key scrolls by.
    private var answer: String?
    /// When the focus last moved.
    private var arrivedAt = -TimeInterval.infinity
    private var requests: [SemanticTreeAnnouncement] = []
    /// How often it was decided when to say them. Only the latest counts.
    private var plans = 0
    /// Whether they go along with the suggestion that waits for a pause.
    private var joinsSuggestion = false
    /// VoiceOver is about to say something, which an announcement would cut off,
    /// or which would cut off the announcement. After a focus move that goes for
    /// alerts too.
    private var quiet = (until: -TimeInterval.infinity, holdsAlerts: false)
    /// The field with the focus as VoiceOver was last told about it, if the caret
    /// has moved on since.
    private var toldCaret: (element: SemanticTreeElement, node: SemanticTree.Node)?
    private var caretMovedAt = -TimeInterval.infinity
    /// How often the caret has moved or the text has changed. Only the latest counts.
    private var caretMoves = 0
    private var lastKey = Key.other
    private enum Key { case moves, edits, other }
    /// When live regions were announced in the last second.
    private var liveAt: [TimeInterval] = []
    /// When something was last announced, or VoiceOver was given something to
    /// say about the state of the focused element.
    private var spokeAt = -TimeInterval.infinity
    /// Those that something asked about since the last update.
    private var tables: [UInt32: SemanticTable] = [:]
    /// The cell that has the focus, or had it last.
    private var cellPlace: CellPlace?
    /// What to say about it besides what's in it.
    private var newHeaders: (id: UInt32, text: String)?
    private var headerMoves = 0
    /// The nodes that are shown: all that the root leads to.
    private var shown: Set<UInt32> = []
    private var refreshing = false
    private var queried = false
    private var voiceOverObserver: NSKeyValueObservation?

    /// Where notifications go. Tests replace it.
    var post: (Any, NSAccessibility.Notification, [NSAccessibility.NotificationUserInfoKey: Any]?) -> Void = {
        NSAccessibility.post(element: $0, notification: $1, userInfo: $2)
    }

    /// Runs something after some seconds. Tests replace it, and the clocks.
    var later: (TimeInterval, @escaping () -> Void) -> Void = {
        DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1)
    }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// How long ago a key was pressed. VoiceOver's own keys count too.
    var sinceKey: () -> TimeInterval = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    private var renames = SemanticRenames()
    /// When the text of the field that has the focus last changed.
    private var typedAt = -TimeInterval.infinity
    /// The item that the latest update made current because of what was typed.
    private weak var suggestion: SemanticTreeElement?
    /// Whether the current suggestion waits for the user to stop typing, and
    /// when it last became another one.
    private var waitsForPause = false
    private var suggestedAt = -TimeInterval.infinity
    /// What the last item that had the focus says.
    private var lastItem: String?

    @objc init(view: View) {
        self.view = view
        super.init()
    }

    /// Ask for trees for as long as VoiceOver is on.
    @objc func start() {
        guard voiceOverObserver == nil else { return }
        voiceOverObserver = NSWorkspace.shared.observe(\.isVoiceOverEnabled, options: [.initial]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateWanted() }
        }
    }

    /// Something other than VoiceOver may want trees too, and the only sign of
    /// it is that it asks what's in the session. Nothing says when it's done.
    @objc func noteQuery() {
        guard !queried else { return }
        queried = true
        updateWanted()
    }

    private func updateWanted() {
        view?.semanticTreeSetWanted(queried || NSWorkspace.shared.isVoiceOverEnabled)
    }

    // MARK: Contents

    /// Nil when there's no tree to present.
    private var tree: SemanticTree? { snapshot?.tree }

    @objc var root: SemanticTreeElement? {
        tree.flatMap { elements[$0.root] }
    }

    /// Whether the tree stands in for the session's text.
    @objc var replacesText: Bool {
        tree?.replacesText ?? false
    }

    private var sessionID = 0
    private var sessionStartedAt: TimeInterval = 0
    private static let firstTreeWait: TimeInterval = 1
    /// How long a program that asks about trees has to start its session. Most
    /// need one round trip, and no other program asks.
    private var question: SemanticTreeQuestion?
    private static let sessionWait: TimeInterval = 0.5

    /// Whether a program has just said it has a tree and will probably send it
    /// soon. It draws its interface first, and that text may not be news.
    @objc var expectsFirstTree: Bool {
        guard latest == nil, NSWorkspace.shared.isVoiceOverEnabled else { return false }
        if sessionID != 0 { return now() - sessionStartedAt < Self.firstTreeWait }
        guard let question else { return false }
        return now() - question.askedAt < Self.sessionWait
    }

    /// How long a tree stays after its program has gone. A shell script can run
    /// one program after another to ask its questions, and the raw screen that
    /// they leave in between isn't for reading.
    private static let linger: TimeInterval = 0.3
    private var sessionEndedAt = -TimeInterval.infinity
    private var checkingLater = false

    /// Whether the tree is that of a program that has gone, in case another
    /// program takes over from it.
    @objc var lingers: Bool {
        guard let snapshot, latest == nil, snapshot.sessionID != sessionID else { return false }
        return now() - sessionEndedAt < Self.linger || expectsFirstTree
    }

    /// The node the user is at.
    @objc var focused: SemanticTreeElement? {
        guard let tree, let element = elements[tree.focus] else { return nil }
        // A list that keeps the focus itself says which item is current. With
        // a text field it's the field that the user is typing in.
        if !element.node.isTextField, let active = element.node.active, shown.contains(active), let item = elements[active] {
            return item
        }
        return element
    }

    func element(_ id: UInt32) -> SemanticTreeElement? {
        elements[id]
    }

    /// The item that's current while the user types in a text field, such as
    /// the selected result of a search.
    func activeItem(of node: SemanticTree.Node) -> SemanticTreeElement? {
        guard node.isTextField, let active = node.active, shown.contains(active) else { return nil }
        return elements[active]
    }

    func children(of node: SemanticTree.Node) -> [SemanticTreeElement] {
        node.children.compactMap { elements[$0] }
    }

    /// The table that an element is, or is a cell of.
    func table(around element: SemanticTreeElement) -> SemanticTable? {
        var next = element
        if element.node.isCell {
            repeat {
                guard next !== root, let parent = next.parentID.flatMap({ elements[$0] }), !parent.node.isCell else { return nil }
                next = parent
            } while !next.node.isTable
        }
        guard next.node.isTable, elements[next.node.id] === next else { return nil }
        if let table = tables[next.node.id] { return table }
        let table = SemanticTable(next)
        tables[next.node.id] = table
        return table
    }

    /// The dialogs that an element is in, innermost first.
    private func dialogs(around element: SemanticTreeElement?) -> [SemanticTreeElement] {
        var found: [SemanticTreeElement] = []
        var next = element
        while let element = next {
            if element.node.isDialog { found.append(element) }
            next = element.node.id == tree?.root ? nil : element.parentID.flatMap { elements[$0] }
        }
        return found
    }

    /// The innermost named part of the interface that an element is in, such as a
    /// panel or a list. The whole interface doesn't count.
    private func place(around element: SemanticTreeElement?) -> SemanticTreeElement? {
        var next = element
        while let element = next, element.node.id != tree?.root {
            next = element.parentID.flatMap { elements[$0] }
            if let next, next.node.id != tree?.root, next.node.isPlace, !name(of: next.node).isEmpty { return next }
        }
        return nil
    }

    /// How much a name or description made from other nodes can say, in
    /// characters, and how many nodes it's made from.
    static let relatedTextLimit = 4096
    static let relatedNodeLimit = 1000

    /// What the nodes that another one refers to say, with everything in them.
    /// Every node of a tree can refer to one that holds the whole tree, so this
    /// stops at a limit instead of reading all of it for each.
    private func texts(_ ids: [UInt32]) -> String {
        var text = ""
        var left = Self.relatedNodeLimit
        var todo = Array(ids.compactMap { elements[$0]?.node }.prefix(left).reversed())
        while let node = todo.popLast(), left > 0, text.utf8.count < Self.relatedTextLimit {
            left -= 1
            for part in [node.label, node.protected ? nil : node.value] {
                guard let part, !part.isEmpty else { continue }
                if !text.isEmpty { text += ", " }
                text += part.prefix(max(0, Self.relatedTextLimit - text.utf8.count))
            }
            todo += children(of: node).prefix(left).map(\.node).reversed()
        }
        return text
    }

    private func name(of node: SemanticTree.Node) -> String {
        node.label ?? texts(node.labelledBy)
    }

    /// The text of the nodes that name one that has no name of its own (§7.7).
    func labelFromOthers(of node: SemanticTree.Node) -> String? {
        guard node.label == nil, !node.labelledBy.isEmpty else { return nil }
        let text = texts(node.labelledBy)
        return text.isEmpty ? nil : text
    }

    func descriptionFromOthers(of node: SemanticTree.Node) -> String? {
        node.description == nil && !node.describedBy.isEmpty ? texts(node.describedBy) : nil
    }

    private func description(of node: SemanticTree.Node) -> String? {
        node.description ?? descriptionFromOthers(of: node)
    }

    /// The description and position, for announcements.
    private func help(of node: SemanticTree.Node) -> String? {
        let parts = [description(of: node), node.position].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// What to say about a dialog when the focus moves into it. Browsers have
    /// VoiceOver say the same, in the same order.
    private func introduction(of dialog: SemanticTree.Node) -> String {
        var parts = [name(of: dialog)]
        if dialog.role == "alertdialog" { parts.append(dialog.description ?? texts(dialog.describedBy)) }
        parts.append(NSAccessibility.Role.window.description(with: .dialog) ?? "dialog")
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Whether what the user types goes to the session.
    var sessionIsFocused: Bool { isFocused() }

    /// Tests replace it.
    lazy var isFocused: () -> Bool = { [weak self] in
        guard let view = self?.view, let window = view.window else { return false }
        return NSApp.isActive && window.isKeyWindow && window.firstResponder === view
    }

    /// The part of the screen a node covers.
    func frame(of node: SemanticTree.Node) -> NSRect {
        guard let view, let window = view.window else { return .zero }
        let rect = localFrame(of: node)
        return window.convertToScreen(view.convert(rect, to: nil))
    }

    private func localFrame(of node: SemanticTree.Node) -> NSRect {
        guard let view, let snapshot, let tree else { return .zero }
        if let bounds = node.bounds {
            // Bounds of an inline program count from the top of what it draws.
            let top = tree.region.map { snapshot.cursorRow - $0.cursor } ?? 0
            let frame = view.semanticTreeFrame(column: bounds.col, row: bounds.row + top, columns: bounds.cols, rows: bounds.rows)
            let screen = view.semanticTreeScreenFrame()
            let visible = frame.intersection(screen)
            // Nothing of it is on the screen, so it's a point on the nearest edge.
            guard visible.isNull else { return visible }
            return NSRect(x: min(max(frame.minX, screen.minX), screen.maxX),
                          y: min(max(frame.minY, screen.minY), screen.maxY), width: 0, height: 0)
        }
        let places = placesOutOfView
        if let place = places[node.id] {
            // VoiceOver draws its outline as soon as its cursor gets there, before the program
            // has scrolled, so this is already where the program is about to put it.
            let isComing = scrolledToReached && reached?.node.id == node.id && now() - reachedAt < Self.scrollTime
            let top = tree.region.map { snapshot.cursorRow - $0.cursor } ?? 0
            return view.semanticTreeFrame(column: place.col, row: (isComing ? place.edge : place.row) + top, columns: place.cols, rows: 1)
        }
        var frames = children(of: node).filter { $0.node.bounds != nil }.map { localFrame(of: $0.node) }
        if frames.isEmpty {
            // Something that's out of view as a whole is where its contents are.
            frames = children(of: node).filter { places[$0.node.id] != nil || hasPartsOutOfView($0.node) }.map { localFrame(of: $0.node) }
        }
        guard let first = frames.first else {
            return boundsAround(node).map { localFrame(of: $0) } ?? view.semanticTreeScreenFrame()
        }
        return frames.dropFirst().reduce(first) { $0.union($1) }
    }

    /// Whether the program can scroll to it, but it isn't on the screen.
    private func isOutOfView(_ node: SemanticTree.Node) -> Bool {
        node.bounds == nil && accepts("scroll_into_view", node)
    }

    private func hasPartsOutOfView(_ node: SemanticTree.Node) -> Bool {
        children(of: node).contains { isOutOfView($0.node) || hasPartsOutOfView($0.node) }
    }

    private struct PlaceOutOfView {
        let col: Int, row: Int, cols: Int
        /// The row at the edge of the view that it comes in at.
        let edge: Int
    }

    /// Where the parts are that the program can scroll to but that aren't on the screen, as
    /// it can't say that itself. Each gets a row of its own above or below the view, in the
    /// order of the tree, as if the view went on. VoiceOver goes up and down by where things
    /// are, and would take them for something on the screen if they had the place of what's
    /// around them.
    private var placesOutOfView: [UInt32: PlaceOutOfView] {
        if let places = knownPlacesOutOfView { return places }
        var places: [UInt32: PlaceOutOfView] = [:]
        var parts: [SemanticTree.Node] = []
        func needsPlace(_ node: SemanticTree.Node) -> Bool { isOutOfView(node) && places[node.id] == nil }
        func visit(_ node: SemanticTree.Node, in area: SemanticTree.Bounds?) {
            let area = node.bounds ?? area
            if node.children.isEmpty || isOutOfView(node) && !hasPartsOutOfView(node) { return parts.append(node) }
            let start = parts.count
            children(of: node).forEach { visit($0.node, in: area) }
            guard let area else { return }
            let bottom = area.row + area.rows - 1
            // Above the next one on the screen.
            var next: (index: Int, bounds: SemanticTree.Bounds)?
            for index in (start..<parts.count).reversed() {
                if let bounds = parts[index].bounds {
                    next = (index, bounds)
                } else if let next, needsPlace(parts[index]) {
                    places[parts[index].id] = .init(col: next.bounds.col, row: area.row - (next.index - index), cols: next.bounds.cols, edge: area.row)
                }
            }
            // The others are below the last one on the screen, or below the area if nothing
            // in it is.
            var last: (index: Int, bounds: SemanticTree.Bounds)? = next == nil && node.bounds != nil ? (index: start - 1, bounds: area) : nil
            for index in start..<parts.count {
                if let bounds = parts[index].bounds {
                    last = (index, bounds)
                } else if let last, needsPlace(parts[index]) {
                    places[parts[index].id] = .init(col: last.bounds.col, row: bottom + index - last.index, cols: last.bounds.cols, edge: bottom)
                }
            }
        }
        if let root, let view {
            // A root that doesn't say where it is has the whole screen.
            let cell = view.semanticTreeFrame(column: 0, row: 0, columns: 1, rows: 1).size, screen = view.semanticTreeScreenFrame().size
            let all = cell.width > 0 && cell.height > 0
                ? SemanticTree.Bounds(col: 0, row: 0, cols: Int((screen.width / cell.width).rounded()), rows: Int((screen.height / cell.height).rounded())) : nil
            var node = root.node
            node.bounds = node.bounds ?? all
            visit(node, in: nil)
        }
        knownPlacesOutOfView = places
        return places
    }

    /// The nearest node around this one that says where it is. A table's row often
    /// does when its cells don't, and an outline around the row says more than one
    /// around the whole terminal.
    private func boundsAround(_ node: SemanticTree.Node) -> SemanticTree.Node? {
        var next = elements[node.id]
        while let element = next, element.node.id != tree?.root {
            next = element.parentID.flatMap { elements[$0] }
            if let next, next.node.bounds != nil || placesOutOfView[next.node.id] != nil { return next.node }
        }
        return nil
    }

    /// The smallest node at a point on the screen.
    @objc(hitTest:)
    func hitTest(_ point: NSPoint) -> SemanticTreeElement? {
        guard var element = root else { return nil }
        while let child = children(of: element.node).last(where: {
            $0.node.bounds != nil && frame(of: $0.node).contains(point)
        }) {
            element = child
        }
        return element
    }

    // MARK: Actions

    func accepts(_ name: String, _ node: SemanticTree.Node) -> Bool {
        guard let snapshot, !node.disabled else { return false }
        let text = name == "set_value" || name == "set_selection"
        return (text ? snapshot.acceptsTextActions : snapshot.acceptsNumericActions) && node.actions.contains(name)
    }

    @discardableResult
    func perform(_ name: String, _ data: [String: Any] = [:], on node: SemanticTree.Node) -> Bool {
        guard let view, tree != nil else { return false }
        view.semanticTreePerformAction(name, data: data, onNode: node.id)
        return true
    }

    /// VoiceOver's cursor got to an element, which may be out of view in something that
    /// scrolls. The program is asked once to show it: scrolling sends a new tree, and
    /// VoiceOver may then set the focus on the same element again. Nor does a program that
    /// scrolls on by itself, or a user who does, get pulled back.
    func cursorReached(_ element: SemanticTreeElement) {
        if element !== reached { scroll(to: element) }
    }

    /// VoiceOver also asks for this as its cursor gets to an element, right before or after
    /// it sets the focus there. That's one landing, so the program is only asked once.
    func scroll(to element: SemanticTreeElement) {
        if element === reached, scrolledToReached, now() - reachedAt < Self.scrollTime { return }
        reached = element
        scrolledToReached = accepts("scroll_into_view", element.node) && perform("scroll_into_view", on: element.node)
        reachedAt = now()
    }

    // MARK: Updates

    /// The tree changed, or there's something to announce. Programs can update
    /// far more often than anyone can listen, so this only looks at the latest
    /// tree once per pass of the run loop.
    @objc(updateWithSnapshot:announcements:)
    func update(_ snapshot: SemanticTreeSnapshot, announcements: [SemanticTreeAnnouncement]) {
        if snapshot.sessionID != sessionID {
            if self.snapshot?.sessionID == sessionID { sessionEndedAt = now() }
            sessionID = snapshot.sessionID
            sessionStartedAt = now()
        }
        if let question = snapshot.question { self.question = question }
        latest = snapshot.tree == nil ? nil : snapshot
        requests += announcements
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshing = false
            self?.refresh()
        }
    }

    func refresh() {
        guard !lingers else {
            planNews(changed: false, arrived: false, ticked: false, newItem: nil)
            return checkLater()
        }
        let old = snapshot
        // Another program's nodes are never the same, whatever their ids are.
        let sameProgram = old?.sessionID == latest?.sessionID
        let oldElements = elements
        let oldShown = shown
        let oldFocus = focused
        let oldWhereabouts = whereabouts()
        let oldItem = oldFocus.flatMap { activeItem(of: $0.node) }
        let oldNodes = elements.mapValues { $0.node }
        let oldText = liveText()
        let oldName = oldFocus.map { name(of: $0.node) }
        let oldDescription = oldFocus.flatMap { description(of: $0.node) }

        snapshot = latest

        elements = [:]
        knownPlacesOutOfView = nil
        tables = [:]
        for node in (tree?.nodes ?? [:]).values {
            // Programs may give an id to a different control once the old one
            // has gone, which is a new element as far as the platform knows.
            if sameProgram, let element = oldElements[node.id], element.node.role == node.role {
                element.node = node
                elements[node.id] = element
            } else {
                elements[node.id] = SemanticTreeElement(presenter: self, node: node)
            }
        }
        elements.values.forEach { $0.parentID = nil }
        for element in elements.values {
            for child in element.node.children {
                elements[child]?.parentID = element.node.id
            }
        }
        shown = []
        var visit = tree.map { [$0.root] } ?? []
        while let id = visit.popLast() {
            guard let node = elements[id]?.node else { continue }
            shown.insert(id)
            visit += node.children
        }

        let edited = focused.map { focus in
            sameProgram && focus.node.isTextField && oldNodes[focus.node.id].map { ($0.value ?? "") != (focus.node.value ?? "") } ?? false
        } ?? false
        if edited { typedAt = now() }
        suggestion = typedSuggestion(oldFocus: oldFocus, oldItem: oldItem, edited: edited, oldNodes: oldNodes)
        updateNewHeaders()
        notify(
            old: old, oldElements: oldElements, oldNodes: oldNodes, oldShown: oldShown,
            oldFocus: oldFocus, oldItem: oldItem
        )
        let arrived = focused != nil && focused !== oldFocus && sessionIsFocused
        if !sameProgram { (held, answer) = ([:], nil) }
        if old != nil, sameProgram, focused !== oldFocus, sessionIsFocused { focusMoves += 1 }
        if focused !== oldFocus { arrivedAt = now() }
        // What was already there when the program appeared isn't news.
        let changed = old != nil && sameProgram && holdChanges(from: oldText)
        introduce(from: oldWhereabouts)
        if sameProgram, let focus = focused, focus === oldFocus, let before = oldNodes[focus.node.id] {
            let word = focus.node.isRow && focus.node.checked != before.checked ? SemanticWords.checked(focus.node) : nil
            if !focus.node.hasSameState(as: before), word == nil { spokeAt = now() }
            // VoiceOver says nothing by itself when the focused element becomes invalid or busy.
            opening += [openingWord(for: focus.node, before: before)].compactMap { $0 } + SemanticWords.problems(of: focus.node, since: before)
            // What's wrong is in the description. It comes with a new name anyway.
            let description = description(of: focus.node)
            if focus.node.invalid, description != oldDescription, name(of: focus.node) == oldName { problem = description }
            if let text = word ?? newValue(of: focus, since: before) { answer = text }
            if name(of: focus.node) == oldName, description != oldDescription, let description, !description.isEmpty,
               describesKey(focus, since: before) { answer = description }
        }
        if !sameProgram { renames = SemanticRenames() }
        announceRenames()
        let ticked = focused.map { $0 === oldFocus && $0.node.checked != oldNodes[$0.node.id]?.checked } ?? false
        let item = focused.flatMap { activeItem(of: $0.node) }
        planNews(changed: changed, arrived: arrived, ticked: ticked, newItem: item !== oldItem ? item : nil)
    }

    /// Whether a key was pressed since the focus came here, so that what changes now
    /// is likely to come of it.
    private var hasAnsweredKey: Bool {
        let elapsed = sinceKey()
        return elapsed < 1 && now() - elapsed > arrivedAt
    }

    /// Whether a new description is all that a key did, such as "lines 2 to 9 of 59" after
    /// scrolling. VoiceOver isn't told about descriptions, and says whatever else is new.
    /// One that changes by itself, or while the user types, would be a nuisance.
    private func describesKey(_ focus: SemanticTreeElement, since old: SemanticTree.Node) -> Bool {
        let node = focus.node
        return hasAnsweredKey && !node.hasCaret && !node.invalid && !isLive(focus) && node.hasSameState(as: old)
            && node.value == old.value && node.num == old.num
    }

    /// The choice that an arrow key put in a combo box that can be typed in. VoiceOver
    /// takes it for an edit, and only reads the letters that differ from the last one.
    /// An item of its list is read by itself.
    private func newValue(of focus: SemanticTreeElement, since old: SemanticTree.Node) -> String? {
        let node = focus.node
        guard node.role == "combobox", node.isTextField, !node.protected, activeItem(of: node) == nil,
              node.value != old.value, let value = node.value, !value.isEmpty, lastKey == .moves, hasAnsweredKey else { return nil }
        return value
    }

    /// Nothing else says that a tree has lingered for long enough.
    private func checkLater() {
        guard !checkingLater else { return }
        checkingLater = true
        later(0.05) { [weak self] in
            guard let self else { return }
            checkingLater = false
            if latest == nil, snapshot != nil { refresh() }
        }
    }

    private struct CellPlace {
        let table: UInt32, id: UInt32, row: Int, col: Int
        let columnHeaders: String, rowHeaders: String
    }

    /// The headers to say with a cell that the focus moved to: the column's if
    /// that's another one than before, the row's if that is, and both for the
    /// first cell. VoiceOver only says them by itself when its own cursor moves.
    func newHeaders(of element: SemanticTreeElement) -> String? {
        newHeaders?.id == element.node.id ? newHeaders?.text : nil
    }

    private func updateNewHeaders() {
        // What was said stays while the user is elsewhere, and coming back is
        // like the first time.
        guard sessionIsFocused else { return cellPlace = nil }
        guard let element = focused, element.node.isCell, let table = table(around: element), let cell = table.cell(element) else {
            cellPlace = nil
            newHeaders = nil
            return
        }
        func text(_ headers: [SemanticTreeElement]) -> String {
            headers.map { header in
                let name = name(of: header.node)
                return name.isEmpty ? texts([header.node.id]) : name
            }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        let old = cellPlace?.table == table.id ? cellPlace : nil
        let now = CellPlace(
            table: table.id, id: element.node.id, row: cell.row, col: cell.col,
            columnHeaders: text(table.columnHeaders(at: cell.col)), rowHeaders: text(table.rowHeaders(at: cell.row)))
        cellPlace = now
        var newColumn = true, newRow = true
        if let old {
            // Rows that come or go can move the cell that the focus was on.
            let before = elements[old.id].flatMap { table.cell($0) }
            let moved = old.id != now.id
            newColumn = moved && (before?.col ?? old.col) != now.col || old.columnHeaders != now.columnHeaders
            newRow = moved && (before?.row ?? old.row) != now.row || old.rowHeaders != now.rowHeaders
            if !moved, !newColumn, !newRow { return }
        }
        // A header isn't its own.
        let parts = [newColumn && !cell.isColumnHeader ? now.columnHeaders : "", newRow && !cell.isRowHeader ? now.rowHeaders : ""]
        newHeaders = (now.id, parts.filter { !$0.isEmpty }.joined(separator: ", "))
        // VoiceOver asks for them as the focus moves. When its own cursor comes
        // back to the cell later on, it says the headers itself, and they would
        // be there twice.
        headerMoves += 1
        later(1) { [weak self, headerMoves] in
            guard let self, self.headerMoves == headerMoves else { return }
            newHeaders = nil
        }
    }

    private func notify(
        old: SemanticTreeSnapshot?,
        oldElements: [UInt32: SemanticTreeElement],
        oldNodes: [UInt32: SemanticTree.Node],
        oldShown: Set<UInt32>,
        oldFocus: SemanticTreeElement?,
        oldItem: SemanticTreeElement?
    ) {
        guard let view, old != nil || snapshot != nil else { return }

        let nodes = elements.mapValues { $0.node }
        var layoutChanged = old == nil || snapshot == nil || shown != oldShown
        var scrolledIn: SemanticTreeElement?
        for (id, element) in oldElements where elements[id] !== element {
            post(element, .uiElementDestroyed, nil)
            layoutChanged = true
        }
        for (id, element) in elements {
            guard let before = oldNodes[id], oldElements[id] === element else {
                layoutChanged = true
                continue
            }
            let now = element.node
            if before.children != now.children { layoutChanged = true }
            // A clock that ticks or a log that grows has another value, not another title.
            let isRenamed = before.ownLabel != now.ownLabel || now.label == nil && (before.labelledBy != now.labelledBy
                || now.labelledBy.contains { oldNodes[$0]?.label != nodes[$0]?.label || oldNodes[$0]?.value != nodes[$0]?.value })
            if isRenamed { post(element, .titleChanged, nil) }
            notifyText(of: element, from: before, to: now, isLeft: element === oldFocus && element !== focused)
            // What's in a field was rejected, or isn't any more, and something started or
            // stopped loading. Browsers post both, and AppKit has no names for them.
            // So that VoiceOver's cursor goes along. Only for the element that it's likely
            // to be on, because everything moves when a program scrolls.
            if element === focused, element === oldFocus, let old = before.bounds, let new = now.bounds, old != new {
                post(element, .moved, nil)
                if old.cols != new.cols || old.rows != new.rows { post(element, .resized, nil) }
            } else if element === reached, scrolledToReached, before.bounds != now.bounds {
                // It may not have had a place before.
                post(element, .moved, nil)
                post(element, .resized, nil)
                scrolledIn = element
            }
            if before.invalid != now.invalid { post(element, .init(rawValue: "AXInvalidStatusChanged"), nil) }
            if before.busy != now.busy { post(element, .init(rawValue: "AXElementBusyChanged"), nil) }
            if before.expanded != now.expanded, let expanded = now.expanded {
                // As in browsers, where a button that shows or hides something
                // sends the last one, which is kAXExpandedChangedNotification.
                let isRow = now.role == "treeitem" || now.role == "row"
                post(element, isRow ? expanded ? .rowExpanded : .rowCollapsed : .init(rawValue: "AXExpandedChanged"), nil)
            }
            let selected = selection(of: now, in: nodes)
            if selection(of: before, in: oldNodes) != selected, suggestion == nil || selected != suggestion.map({ [$0.node.id] }) {
                // VoiceOver would say the row's first cell and then the row, which has the focus.
                if focused !== oldFocus, let row = focused, row.node.role == "row", element.hasNamedRows, element.contains(row) { continue }
                post(element, element.hasRows ? .selectedRowsChanged : .selectedChildrenChanged, nil)
            }
        }
        let focus = focused
        // If what had the focus is gone, as when a menu closes, VoiceOver looks for
        // another place when the layout changes, and says that instead of the element
        // that gets the focus: "Files window". The focus is enough to go by then. The
        // first tree of a program needs both.
        let closed = focus != nil && focus !== oldFocus && old?.sessionID == snapshot?.sessionID && oldFocus.map { elements[$0.node.id] !== $0 } == true
        if let scrolledIn {
            // VoiceOver looks again at where things are, and so where its outline goes.
            post(view, .layoutChanged, [.uiElements: [scrolledIn]])
        } else if layoutChanged, !(closed && sessionIsFocused) {
            // Without a place to go to, VoiceOver may look for one itself, and
            // then it sometimes leaves the element that has the focus.
            let destination = focus !== oldFocus && sessionIsFocused ? focus : nil
            post(view, .layoutChanged, destination.map { [.uiElements: [$0]] })
        }

        if focus !== oldFocus, sessionIsFocused {
            post(focus ?? view, .focusedUIElementChanged, nil)
        }
        // The focus stays in the field, where the user is typing, so this is
        // how browsers say that another item is current. After typing, VoiceOver
        // would start on the item and then cut it off to echo the letter, so
        // it's announced instead.
        if suggestion == nil, let focus, let item = activeItem(of: focus.node), item !== oldItem, sessionIsFocused {
            post(focus, .selectedChildrenChanged, nil)
        }
    }

    /// Moves that come closer together than this are one, and it's told once the
    /// caret has rested. Otherwise VoiceOver gets a line for each repeat of a key
    /// that's held down, and can't say any of them.
    static let quickMove: TimeInterval = 0.25
    static let caretRest: TimeInterval = 0.15

    /// A key was pressed in the session. People skim with the arrow keys, and hear
    /// the beginning of every line, so these moves never wait.
    @objc func keyPressed(_ keyCode: UInt16) {
        switch keyCode {
        case 115, 116, 119, 121, 123...126: lastKey = .moves // Home, Page Up, End, Page Down and the arrows
        case 36, 48, 51, 76, 117: lastKey = .edits // Return, Tab, Delete, Enter and Forward Delete
        default: lastKey = .other
        }
    }

    /// Nil if the text was edited, or if the user isn't the one who does this.
    private func caretMove(
        from old: SemanticTree.Node,
        to new: SemanticTree.Node
    ) -> SemanticCaretMove? {
        guard sinceKey() < 5, let move = SemanticCaretMove(from: old, to: new) else { return nil }
        // A new line at the bottom looks like scrolling.
        return move.isOtherPart && lastKey == .edits ? nil : move
    }

    private func notifyText(
        of element: SemanticTreeElement,
        from before: SemanticTree.Node,
        to node: SemanticTree.Node,
        isLeft: Bool
    ) {
        let isInUse = element === focused && sessionIsFocused
        if element === focused, !isInUse || toldCaret.map({ $0.element !== element }) ?? false { toldCaret = nil }
        guard !isEqual(before.platformValue, node.platformValue) || before.sel != node.sel else { return }
        // Text that only shows an item of a list, say, has no caret.
        guard node.hasCaret, isInUse else {
            if !isEqual(before.platformValue, node.platformValue) { post(element, .valueChanged, nil) }
            // VoiceOver would read the line of the caret in a field that the user has just left.
            if before.sel != node.sel, node.hasCaret, !isLeft { post(element, .selectedTextChanged, nil) }
            return
        }
        caretMoves += 1
        let told = toldCaret?.node ?? before
        let time = now()
        if !node.hasSelection, let step = caretMove(from: before, to: node) {
            // The text went by under the caret, which is still on its line. The next
            // move is told from where VoiceOver thinks that it is.
            if !step.isMove { return toldCaret = (element, told) }
            let isQuick = time - caretMovedAt < Self.quickMove
            caretMovedAt = time
            if isQuick, lastKey != .moves {
                toldCaret = (element, told)
                later(Self.caretRest) { [weak self, caretMoves] in
                    guard let self, self.caretMoves == caretMoves, let told = toldCaret else { return }
                    toldCaret = nil
                    guard told.element === focused, sessionIsFocused else { return }
                    tellText(of: told.element, from: told.node, to: told.element.node)
                }
                return
            }
        }
        toldCaret = nil
        tellText(of: element, from: told, to: node)
    }

    private func tellText(
        of element: SemanticTreeElement,
        from before: SemanticTree.Node,
        to node: SemanticTree.Node
    ) {
        let isChanged = !isEqual(before.platformValue, node.platformValue)
        guard let move = caretMove(from: before, to: node), move.isMove,
              !node.hasSelection, !before.hasSelection || move.lines != 0 else {
            if isChanged { post(element, .valueChanged, nil) }
            if before.sel != node.sel { post(element, .selectedTextChanged, nil) }
            return
        }
        let line = node.caretLine, isBlank = line.allSatisfy(\.isWhitespace)
        // VoiceOver only reads the line if an arrow key took the caret to the next one or
        // the one before, in the same text, and says nothing at all about an empty one.
        // After a letter it takes the move for typing, and reads the word at the caret.
        guard move.isOtherPart || abs(move.lines) > 1 || (move.lines != 0 && (isBlank || lastKey != .moves)) else {
            return post(element, .selectedTextChanged, move.info)
        }
        // It compares the next move with the text and the caret that it was last told
        // about, so it needs both, although it reads the wrong thing for them. What was
        // moved to comes last, to cut that off.
        if isChanged { post(element, .valueChanged, nil) }
        post(element, .selectedTextChanged, nil)
        // It makes no sound for a space.
        announce(isBlank ? SemanticWords.blank : line, assertive: true)
    }

    private func isEqual(_ a: Any?, _ b: Any?) -> Bool {
        (a as? NSObject) == (b as? NSObject)
    }

    private func selection(
        of node: SemanticTree.Node,
        in nodes: [UInt32: SemanticTree.Node]
    ) -> [UInt32] {
        // An outline has all of its rows, also the ones inside other rows.
        guard node.role != "treeitem" else { return [] }
        var selected: [UInt32] = [], todo = Array(node.children.reversed()), seen = Set<UInt32>()
        while let id = todo.popLast() {
            guard seen.insert(id).inserted, let child = nodes[id] else { continue }
            if child.selected == true { selected.append(id) }
            if node.role == "tree", ["treeitem", "group", "rowgroup"].contains(child.role) { todo += child.children.reversed() }
        }
        return selected
    }

    // MARK: Announcements

    /// Where the focus was before an update, and what it was called.
    private struct Whereabouts {
        let focus: SemanticTreeElement?
        let item: SemanticTreeElement?
        let dialogs: [SemanticTreeElement]
        let place: SemanticTreeElement?
        let placeName: String?
    }

    private func whereabouts() -> Whereabouts {
        let focus = focused, place = place(around: focus)
        return Whereabouts(
            focus: focus, item: focus.flatMap { activeItem(of: $0.node) }, dialogs: dialogs(around: focus), place: place, placeName: place.map { name(of: $0.node) })
    }

    /// Nothing says by itself that the focus is now in a dialog or in another
    /// panel, only that it's on one of its buttons or items. If the dialog has the
    /// focus itself, that says it.
    private func introduce(from old: Whereabouts) {
        guard let focus = focused, !focus.node.isDialog else { return }
        let moved = focus !== old.focus
        // VoiceOver doesn't say an item of a combo box again if it was the last
        // one it said, not even when the user has typed in between.
        let item = focus.node.isItem ? text(of: focus.node) : nil
        let repeats = moved && item != nil && item == lastItem && old.focus?.node.role == "combobox"
        lastItem = item ?? lastItem
        let dialog = dialogs(around: focus).first
        let place = place(around: focus)
        var said: (() -> String?)?
        if moved, let dialog, !old.dialogs.contains(where: { $0 === dialog }) {
            said = { [weak self, weak dialog] in
                guard let self, let dialog, dialogs(around: focused).first === dialog else { return nil }
                return introduction(of: dialog.node)
            }
        } else if moved, let place, place !== old.place, name(of: place.node) != old.placeName {
            said = { [weak self, weak place] in
                guard let self, let place, self.place(around: focused) === place else { return nil }
                return name(of: place.node)
            }
        }
        // A search has its first result when it opens or soon after, and the
        // focus is in the field. From an item, the focus goes back to the field
        // when the user types, and then the item would talk over the echo.
        // One that comes from typing is said once the user pauses.
        let opens = !(old.focus?.node.isItem ?? false) && old.item == nil && activeItem(of: focus.node) != nil && suggestion == nil
        guard said != nil || opens || repeats else { return }
        // VoiceOver cuts off an announcement when it starts on the element that
        // has the focus. One that comes once it has started waits its turn. After
        // 300 ms it sometimes says nothing.
        later(0.15) { [weak self, weak focus, focusMoves] in
            guard let self else { return }
            var parts = [said?()]
            if repeats, let focus, focused === focus { parts = [text(of: focus.node), help(of: focus.node)] + parts }
            if opens, let focus, focused === focus, let item = activeItem(of: focus.node) {
                parts += [text(of: item.node), help(of: item.node)]
                if let text = textsAtUser()[item.node.id] { renames.saying(item.node.id, text, now: now()) }
            }
            if self.focusMoves == focusMoves { parts += takeNews() }
            let text = Self.joined(parts.compactMap { $0 })
            // VoiceOver starts on its hint for the item, which would come first.
            if !text.isEmpty { announce(text, assertive: repeats) }
        }
    }

    /// The item that's current now because of what the user typed, if it's
    /// another one than before. Programs can update the items after the field,
    /// even after the next key, so what counts is whether the last key changed
    /// the text or came right after one that did. The arrow keys don't change
    /// it, or they fill in the item itself.
    private func typedSuggestion(
        oldFocus: SemanticTreeElement?,
        oldItem: SemanticTreeElement?,
        edited: Bool,
        oldNodes: [UInt32: SemanticTree.Node]
    ) -> SemanticTreeElement? {
        guard let focus = focused, focus === oldFocus, let item = activeItem(of: focus.node) else {
            waitsForPause = false
            return nil
        }
        let id = item.node.id
        let isNew = item !== oldItem
        let isRenamed = !isNew && oldNodes[id].map { name(of: $0) != name(of: item.node) } ?? false
        if isNew || isRenamed { suggestedAt = now() }
        guard typedAt >= now() - max(sinceKey(), SemanticRenames.pause), focus.node.value != name(of: item.node),
              let text = textsAtUser()[id], !text.name.isEmpty
        else {
            // Another key made it current, so it doesn't have to wait.
            if isNew || isRenamed { waitsForPause = false }
            return nil
        }
        if isNew { renames.replace(oldItem?.node.id, with: id, saying: text) }
        let isCutOff = edited && renames.typed(id, text, now: now())
        if isNew || isRenamed || isCutOff { waitsForPause = true }
        return isNew ? item : nil
    }

    /// What the nodes that the user is at say: the focused one, and the current
    /// item of a text field. Live regions are announced anyway.
    private func textsAtUser() -> [UInt32: SemanticRenames.Text] {
        guard let focus = focused else { return [:] }
        var texts: [UInt32: SemanticRenames.Text] = [:]
        for element in [focus, activeItem(of: focus.node)].compactMap({ $0 }) where !isLive(element) {
            let node = element.node
            // The text of a log or a clock changes without being said, so it isn't news
            // along with a new name either.
            texts[node.id] = .init(
                role: node.role, name: name(of: node),
                value: node.isTextField || node.isTextGroup || node.protected || node.num != nil ? nil : node.value,
                description: description(of: node), help: help(of: node))
        }
        return texts
    }

    private func isLive(_ element: SemanticTreeElement) -> Bool {
        var next: SemanticTreeElement? = element
        while let element = next {
            if element.node.liveness != .off { return true }
            next = element.node.id == tree?.root ? nil : element.parentID.flatMap { elements[$0] }
        }
        return false
    }

    /// Say so when a node that the user is at gets another name. The platform
    /// is told, but VoiceOver keeps quiet about it.
    private func announceRenames() {
        let time = now()
        guard let wait = renames.update(textsAtUser(), now: time, keyAt: time - sinceKey(), waitsForPause: waitsForPause) else { return }
        later(wait) { [weak self] in self?.sayRenames() }
    }

    private func sayRenames() {
        let time = now(), texts = textsAtUser()
        var said: (id: UInt32, text: SemanticRenames.Text)?
        if let focus = focused, let item = activeItem(of: focus.node), let text = texts[item.node.id],
           renames.isDue(item.node.id, text, now: time) {
            let keyAt = time - sinceKey()
            let left = keyAt + SemanticRenames.pause - time
            if waitsForPause, left > 0.01 {
                renames.postpone(until: time + left)
                later(left) { [weak self] in self?.sayRenames() }
                return
            }
            // A key that neither changed the text nor the item, such as Return,
            // means that the user is done with it.
            if waitsForPause, typedAt < keyAt, suggestedAt < keyAt {
                renames.cancel(item.node.id, text)
            } else {
                said = (item.node.id, text)
            }
            waitsForPause = false
        }
        var interrupts = renameInterrupts()
        var parts = renames.say(texts, now: time)
        // VoiceOver only says the last of two, so what waits goes into the same
        // one, unless it has yet to begin on another element.
        let joins = joinsSuggestion && !renames.isWaiting
        if joins || !parts.isEmpty, !quiet.holdsAlerts || time >= quiet.until {
            joinsSuggestion = false
            interrupts = interrupts || isUrgent
            parts += takeNews()
        }
        let text = Self.joined(parts)
        if !text.isEmpty { announce(text, assertive: interrupts) }
        if let said { renames.saying(said.id, said.text, now: time) }
    }

    /// Whether a new name answers a key press, such as Play turning into Pause.
    /// VoiceOver would otherwise finish its hint about the button first, which
    /// takes seconds, and only say the last of the names that came meanwhile.
    /// It never cuts off what was said since the key, or the echo of typing.
    private func renameInterrupts() -> Bool {
        guard let focus = focused, !focus.node.isTextField else { return false }
        let elapsed = sinceKey()
        return elapsed < 1 && now() - elapsed > spokeAt
    }

    /// What each live region says.
    private func liveText() -> [UInt32: String] {
        elements.compactMapValues { element in
            guard element.node.liveness != .off, shown.contains(element.node.id) else { return nil }
            return text(of: element.node, withLive: false)
        }
    }

    /// What a node and everything in it says, with or without the live regions in
    /// it, which say what changes in them themselves.
    private func text(of node: SemanticTree.Node, withLive: Bool = true) -> String {
        let own = [node.label, node.protected ? nil : node.value].compactMap { $0 }
        let inside = children(of: node).filter { withLive || $0.node.liveness == .off }
        return (own + inside.map { text(of: $0.node, withLive: withLive) })
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// Keep what live regions say that's new until there's a good moment for it.
    /// Returns whether there is any.
    private func holdChanges(from old: [UInt32: String]) -> Bool {
        let new = liveText().filter { !$0.value.isEmpty && old[$0.key] != $0.value }
        held.merge(new) { $1 }
        return !new.isEmpty
    }

    /// How many announcements of live regions there can be in a second. The rest
    /// are put together (§12.7).
    static let liveLimit = 4
    /// How long an announcement waits for the tree that it may belong to.
    private static let treeDelay: TimeInterval = 0.05

    /// Decide when to say what waits. Of two announcements at once, VoiceOver only
    /// says the last, so all of it always goes into one.
    ///
    /// Choosing something in a menu closes it, so the focus moves in the same
    /// update as a status or an alert says what happened. VoiceOver would cut that
    /// off to say what has the focus now, so it waits until VoiceOver has begun on
    /// that. If the focus moves on before then, it waits again. `introduce` takes it
    /// along if it has something to say about the place that the focus is in now.
    ///
    /// Ticking an item often changes a count too, and a filter list has a new
    /// first result and a new count at once. If the count is announced right away,
    /// VoiceOver doesn't say "checked", or the result.
    private func planNews(changed: Bool, arrived: Bool, ticked: Bool, newItem: SemanticTreeElement?) {
        // Only the session in use gets to speak, and it's old news later on.
        guard sessionIsFocused else {
            plans += 1
            (held, requests, opening, problem, answer) = ([:], [], [], nil, nil)
            return
        }
        let time = now()
        let isTyping = waitsForPause && renames.isWaiting
        // What a live region says is announced anyway.
        let hasNewItem = newItem.map { !isLive($0) } ?? false
        if arrived {
            quiet = (time + SemanticRenames.delay, true)
        } else if isTyping {
            quiet.until = max(quiet.until, time + SemanticRenames.pause + 0.05)
        } else if ticked || hasNewItem {
            // An alert would cut "checked" off too, so it waits as after a focus change.
            quiet = (max(quiet.until, time + SemanticRenames.delay), true)
        }
        guard !held.isEmpty || !requests.isEmpty || !opening.isEmpty || problem != nil || answer != nil,
              arrived || isTyping || changed || !requests.isEmpty || !opening.isEmpty || problem != nil || answer != nil
        else { return }

        var due = time
        let isQuiet = quiet.until > time && (quiet.holdsAlerts || !isUrgent)
        if isQuiet { due = quiet.until }
        // A button turns from Pause into Start as a status says that the time is up. The
        // new name would cut that off, so it takes it along. This is only in case it doesn't.
        if !isTyping, let renameDue = renames.due, renameDue - time <= SemanticRenames.gapAfterKey {
            due = max(due, renameDue + 0.02)
        }
        // A program that says something about an update sends it on its own, and often first. The
        // tree that comes right after it would cut it off, so this waits for that and joins it.
        if !arrived, !changed, held.isEmpty, opening.isEmpty, problem == nil, answer == nil {
            due = max(due, time + Self.treeDelay)
        }
        // Only when nothing else has to be said, as that comes with it otherwise.
        liveAt.removeAll { time - $0 >= 1 }
        if requests.isEmpty, opening.isEmpty, problem == nil, answer == nil, liveAt.count >= Self.liveLimit {
            due = max(due, liveAt[liveAt.count - Self.liveLimit] + 1)
        }
        plans += 1
        let cutsOff = !(isQuiet && quiet.holdsAlerts)
        guard due > time else { return sayNews(cutsOff: cutsOff) }
        later(due - time) { [weak self, plans] in
            guard let self, self.plans == plans else { return }
            // The suggestion takes it along.
            if waitsForPause, renames.isWaiting { joinsSuggestion = true } else { sayNews(cutsOff: cutsOff) }
        }
    }

    /// `cutsOff` is whether something urgent may cut off what VoiceOver is saying.
    private func sayNews(cutsOff: Bool) {
        let assertive = cutsOff && isUrgent || answerInterrupts
        let text = Self.joined(takeNews())
        if !text.isEmpty { announce(text, assertive: assertive) }
    }

    /// Whether what waits is the answer to a key. VoiceOver would finish its hint first. It
    /// never cuts off what was said since the key.
    private var answerInterrupts: Bool {
        answer != nil && hasAnsweredKey && now() - sinceKey() > spokeAt
    }

    /// Whether an alert or an assertive announcement waits.
    private var isUrgent: Bool {
        requests.contains(where: \.assertive) || held.keys.contains { elements[$0]?.node.liveness == .assertive }
    }

    /// Everything that waits and is still true. Each is only said once.
    private func takeNews() -> [String] {
        let live = liveText()
        let changes = held.sorted { $0.key < $1.key }.filter { live[$0.key] == $0.value }.map(\.value)
        if !changes.isEmpty { liveAt.append(now()) }
        let messages = changes + requests.map(\.text)
        // An alert often says what's wrong as well.
        let wrong = problem.flatMap { problem in messages.contains { $0.contains(problem) } ? nil : problem }
        defer { (held, requests, opening, problem, answer) = ([:], [], [], nil, nil) }
        return opening + [answer, wrong].compactMap { $0 } + messages
    }

    /// One announcement from several, without saying the same thing twice.
    private static func joined(_ parts: [String]) -> String {
        var seen: Set<String> = []
        return parts.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ", ")
    }

    /// VoiceOver says by itself that a row opens or closes, but nothing for a
    /// button, not even with the notification that it gets from browsers. In a text
    /// field with a list, this would talk over what the user types.
    private func openingWord(for node: SemanticTree.Node, before old: SemanticTree.Node?) -> String? {
        guard let expanded = node.expanded, let before = old?.expanded, before != expanded,
              !node.isTextField, node.role != "treeitem", node.role != "row" else { return nil }
        return SemanticWords.state(expanded ? "expanded" : "collapsed")
    }

    /// Only the session in use gets to speak.
    private func announce(_ text: String, assertive: Bool) {
        guard sessionIsFocused, let window = view?.window else { return }
        spokeAt = now()
        // VoiceOver would drop this one for another that comes right after it.
        if quiet.until <= spokeAt { quiet.holdsAlerts = false }
        quiet.until = max(quiet.until, spokeAt + SemanticRenames.delay)
        let priority: NSAccessibilityPriorityLevel = assertive ? .high : .medium
        post(window, .announcementRequested, [.announcement: text, .priority: priority.rawValue])
    }
}

/// The words that VoiceOver itself uses for a state, in the user's language.
enum SemanticWords {
    private static let general = words(in: "SCRGeneral")
    static let invalid = general["invalidStatusGeneral"] ?? "invalid data"
    static let blank = state("blank")
    static let busy = words(in: "SCRBusyIndicator")["busy"] ?? "busy"

    static func state(_ english: String) -> String { general[english] ?? english }

    /// Whether a row is checked. VoiceOver says it for a checkbox, but doesn't read a row's value.
    static func checked(_ node: SemanticTree.Node) -> String? {
        guard node.isRow, let checked = node.checked else { return nil }
        switch checked {
        case .off: return state("unchecked")
        case .on: return state("checked")
        case .mixed: return general["mixedChecked"] ?? "mixed"
        }
    }

    /// What is invalid or busy in a node, and wasn't yet in the old one if there is one.
    static func problems(of node: SemanticTree.Node, since old: SemanticTree.Node? = nil) -> [String] {
        [node.invalid && old?.invalid != true ? invalid : nil, node.busy && old?.busy != true ? busy : nil].compactMap { $0 }
    }

    private static func words(in table: String) -> [String: String] {
        // Nothing depends on these files: without them, the words are in English.
        guard let url = Bundle(path: "/System/Library/PrivateFrameworks/ScreenReader.framework")?
            .url(forResource: table, withExtension: "loctable"),
              let languages = NSDictionary(contentsOf: url) as? [String: Any],
              let language = Bundle.preferredLocalizations(from: languages.keys.sorted(), forPreferences: Locale.preferredLanguages).first
        else { return [:] }
        return (languages[language] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
    }
}

/// Notices when another program gets the terminal, which ends the session of
/// the one before even if it crashed without a word (§6.5).
@objc(iTermSemanticTreeProcessWatcher)
class SemanticTreeProcessWatcher: NSObject {
    static let interval: TimeInterval = 1

    private let foregroundProcessGroup: () -> pid_t
    private let ended: (Int) -> Void
    private var sessionID = 0
    private var group: pid_t = -1
    private var timer: Timer?

    /// `foregroundProcessGroup` returns 0 or less if it can't tell.
    @objc init(foregroundProcessGroup: @escaping () -> pid_t, ended: @escaping (Int) -> Void) {
        self.foregroundProcessGroup = foregroundProcessGroup
        self.ended = ended
        super.init()
    }

    /// Takes the number of the session there is now, or 0 for none.
    @objc(watchSessionWithID:)
    func watch(_ sessionID: Int) {
        guard sessionID != self.sessionID else { return }
        self.sessionID = sessionID
        timer?.invalidate()
        timer = nil
        guard sessionID != 0 else { return }
        group = foregroundProcessGroup()
        guard group > 0 else { return }
        timer = .scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            check()
        }
    }

    private func check() {
        let now = foregroundProcessGroup()
        guard now > 0, now != group else { return }
        programDidExit()
    }

    @objc func programDidExit() {
        timer?.invalidate()
        timer = nil
        if sessionID != 0 { ended(sessionID) }
    }

    deinit {
        timer?.invalidate()
    }
}
