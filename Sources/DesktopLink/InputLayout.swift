import Foundation

enum InputEdge: String, CaseIterable, Sendable {
    case left, right

    var opposite: Self { self == .left ? .right : .left }
}

struct InputLayout: Sendable {
    static let jumpKeys = "control+alt+Return"
    static let returnKeys = "control+alt+Escape"
    static let jumpLabel = "⌃⌥↩"
    static let returnLabel = "⌃⌥Esc"

    let edge: InputEdge
    let shortcutsReady: Bool
    private let mac: String
    private let linux: String
    private let macLink: Int
    private let linuxLink: Int
    private let options: Range<Int>
    private let lines: [String]
    private let newline: String

    init(text: String, mac: String) throws {
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let lines = text.components(separatedBy: newline)
        let content = lines.map(Self.directive)
        let links = try Self.section("links", in: content)
        let options = try Self.section("options", in: content)
        let entries = links.filter { !content[$0].isEmpty }
        guard entries.count == 4,
              content[entries[0]].hasSuffix(":"), content[entries[2]].hasSuffix(":") else {
            throw LayoutError.unsupported
        }
        let first = String(content[entries[0]].dropLast())
        let second = String(content[entries[2]].dropLast())
        guard first != second, [first, second].contains(mac),
              [first, second].allSatisfy({ $0.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil })
        else { throw LayoutError.unsupported }
        let macLink = first == mac ? entries[1] : entries[3]
        let linuxLink = first == mac ? entries[3] : entries[1]
        let linux = first == mac ? second : first
        guard let out = Self.assignment(content[macLink]), let back = Self.assignment(content[linuxLink]),
              let edge = InputEdge(rawValue: out.key), back.key == edge.opposite.rawValue,
              out.value == linux, back.value == mac else { throw LayoutError.unsupported }
        let hasJump = try Self.hasShortcut(Self.jumpKeys, to: linux, in: options.map { content[$0] })
        let hasReturn = try Self.hasShortcut(Self.returnKeys, to: mac, in: options.map { content[$0] })
        self.edge = edge
        self.shortcutsReady = hasJump && hasReturn
        self.mac = mac
        self.linux = linux
        self.macLink = macLink
        self.linuxLink = linuxLink
        self.options = options
        self.lines = lines
        self.newline = newline
    }

    func setting(_ edge: InputEdge) throws -> String {
        var next = lines
        if self.edge != edge {
            for (index, direction) in [(macLink, edge), (linuxLink, edge.opposite)] {
                if let range = next[index].range(of: #"\b(left|right)(?=\s*=)"#, options: .regularExpression) {
                    next[index].replaceSubrange(range, with: direction.rawValue)
                }
            }
        }
        let existing = options.map { Self.directive(lines[$0]) }
        var additions: [String] = []
        for (keys, target) in [(Self.jumpKeys, linux), (Self.returnKeys, mac)]
            where try !Self.hasShortcut(keys, to: target, in: existing) {
            additions.append("  keystroke(\(keys)) = switchToScreen(\(target))")
        }
        next.insert(contentsOf: additions, at: options.upperBound)
        return next.joined(separator: newline)
    }

    private static func section(_ name: String, in lines: [String]) throws -> Range<Int> {
        let headers = lines.indices.filter { lines[$0] == "section: \(name)" }
        guard headers.count == 1, let header = headers.first,
              let end = lines[(header + 1)...].firstIndex(where: { $0 == "end" || $0.hasPrefix("section:") }),
              lines[end] == "end" else { throw LayoutError.unsupported }
        return (header + 1)..<end
    }

    private static func directive(_ line: String) -> String {
        String(line.prefix(while: { $0 != "#" })).trimmingCharacters(in: .whitespaces)
    }

    private static func assignment(_ line: String) -> (key: String, value: String)? {
        let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1])
    }

    private static func hasShortcut(_ keys: String, to target: String, in options: [String]) throws -> Bool {
        func normalized(_ keys: String) -> [String] {
            keys.lowercased().split(separator: "+").map {
                let key = $0.trimmingCharacters(in: .whitespaces)
                return key == "ctrl" ? "control" : key
            }.sorted()
        }
        let matches = options.compactMap(assignment).filter { item in
            item.key.hasPrefix("keystroke(") && item.key.hasSuffix(")")
                && normalized(String(item.key.dropFirst("keystroke(".count).dropLast())) == normalized(keys)
        }
        guard matches.count <= 1, matches.allSatisfy({ $0.value == "switchToScreen(\(target))" }) else {
            throw LayoutError.shortcutConflict
        }
        return !matches.isEmpty
    }

    enum LayoutError: LocalizedError {
        case unsupported, shortcutConflict, reloadFailed

        var errorDescription: String? {
            switch self {
            case .unsupported: "Layout controls need a Deskflow setup with one Mac and one Linux computer."
            case .shortcutConflict: "Deskflow already uses one of these shortcuts. Resolve the shortcut in Deskflow first."
            case .reloadFailed: "Deskflow couldn’t reload the arrangement. The previous configuration was restored."
            }
        }
    }
}
