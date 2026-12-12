import Darwin
import Foundation

struct InputStatus: Equatable, Sendable {
    let serverRunning: Bool
    let tunnelRunning: Bool
    let connected: Bool
    var reconnecting = false

    var title: String {
        if reconnecting { return "Reconnecting keyboard sharing…" }
        if connected { return "Connected" }
        if !serverRunning { return "Input paused" }
        if !tunnelRunning { return "Tunnel offline" }
        return "Waiting for Linux"
    }

    /// Sharing works and no repair is in flight, so dependent features such as
    /// clipboard sync can run without racing a restart.
    var usable: Bool { connected && !reconnecting }

    func justConnected(after previous: Self?) -> Bool {
        previous?.connected == false && connected
    }
}

struct InputLink: Equatable, Sendable {
    let serverPID: String?
    let tunnelPID: String?
    let connected: Bool

    var status: InputStatus {
        InputStatus(serverRunning: serverPID != nil, tunnelRunning: tunnelPID != nil, connected: connected)
    }
}

struct InputRecovery {
    private var previous: InputLink?
    private var restartPending = false
    private var attempts = 0
    private var retryAfter: TimeInterval = 0
    private var lostSamples = 0

    /// One late `lsof` sample must not restart a session that already healed.
    static let lostSamplesBeforeRestart = 2

    mutating func requestRestart() {
        restartPending = true
        attempts = 0
        retryAfter = 0
    }

    /// Keep a latched restart for a later poll without counting it as a failure.
    mutating func deferRestart() {
        restartPending = true
    }

    mutating func shouldRestart(for link: InputLink, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if let previous {
            let replacedTunnel = previous.tunnelPID != nil && previous.tunnelPID != link.tunnelPID
            if link.connected {
                lostSamples = 0
            } else if previous.connected || lostSamples > 0 {
                lostSamples += 1
            }
            if link.serverPID == nil || link.tunnelPID == nil { lostSamples = 0 }
            if replacedTunnel {
                requestRestart()
            } else if lostSamples >= Self.lostSamplesBeforeRestart, !restartPending {
                lostSamples = 0
                requestRestart()
            }
        }
        previous = link
        guard restartPending, now >= retryAfter, link.connected,
              link.serverPID != nil, link.tunnelPID != nil else { return false }
        restartPending = false
        attempts += 1
        return true
    }

    mutating func restartFailed(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard attempts < 3 else { return }
        restartPending = true
        retryAfter = now + 8
    }
}

/// How long to wait before asking Linux to restart its input client again.
/// Pure so the checks script covers the escalation without touching the network.
struct InputReconnectBackoff: Equatable, Sendable {
    static let delays: [TimeInterval] = [10, 30, 60]
    static let attemptLimit = 3

    private(set) var failures = 0

    /// The automatic path stops after the cap so a stale log line cannot drop a
    /// live session every minute. A fresh accept or a manual reconnect resets it.
    var canAttempt: Bool { failures < Self.attemptLimit }

    /// Record a failed reconnect and return the delay before the next attempt.
    mutating func failed() -> TimeInterval {
        failures = min(failures + 1, Self.attemptLimit)
        return Self.delays[min(failures - 1, Self.delays.count - 1)]
    }

    mutating func reset() {
        failures = 0
    }
}

/// One kickstart per quiet window keeps display realign, a manual reconnect,
/// and stale recovery from restarting Deskflow on top of each other.
struct KickstartFence: Equatable, Sendable {
    static let quietPeriod: TimeInterval = 10

    private var last: TimeInterval?

    /// Reserve the next kickstart if the window is quiet, and record it.
    mutating func allow(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard !isQuiet(now: now) else { return false }
        last = now
        return true
    }

    /// Record a kickstart that another path already performed.
    mutating func record(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        last = now
    }

    func isQuiet(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let last else { return false }
        return now - last < Self.quietPeriod
    }
}

/// Three-state verdict for the log-based stale session check. Unknown is not
/// healthy: the caller logs why automatic recovery cannot judge the session.
enum SessionStaleness: Equatable, Sendable {
    case fresh
    case stale
    case unknown(String)

    var isStale: Bool { self == .stale }
}

struct DeskflowAcceptance: Equatable, Sendable {
    let size: UInt64
}

struct CitadelActivity: Decodable, Equatable, Sendable {
    let reviews: Int?
    let workspaceFreeGiB: Int?

    var needsAttention: Bool { !attentionSummary.isEmpty }

    var attentionSummary: String {
        var reasons: [String] = []
        if let reviews, reviews > 0 { reasons.append("\(reviews) in review") }
        if let workspaceFreeGiB, workspaceFreeGiB < 15 { reasons.append("Workspace low") }
        return reasons.joined(separator: " · ")
    }
}

enum Shortcut: String, Sendable {
    case hermes, herdr, workspace
}

enum InputService {
    static let domain = "gui/\(getuid())"
    static let server = "local.citadel.deskflow"
    static let tunnel = "local.citadel.input-tunnel"

    static func isServerLoaded() -> Bool {
        run("/bin/launchctl", ["print", "\(domain)/\(server)"]).code == 0
    }

    static func layout() throws -> InputLayout {
        try layoutFile().layout
    }

    static func setLayout(_ edge: InputEdge, on address: String?) throws -> InputLayout {
        let file = try layoutFile()
        let updated = try configuredText(edge, file: file, address: address)
        return try commit(updated, file: file).layout
    }

    /// Fetch Linux edge spans and rewrite the saved links. Restarts Deskflow only when the file bytes change.
    static func realign(on address: String) -> (layout: InputLayout?, restartedServer: Bool) {
        guard let file = try? layoutFile() else { return (nil, false) }
        guard let updated = try? configuredText(file.layout.edge, file: file, address: address) else {
            return (file.layout, false)
        }
        if updated == file.text { return (file.layout, false) }
        do {
            return try commit(updated, file: file)
        } catch InputLayout.LayoutError.reloadFailed {
            return (nil, true)
        } catch {
            return (file.layout, false)
        }
    }

    static func kickstartServer() -> Bool {
        run("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(server)"]).code == 0
    }

    private static func configuredText(_ edge: InputEdge, file: LayoutFile, address: String?) throws -> String {
        let linked: String
        if let address, let geometry = inputGeometry(on: address) {
            linked = file.layout.rewritingLinks(edge, geometry: geometry)
        } else {
            // A missing geometry reply must not wipe a hand-written range.
            linked = file.layout.setting(edge)
        }
        // Relative deltas drift even when the Linux span is unknown.
        return try InputLayout(text: linked, mac: file.mac).disablingRelativeMouseMoves()
    }

    private static func inputGeometry(on address: String) -> InputGeometry? {
        guard let reply = try? PeerClient.request(PeerRequest(action: "input-geometry"), on: address),
              let leftStart = reply.leftStart, let leftEnd = reply.leftEnd,
              let rightStart = reply.rightStart, let rightEnd = reply.rightEnd,
              let width = reply.width, let height = reply.height else { return nil }
        return InputGeometry(leftStart: leftStart, leftEnd: leftEnd, rightStart: rightStart, rightEnd: rightEnd,
                             width: width, height: height)
    }

    private static func commit(_ updated: String, file: LayoutFile) throws -> (layout: InputLayout, restartedServer: Bool) {
        guard updated != file.text else { return (file.layout, false) }
        let next = try InputLayout(text: updated, mac: file.mac)
        let pidBefore = pid(of: server)
        let target = "\(domain)/\(server)"
        try write(updated, file: file)
        if let pidBefore {
            let restart = run("/bin/launchctl", ["kickstart", "-k", target])
            var reloaded = false
            if restart.code == 0 {
                for _ in 0..<8 {
                    Thread.sleep(forTimeInterval: 0.25)
                    if let current = pid(of: server), current != pidBefore {
                        reloaded = true
                        break
                    }
                }
            }
            if !reloaded {
                try write(file.text, file: file)
                _ = run("/bin/launchctl", ["kickstart", "-k", target])
                throw InputLayout.LayoutError.reloadFailed
            }
            return (next, true)
        }
        return (next, false)
    }

    private static func write(_ content: String, file: LayoutFile) throws {
        let temporary = file.url.deletingLastPathComponent().appendingPathComponent(".fox-\(UUID())")
        let manager = FileManager.default
        guard manager.createFile(atPath: temporary.path, contents: Data(content.utf8),
                                 attributes: [.posixPermissions: file.permissions]) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? manager.removeItem(at: temporary) }
        guard rename(temporary.path, file.url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private struct LayoutFile {
        let url: URL
        let mac: String
        let text: String
        let permissions: NSNumber
        let layout: InputLayout
    }

    private static func layoutFile() throws -> LayoutFile {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folder = home.appendingPathComponent("Library/Deskflow", isDirectory: true).resolvingSymlinksInPath()
        let settings = folder.appendingPathComponent("Deskflow.conf")
        let agent = home.appendingPathComponent("Library/LaunchAgents/\(server).plist")
        let unsupported = InputLayout.LayoutError.unsupported
        guard let props = try PropertyListSerialization.propertyList(from: Data(contentsOf: agent), format: nil)
                as? [String: Any],
              let args = props["ProgramArguments"] as? [String], let i = args.firstIndex(of: "--settings"),
              args.indices.contains(i + 1),
              URL(fileURLWithPath: args[i + 1]).resolvingSymlinksInPath().path == settings.path else { throw unsupported }
        let values = try String(contentsOf: settings, encoding: .utf8).components(separatedBy: .newlines)
        func value(_ name: String) -> String? {
            values.first(where: { $0.hasPrefix(name + "=") }).map { String($0.dropFirst(name.count + 1)) }
        }
        guard value("externalConfig") == "true", let path = value("externalConfigFile"), path.hasPrefix("/"),
              let mac = value("computerName") else { throw unsupported }
        let url = URL(fileURLWithPath: path)
        guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
              url.deletingLastPathComponent().standardizedFileURL.path == folder.path else { throw unsupported }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue < 65_536,
              let permissions = attributes[.posixPermissions] as? NSNumber else { throw unsupported }
        let text = try String(contentsOf: url, encoding: .utf8)
        return LayoutFile(url: url, mac: mac, text: text, permissions: permissions,
                          layout: try InputLayout(text: text, mac: mac))
    }

    static func runningPID(in description: String) -> String? {
        var state: String?
        var pid: String?
        for line in description.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if state == nil, text.hasPrefix("state = ") {
                state = String(text.dropFirst(8))
            }
            if pid == nil, text.hasPrefix("pid = "),
               let value = Int(text.dropFirst(6)), value > 0 {
                pid = String(value)
            }
        }
        return state == "running" ? pid : nil
    }

    static func status() -> InputStatus {
        link().status
    }

    static func link() -> InputLink {
        let serverPID = pid(of: server)
        let tunnelPID = pid(of: tunnel)
        let established: Bool
        if let serverPID, tunnelPID != nil {
            let result = run("/usr/sbin/lsof", ["-b", "-nP", "-a", "-p", serverPID,
                                                "-iTCP:24800", "-sTCP:ESTABLISHED", "-Fn"])
            established = result.code == 0 && result.output.contains("127.0.0.1:24800->127.0.0.1:")
        } else {
            established = false
        }
        return InputLink(serverPID: serverPID, tunnelPID: tunnelPID, connected: established)
    }

    static func restartAfterReconnect(_ link: InputLink) -> Bool {
        guard let expectedServer = link.serverPID, let expectedTunnel = link.tunnelPID,
              pid(of: server) == expectedServer, pid(of: tunnel) == expectedTunnel else { return false }
        return run("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(server)"]).code == 0
    }

    static func activity(on address: String) -> CitadelActivity? {
        let result = remote(".local/bin/desktop-link --activity", on: address)
        guard result.code == 0 else { return nil }
        return try? JSONDecoder().decode(CitadelActivity.self, from: Data(result.output.utf8))
    }

    /// Restart Waynergy on Linux. The TCP pair can outlive the TLS session, and
    /// only a fresh client connection clears that half-open state.
    static func reconnectLinux(on address: String) -> Bool {
        guard let reply = try? PeerClient.request(PeerRequest(action: "input-reconnect"), on: address) else {
            return false
        }
        return reply.ok
    }

    /// Deskflow logs a rejected TLS reconnect while the old socket stays open.
    /// A failure after the last accepted client means the live session is stale.
    static func sessionStaleness(log: URL? = nil, now: Date = Date()) -> SessionStaleness {
        let url = log ?? deskflowLogURL()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else {
            return .unknown("Deskflow’s launch log is not a readable regular file at \(url.path)")
        }
        // An idle but healthy session stops writing, so an old log has no verdict.
        guard now.timeIntervalSince(modified) < 900 else { return .fresh }
        guard size.intValue > 0 else { return .fresh }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .unknown("Deskflow’s launch log could not be opened at \(url.path)")
        }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > 0 else { return .fresh }
        let start = end > 262_144 ? end - 262_144 : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.readToEnd() else {
            return .unknown("Deskflow’s launch log could not be read at \(url.path)")
        }
        return tailShowsStaleSession(data) ? .stale : .fresh
    }

    /// Snapshot the log length before asking Linux to restart. Success is only
    /// claimed when the log grows with a fresh accepted-client line.
    static func acceptanceMarker(log: URL? = nil) -> DeskflowAcceptance? {
        let url = log ?? deskflowLogURL()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber else { return nil }
        return DeskflowAcceptance(size: size.uint64Value)
    }

    static func acceptedSince(_ marker: DeskflowAcceptance, log: URL? = nil) -> Bool {
        let url = log ?? deskflowLogURL()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.uint64Value > marker.size,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: marker.size)) != nil,
              let data = try? handle.readToEnd() else { return false }
        return String(decoding: data, as: UTF8.self).contains("accepted client connection")
    }

    /// Read the launch agent so a renamed label, a login item, or a custom
    /// `StandardOutPath` still points at the log Deskflow actually writes.
    static func deskflowLogURL(in home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let fallback = home.appendingPathComponent("Library/Deskflow/\(server).log")
        let agent = home.appendingPathComponent("Library/LaunchAgents/\(server).plist")
        guard let data = try? Data(contentsOf: agent),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let props = plist as? [String: Any] else { return fallback }
        func logPath(_ key: String) -> String? {
            (props[key] as? String).flatMap { validLogPath($0) }
        }
        let path = logPath("StandardOutPath") ?? logPath("StandardErrorPath")
        return path.map { URL(fileURLWithPath: $0) } ?? fallback
    }

    private static func validLogPath(_ raw: String) -> String? {
        let path = (raw as NSString).expandingTildeInPath
        return path.hasPrefix("/") ? path : nil
    }

    /// Decode the tail window lossily: seeking into the middle of a UTF-8 scalar
    /// must not disable recovery. A failure after the last accept is stale.
    static func tailShowsStaleSession(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        var lastAccept = -1
        var lastFailure = -1
        for (index, line) in text.components(separatedBy: .newlines).enumerated() {
            if line.contains("accepted client connection") { lastAccept = index }
            if line.contains("failed to accept secure socket") { lastFailure = index }
        }
        return lastFailure > lastAccept
    }

    static func open(_ target: Shortcut, on address: String) -> String? {
        let result = remote(".local/bin/desktop-link --open " + target.rawValue, on: address)
        return result.code == 0 ? nil : "Could not open \(target.rawValue) on Linux."
    }

    private static func remote(_ command: String, on address: String) -> (code: Int32, output: String) {
        guard let arguments = try? PeerClient.sshArguments(address: address, command: command) else { return (1, "") }
        return run("/usr/bin/ssh", arguments)
    }

    static func pause() -> String? {
        let result = run("/bin/launchctl", ["bootout", "\(domain)/\(server)"])
        return result.code == 0 || pid(of: server) == nil
            ? nil : "Fox Ferry couldn’t pause mouse and keyboard sharing."
    }

    static func resume() -> String? {
        for label in [tunnel, server] {
            if pid(of: label) != nil { continue }
            let target = "\(domain)/\(label)"
            if run("/bin/launchctl", ["print", target]).code == 0 {
                if run("/bin/launchctl", ["kickstart", target]).code != 0 {
                    return "macOS could not start \(label)."
                }
            } else {
                let plist = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/LaunchAgents/\(label).plist")
                guard FileManager.default.fileExists(atPath: plist.path) else {
                    return "The saved pairing is missing its launch definition."
                }
                if run("/bin/launchctl", ["bootstrap", domain, plist.path]).code != 0 {
                    return "macOS could not load \(label)."
                }
            }
        }
        return nil
    }

    private static func pid(of label: String) -> String? {
        let result = run("/bin/launchctl", ["print", "\(domain)/\(label)"])
        return result.code == 0 ? runningPID(in: result.output) : nil
    }

    private static func run(_ executable: String, _ arguments: [String]) -> (code: Int32, output: String) {
        let command = Process()
        let pipe = Pipe()
        command.executableURL = URL(fileURLWithPath: executable)
        command.arguments = arguments
        command.standardOutput = pipe
        command.standardError = FileHandle.nullDevice
        command.standardInput = FileHandle.nullDevice
        do { try command.run() } catch { return (1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        return (command.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
