import Foundation

enum InputEdge: String, CaseIterable, Sendable {
    case left, right

    var opposite: Self { self == .left ? .right : .left }
}

struct InputLayout: Sendable {
    let edge: InputEdge
    private let macLink: Int
    private let linuxLink: Int
    private let lines: [String]
    private let newline: String

    init(text: String, mac: String) throws {
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let lines = text.components(separatedBy: newline)
        let content = lines.map(Self.directive)
        let links = try Self.section("links", in: content)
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
        self.edge = edge
        self.macLink = macLink
        self.linuxLink = linuxLink
        self.lines = lines
        self.newline = newline
    }

    func setting(_ edge: InputEdge) -> String {
        guard self.edge != edge else { return lines.joined(separator: newline) }
        var next = lines
        for (index, direction) in [(macLink, edge), (linuxLink, edge.opposite)] {
            if let range = next[index].range(of: #"\b(left|right)(?=\s*=)"#, options: .regularExpression) {
                next[index].replaceSubrange(range, with: direction.rawValue)
            }
        }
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

    enum LayoutError: LocalizedError {
        case unsupported, reloadFailed

        var errorDescription: String? {
            switch self {
            case .unsupported: "Mouse layout needs one Mac and one Linux computer linked along their left and right edges."
            case .reloadFailed: "Fox Ferry couldn’t apply the new mouse layout. Check your arrangement and try again."
            }
        }
    }
}
