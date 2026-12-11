import Foundation

enum InputEdge: String, CaseIterable, Sendable {
    case left, right

    var opposite: Self { self == .left ? .right : .left }
}

/// Percentages returned by the Linux `input-geometry` action. Each pair is inclusive,
/// `end` is greater than `start`, and `0...100` is the whole edge. `width` and `height`
/// are the bounding box in pixels.
struct InputGeometry: Equatable, Sendable {
    let leftStart: Int
    let leftEnd: Int
    let rightStart: Int
    let rightEnd: Int
    let width: Int
    let height: Int

    init?(leftStart: Int, leftEnd: Int, rightStart: Int, rightEnd: Int, width: Int, height: Int) {
        guard Self.span(leftStart, leftEnd), Self.span(rightStart, rightEnd) else { return nil }
        self.leftStart = leftStart
        self.leftEnd = leftEnd
        self.rightStart = rightStart
        self.rightEnd = rightEnd
        self.width = width
        self.height = height
    }

    /// The Linux edge that faces the Mac. Mac on the right faces Linux's left edge.
    func linuxSpan(facing macEdge: InputEdge) -> (start: Int, end: Int) {
        macEdge == .right ? (leftStart, leftEnd) : (rightStart, rightEnd)
    }

    private static func span(_ start: Int, _ end: Int) -> Bool {
        (0...100).contains(start) && (0...100).contains(end) && end > start
    }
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
        guard let out = Self.endpoint(content[macLink]), let back = Self.endpoint(content[linuxLink]),
              out.edge.opposite == back.edge, out.value == linux, back.value == mac else { throw LayoutError.unsupported }
        self.edge = out.edge
        self.macLink = macLink
        self.linuxLink = linuxLink
        self.lines = lines
        self.newline = newline
    }

    func setting(_ edge: InputEdge) -> String {
        guard self.edge != edge else { return lines.joined(separator: newline) }
        var next = lines
        for (index, direction) in [(macLink, edge), (linuxLink, edge.opposite)] {
            if let range = next[index].range(of: #"\b(left|right)(?=(?:\([0-9]+,[0-9]+\))?\s*=)"#, options: .regularExpression) {
                next[index].replaceSubrange(range, with: direction.rawValue)
            }
        }
        return next.joined(separator: newline)
    }

    /// Rewrite only the two link directions. The Mac side of the shared edge is the whole
    /// edge; the Linux side uses the span of the edge that faces the Mac.
    func rewritingLinks(_ edge: InputEdge, geometry: InputGeometry) -> String {
        let span = geometry.linuxSpan(facing: edge)
        var next = lines
        replacingLink(at: macLink, with: edge.rawValue, in: &next)
        replacingLink(at: linuxLink, with: Self.linkToken(edge.opposite, span.start, span.end), in: &next)
        return next.joined(separator: newline)
    }

    /// Stop relative deltas from accumulating. Creates `section: options` only when it is absent.
    func disablingRelativeMouseMoves() -> String {
        var next = lines
        let content = next.map(Self.directive)
        if let options = try? Self.section("options", in: content) {
            var found = false
            let indent = Self.sectionIndent(next, options)
            for index in options where Self.assignment(content[index])?.key == "relativeMouseMoves" {
                found = true
                if Self.assignment(content[index])?.value == "false" { continue }
                next[index] = Self.falseRelativeMouseLine(next[index])
            }
            if !found {
                next.insert("\(indent)relativeMouseMoves = false", at: options.upperBound)
            }
        } else if !content.contains("section: options") {
            let block = ["section: options", "  relativeMouseMoves = false", "end"]
            if next.last?.isEmpty == true {
                next.insert(contentsOf: block, at: next.index(before: next.endIndex))
            } else {
                next.append(contentsOf: block)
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

    private static func endpoint(_ line: String) -> (edge: InputEdge, value: String)? {
        guard let assignment = assignment(line), let link = linkEndpoint(assignment.key) else { return nil }
        return (link.edge, assignment.value)
    }

    /// `left`, `right`, `left(0,74)`, or `right(12,90)`. A bare side is the whole edge.
    private static func linkEndpoint(_ key: String) -> (edge: InputEdge, start: Int, end: Int)? {
        let name: Substring
        let start: Int
        let end: Int
        if let open = key.firstIndex(of: "(") {
            guard key.hasSuffix(")"), open > key.startIndex else { return nil }
            let body = key[key.index(after: open)..<key.index(before: key.endIndex)]
            let parts = body.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2, let parsedStart = percent(parts[0]), let parsedEnd = percent(parts[1]),
                  parsedEnd > parsedStart else { return nil }
            name = key[..<open]
            start = parsedStart
            end = parsedEnd
        } else {
            name = Substring(key)
            start = 0
            end = 100
        }
        guard let edge = InputEdge(rawValue: String(name)) else { return nil }
        return (edge, start, end)
    }

    private static func percent(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0 >= "0" && $0 <= "9" }),
              let value = Int(text), value <= 100 else { return nil }
        return value
    }

    private static func linkToken(_ edge: InputEdge, _ start: Int, _ end: Int) -> String {
        start == 0 && end == 100 ? edge.rawValue : "\(edge.rawValue)(\(start),\(end))"
    }

    private func replacingLink(at index: Int, with token: String, in lines: inout [String]) {
        let pattern = #"\b(?:left|right)(?:\([0-9]+,[0-9]+\))?(?=\s*=)"#
        guard let range = lines[index].range(of: pattern, options: .regularExpression) else { return }
        lines[index].replaceSubrange(range, with: token)
    }

    private static func sectionIndent(_ lines: [String], _ range: Range<Int>) -> String {
        for index in range {
            let line = lines[index]
            guard !directive(line).isEmpty else { continue }
            return String(line.prefix(while: { $0 == " " || $0 == "\t" }))
        }
        return "  "
    }

    private static func falseRelativeMouseLine(_ line: String) -> String {
        let indent = line.prefix(while: { $0 == " " || $0 == "\t" })
        guard let hash = line.firstIndex(of: "#") else { return "\(indent)relativeMouseMoves = false" }
        return "\(indent)relativeMouseMoves = false \(line[hash...])"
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
