import CoreGraphics
import Foundation

enum InputEdge: String, CaseIterable, Sendable {
    case left, right

    var opposite: Self { self == .left ? .right : .left }
}

/// Deskflow percentages run from the top of the virtual desktop to the bottom.
/// The receiver reports Linux bounds in logical pixels. AppKit uses points.
struct InputGeometry: Equatable, Sendable {
    let leftStart: Int
    let leftEnd: Int
    let rightStart: Int
    let rightEnd: Int
    let width: Int
    let height: Int

    init?(leftStart: Int, leftEnd: Int, rightStart: Int, rightEnd: Int, width: Int, height: Int) {
        guard width > 0, height > 0, Self.span(leftStart, leftEnd), Self.span(rightStart, rightEnd) else { return nil }
        self.leftStart = leftStart
        self.leftEnd = leftEnd
        self.rightStart = rightStart
        self.rightEnd = rightEnd
        self.width = width
        self.height = height
    }

    init?(macFrames frames: [CGRect]) {
        guard !frames.isEmpty, frames.allSatisfy({
            !$0.isEmpty && $0.minX.isFinite && $0.minY.isFinite && $0.maxX.isFinite && $0.maxY.isFinite
        }) else { return nil }
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        guard let width = Int(exactly: bounds.width.rounded()),
              let height = Int(exactly: bounds.height.rounded()) else { return nil }

        // AppKit's Y axis points up. Merge touching outer edges, keeping the longest
        // continuous run so the single link cannot land in a gap between displays.
        func edgeSpan(_ edge: InputEdge) -> (Int, Int) {
            let touching = frames.filter {
                edge == .left ? $0.minX == bounds.minX : $0.maxX == bounds.maxX
            }.sorted { $0.maxY > $1.maxY }
            var runs: [ClosedRange<CGFloat>] = []
            for frame in touching {
                let top = bounds.maxY - frame.maxY
                let bottom = bounds.maxY - frame.minY
                if let last = runs.last, top <= last.upperBound {
                    runs[runs.count - 1] = last.lowerBound...max(last.upperBound, bottom)
                } else {
                    runs.append(top...bottom)
                }
            }
            guard let run = runs.max(by: { $0.upperBound - $0.lowerBound < $1.upperBound - $1.lowerBound })
            else { return (0, 0) }
            return (Int((run.lowerBound * 100 / bounds.height).rounded(.up)),
                    Int((run.upperBound * 100 / bounds.height).rounded(.down)))
        }
        let left = edgeSpan(.left)
        let right = edgeSpan(.right)
        self.init(leftStart: left.0, leftEnd: left.1, rightStart: right.0, rightEnd: right.1,
                  width: width, height: height)
    }

    func span(on edge: InputEdge) -> (start: Int, end: Int) {
        edge == .left ? (leftStart, leftEnd) : (rightStart, rightEnd)
    }

    private static func span(_ start: Int, _ end: Int) -> Bool {
        (0...100).contains(start) && (0...100).contains(end) && end > start
    }
}

/// The existing status refresh drives Linux polling. A Mac notification can
/// bring the next check forward, but a burst can only defer it for two seconds.
struct InputAlignmentSchedule {
    private var nextCheck: TimeInterval = 0
    private var burstStart: TimeInterval?

    mutating func displayChanged(now: TimeInterval) -> TimeInterval {
        let start = burstStart ?? now
        burstStart = start
        nextCheck = min(start + 2, now + 0.4)
        return max(0, nextCheck - now)
    }

    func isSettling(now: TimeInterval) -> Bool {
        burstStart != nil && now < nextCheck
    }

    mutating func begin(now: TimeInterval, connected: Bool, busy: Bool) -> Bool {
        guard connected else {
            self = Self()
            return false
        }
        guard !busy, now >= nextCheck else { return false }
        nextCheck = now + 12
        burstStart = nil
        return true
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

    /// Deskflow's left-hand range controls departure, the right-hand range controls arrival.
    func rewritingLinks(_ edge: InputEdge, mac: InputGeometry, linux: InputGeometry) -> String {
        let local = mac.span(on: edge)
        let remote = linux.span(on: edge.opposite)
        var next = lines
        replacingLink(at: macLink, edge: edge, from: local, to: remote, in: &next)
        replacingLink(at: linuxLink, edge: edge.opposite, from: remote, to: local, in: &next)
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
        guard let assignment = assignment(line), let direction = rangedName(assignment.key),
              let edge = InputEdge(rawValue: direction), let target = rangedName(assignment.value) else { return nil }
        return (edge, target)
    }

    /// Both a direction and a destination may end with a percentage range.
    private static func rangedName(_ token: String) -> String? {
        guard let open = token.firstIndex(of: "(") else { return token }
        guard token.hasSuffix(")"), open > token.startIndex else { return nil }
        let body = token[token.index(after: open)..<token.index(before: token.endIndex)]
        let parts = body.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let start = percent(parts[0]), let end = percent(parts[1]), end > start else { return nil }
        return String(token[..<open])
    }

    private static func percent(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0 >= "0" && $0 <= "9" }),
              let value = Int(text), value <= 100 else { return nil }
        return value
    }

    private func replacingLink(at index: Int, edge: InputEdge, from: (Int, Int), to: (Int, Int), in lines: inout [String]) {
        func suffix(_ span: (Int, Int)) -> String {
            span == (0, 100) ? "" : "(\(span.0),\(span.1))"
        }
        var line = lines[index]
        guard let link = Self.assignment(Self.directive(line)), let name = Self.rangedName(link.value),
              let equal = line.firstIndex(of: "="),
              let destination = line.range(of: link.value, range: equal..<line.endIndex) else { return }
        line.replaceSubrange(destination, with: name + suffix(to))
        if let source = line.range(of: link.key) {
            line.replaceSubrange(source, with: edge.rawValue + suffix(from))
        }
        lines[index] = line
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
