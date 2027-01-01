//
//  iTermSemanticTree.swift
//  iTerm2SharedARC
//
//  The tree model of the Semantic Tree Protocol (OSC 508), and how updates
//  change it. See §7 and §8 of https://osc508.github.io/spec/.
//
//  A tree is text that a program wrote, so nothing here trusts it: every limit
//  is enforced, and an update that breaks one is rejected whole. A field that
//  can't be used is ignored instead (§8.6).
//

import Foundation

/// Why a message was discarded. Never has any part of the message in it,
/// because trees are private and this gets logged.
enum SemanticTreeError: Error {
    /// It didn't arrive whole or isn't a JSON object. As if it never came.
    case incomplete
    /// It arrived whole and breaks a rule.
    case invalid(String)
}

struct SemanticTree {
    static let maxNodes = 10_000
    static let maxDepth = 64
    static let maxChildren = 2000
    static let maxTextBytes = 1024
    static let maxValueBytes = 16 * 1024
    static let maxCustomActions = 16
    static let maxRelated = 16
    static let maxID = Int(UInt32.max)

    enum Checked {
        case off, on, mixed
    }

    enum Live: String {
        case off, polite, assertive
    }

    struct CustomAction: Equatable {
        var id: Int
        var label: String
    }

    /// A caret or selection, in code points. Either end may come first.
    struct Selection: Equatable {
        var anchor: Int
        var focus: Int
    }

    /// In cells, relative to the region.
    struct Bounds: Equatable {
        var col: Int
        var row: Int
        var cols: Int
        var rows: Int
    }

    /// The part of the screen that an inline program draws.
    struct Region: Equatable {
        var rows: Int
        /// The row of the region that the cursor is on after each frame.
        var cursor: Int
    }

    enum HasPopup: String {
        case menu, listbox, tree, grid, dialog
    }

    enum Orientation: String {
        case horizontal, vertical

        /// On any other role it means nothing.
        static let roles: Set = ["slider", "tablist", "toolbar", "menubar", "separator", "scrollbar", "listbox", "menu", "tree", "radiogroup"]
    }

    struct Node {
        var id: UInt32
        var role = "generic"
        var label: String?
        var value: String?
        var description: String?
        var placeholder: String?
        var children: [UInt32] = []
        var actions: [String] = []
        var customActions: [CustomAction] = []
        var selected: Bool?
        var checked: Checked?
        var expanded: Bool?
        var pressed: Bool?
        /// What it opens.
        var hasPopup: HasPopup?
        /// Which way it goes, if the program says so.
        var orientation: Orientation?
        var busy = false
        var disabled = false
        var required = false
        var invalid = false
        var protected = false
        var multiline = false
        var multiselectable = false
        var readonly = false
        var num: Double?
        var min: Double?
        var max: Double?
        var step: Double?
        var pos: Int?
        var size: Int?
        var level: Int?
        var rows: Int?
        var cols: Int?
        var row: Int?
        var col: Int?
        var live: Live?
        var labelledBy: [UInt32] = []
        var describedBy: [UInt32] = []
        var controls: [UInt32] = []
        var active: UInt32?
        var sel: Selection?
        var bounds: Bounds?
        var lang: String?
    }

    var name: String
    var seq: Int
    var root: UInt32
    /// The root if the program named a node that doesn't exist.
    var focus: UInt32
    /// Whether the tree stands in for the text on screen, or adds to it.
    var replacesText: Bool
    /// Nil for a fullscreen program.
    var region: Region?
    /// All reachable from the root, each with one parent and only children that
    /// exist.
    var nodes: [UInt32: Node]
}

// MARK: - Reading JSON

private extension SemanticTreeJSON {
    var id: UInt32? {
        int(in: 1...SemanticTree.maxID).map(UInt32.init)
    }

    /// Whether a field is missing, or null, which counts as the same.
    func lacks(_ key: String) -> Bool {
        self[key]?.isNull ?? true
    }

    /// A list that the tree depends on, so it can't be ignored if it's wrong.
    func requiredList(_ key: String) throws -> [SemanticTreeJSON] {
        if lacks(key) { return [] }
        guard let list = self[key]?.array else { throw SemanticTreeError.invalid("\(key) isn't a list") }
        return list
    }
}

extension SemanticTree {
    /// Rejects control characters, and replaces each bidirectional override and
    /// isolate. They're replaced rather than removed so that offsets into the
    /// text stay valid (§12.1).
    static func clean(_ text: String, maxBytes: Int = maxTextBytes, multiline: Bool = false) throws -> String {
        guard text.utf8.count <= maxBytes else { throw SemanticTreeError.invalid("text too long") }
        var hasBidi = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0a:
                if !multiline { throw SemanticTreeError.invalid("control character") }
            case 0...0x1f, 0x7f...0x9f:
                throw SemanticTreeError.invalid("control character")
            case 0x202a...0x202e, 0x2066...0x2069:
                hasBidi = true
            default:
                break
            }
        }
        guard hasBidi else { return text }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x202a...0x202e, 0x2066...0x2069: result.append("\u{200b}")
            default: result.append(scalar)
            }
        }
        return String(result)
    }

    /// Reads a payload. One that isn't a JSON object counts as not having
    /// arrived (§3.3).
    static func decode(_ data: Data) throws -> SemanticTreeJSON {
        guard let json = SemanticTreeJSON(data), case .object = json else { throw SemanticTreeError.incomplete }
        return json
    }

    // MARK: Updates

    /// The tree after an update to `old`, which is left alone.
    static func applying(_ update: SemanticTreeJSON, to old: SemanticTree?) throws -> SemanticTree {
        let full = update["full"]?.bool ?? false
        guard let seq = update["seq"]?.int(in: 0...(1 << 53) - 1) else {
            throw SemanticTreeError.invalid("bad seq")
        }
        let base = full ? nil : old
        if !full {
            guard let base, seq == base.seq + 1 else { throw SemanticTreeError.invalid("out of sequence") }
        }

        guard let name = try update["name"]?.string.map({ try clean($0) }) ?? base?.name else {
            throw SemanticTreeError.invalid("no name")
        }
        var root = base?.root
        if !update.lacks("root") {
            root = update["root"]?.id
            if root == nil { throw SemanticTreeError.invalid("bad root") }
        }
        guard let root else { throw SemanticTreeError.invalid("no root") }
        // One that can't be an id names no node, like 0.
        guard let focus = update["focus"]?.int().map({ UInt32(exactly: $0) ?? 0 }) ?? base?.focus else {
            throw SemanticTreeError.invalid("no focus")
        }

        var replacesText = base?.replacesText ?? true
        switch update["presentation"]?.string {
        case "replace": replacesText = true
        case "supplement": replacesText = false
        default: break
        }
        // One that's absent or can't be used leaves it alone, and null clears it.
        var region = base?.region
        if update["region"]?.isNull == true {
            region = nil
        } else if let new = Region(update["region"]) {
            region = new
        }

        let sent = try update.requiredList("nodes")
        guard sent.count <= maxNodes else { throw SemanticTreeError.invalid("too many nodes") }
        var nodes = base?.nodes ?? [:]
        var ids = Set<UInt32>()
        for raw in sent {
            let node = try Node(raw)
            guard ids.insert(node.id).inserted else { throw SemanticTreeError.invalid("node sent twice") }
            nodes[node.id] = node
        }
        for raw in try update.requiredList("removed") {
            guard let id = raw.int() else { throw SemanticTreeError.invalid("bad id in removed") }
            if let id = UInt32(exactly: id) { nodes[id] = nil }
        }

        let reachable = try reachable(from: root, in: nodes)
        return SemanticTree(name: name, seq: seq, root: root, focus: reachable[focus] == nil ? root : focus,
                            replacesText: replacesText, region: region, nodes: reachable)
    }

    /// The nodes below the root. Accessibility APIs can't take a node with two
    /// parents, or a cycle.
    private static func reachable(from root: UInt32, in nodes: [UInt32: Node]) throws -> [UInt32: Node] {
        var result: [UInt32: Node] = [:]
        var seen: Set<UInt32> = [root]
        var todo = [(id: root, depth: 1)]
        while let (id, depth) = todo.popLast() {
            guard let node = nodes[id] else { throw SemanticTreeError.invalid("child or root that doesn't exist") }
            guard depth <= maxDepth else { throw SemanticTreeError.invalid("too deep") }
            result[id] = node
            for child in node.children {
                guard seen.insert(child).inserted else { throw SemanticTreeError.invalid("node with two parents") }
                todo.append((child, depth + 1))
            }
        }
        guard result.count <= maxNodes else { throw SemanticTreeError.invalid("too many nodes") }
        return result
    }
}

extension SemanticTree.Region {
    init?(_ json: SemanticTreeJSON?) {
        guard let json, let rows = json["rows"]?.int(in: 1...65535) else { return nil }
        self.rows = rows
        cursor = json["cursor"]?.int(in: 0...rows - 1) ?? rows - 1
    }
}

extension SemanticTree.Selection {
    init?(_ json: SemanticTreeJSON?) {
        guard let json,
              let anchor = json["anchor"]?.int(in: 0...SemanticTree.maxID),
              let focus = json["focus"]?.int(in: 0...SemanticTree.maxID)
        else { return nil }
        self.anchor = anchor
        self.focus = focus
    }
}

extension SemanticTree.Bounds {
    init?(_ json: SemanticTreeJSON?) {
        guard let list = json?.array, list.count == 4,
              let col = list[0].int(in: -65535...65535), let row = list[1].int(in: -65535...65535),
              let cols = list[2].int(in: 0...65535), let rows = list[3].int(in: 0...65535)
        else { return nil }
        self.init(col: col, row: row, cols: cols, rows: rows)
    }
}

extension SemanticTree.Node {
    /// Leaves out what can't be used. Only a mistake in what the tree's shape
    /// depends on, a broken limit or a control character is an error.
    init(_ raw: SemanticTreeJSON) throws {
        guard case .object = raw else { throw SemanticTreeError.invalid("node isn't an object") }
        guard let id = raw["id"]?.id else { throw SemanticTreeError.invalid("bad node id") }
        self.id = id

        func text(_ key: String) throws -> String? {
            try raw[key]?.string.map { try SemanticTree.clean($0) }
        }
        func bool(_ key: String) -> Bool { raw[key]?.bool ?? false }
        func count(_ key: String, from least: Int = 0) -> Int? { raw[key]?.int(in: least...SemanticTree.maxID) }
        // Only the first different ids count, up to a limit.
        func ids(_ key: String) -> [UInt32] {
            var ids: [UInt32] = []
            for item in raw[key]?.array ?? [] {
                guard let id = item.id, !ids.contains(id) else { continue }
                ids.append(id)
                if ids.count == SemanticTree.maxRelated { break }
            }
            return ids
        }
        // Programs that are already out send the names from before draft 0.3.22.
        func renamed(_ key: String, from old: String) -> SemanticTreeJSON? { raw.lacks(key) ? raw[old] : raw[key] }

        if let role = raw["role"]?.string { self.role = try SemanticTree.clean(role, maxBytes: .max) }
        let children = try raw.requiredList("children")
        guard children.count <= SemanticTree.maxChildren else { throw SemanticTreeError.invalid("too many children") }
        self.children = try children.map {
            guard let id = $0.id else { throw SemanticTreeError.invalid("bad child id") }
            return id
        }

        label = try text("label")
        description = try text("description")
        placeholder = try text("placeholder")
        lang = try text("lang")
        selected = raw["selected"]?.bool
        expanded = raw["expanded"]?.bool
        pressed = raw["pressed"]?.bool
        if let checked = raw["checked"]?.bool {
            self.checked = checked ? .on : .off
        } else if raw["checked"]?.string == "mixed" {
            // These are either on or off.
            checked = ["radio", "menuitemradio", "switch"].contains(role) ? .off : .mixed
        }
        hasPopup = raw["has_popup"]?.string.flatMap(SemanticTree.HasPopup.init(rawValue:))
        if SemanticTree.Orientation.roles.contains(role) {
            orientation = raw["orientation"]?.string.flatMap(SemanticTree.Orientation.init(rawValue:))
        }
        busy = bool("busy")
        disabled = bool("disabled")
        required = bool("required")
        invalid = bool("invalid")
        multiline = bool("multiline")
        multiselectable = bool("multiselectable")
        readonly = bool("readonly")
        num = raw["num"]?.double
        min = raw["min"]?.double
        max = raw["max"]?.double
        step = raw["step"]?.double
        pos = count("pos", from: 1)
        size = count("size")
        level = count("level", from: 1)
        rows = count("rows")
        cols = count("cols")
        row = count("row")
        col = count("col")
        live = raw["live"]?.string.flatMap(SemanticTree.Live.init(rawValue:))
        labelledBy = ids("labelled_by")
        describedBy = ids("described_by")
        controls = ids("controls")
        active = renamed("active_descendant", from: "active")?.id
        bounds = SemanticTree.Bounds(raw["bounds"])

        for name in (raw["actions"]?.array ?? []).compactMap({ $0.string }) {
            _ = try SemanticTree.clean(name, maxBytes: .max)
            // One from a later version of the protocol could never be sent.
            if SemanticTreeAction.isStandard(name) { actions.append(name) }
        }
        let customActions = raw["custom_actions"]?.array ?? []
        guard customActions.count <= SemanticTree.maxCustomActions else {
            throw SemanticTreeError.invalid("too many custom actions")
        }
        for action in customActions {
            guard let id = action["id"]?.int(in: 1...65535), let label = action["label"]?.string else { continue }
            self.customActions.append(.init(id: id, label: try SemanticTree.clean(label)))
        }

        // Any mistake counts as true, so that it can't expose a password.
        protected = ["secret", "protected"].contains { !raw.lacks($0) && raw[$0]?.bool != false }
        if !protected {
            value = try raw["value"]?.string.map {
                try SemanticTree.clean($0, maxBytes: SemanticTree.maxValueBytes, multiline: takesNewlines)
            }
            sel = SemanticTree.Selection(renamed("selection", from: "sel"))
        }
    }

    /// Whether the value may have newlines and tabs in it.
    var takesNewlines: Bool {
        multiline || ["document", "code", "log"].contains(role)
    }
}

/// The names and codes of actions (§9.1).
enum SemanticTreeAction {
    static let numeric: [String: Int] = [
        "click": 1, "focus": 2, "expand": 3, "collapse": 4, "increment": 5, "decrement": 6,
        "scroll_into_view": 7, "scroll_up": 8, "scroll_down": 9, "show_context_menu": 10, "dismiss": 11,
    ]
    static let custom = 12
    /// These are sent as OSC, which programs opt in to.
    static let text: Set<String> = ["set_value", "set_selection"]

    static func isStandard(_ name: String) -> Bool {
        numeric[name] != nil || text.contains(name)
    }
}
