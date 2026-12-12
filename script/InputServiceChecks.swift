import CoreGraphics
import Foundation

@main
struct InputServiceChecks {
    static func main() {
        precondition(InputService.runningPID(in: "state = running\n\tpid = 42") == "42")
        precondition(InputService.runningPID(in: "state = not running\n\tpid = 42\nstate = running") == nil)
        precondition(InputService.runningPID(in: "state = running\n\tpid = 0") == nil)
        precondition(InputStatus(serverRunning: true, tunnelRunning: true, connected: false).title == "Waiting for Linux")
        precondition(InputStatus(serverRunning: true, tunnelRunning: false, connected: false).title == "Tunnel offline")
        let offline = InputStatus(serverRunning: true, tunnelRunning: true, connected: false)
        let online = InputStatus(serverRunning: true, tunnelRunning: true, connected: true)
        let repairing = InputStatus(serverRunning: true, tunnelRunning: true, connected: true, reconnecting: true)
        precondition(repairing.title == "Reconnecting keyboard sharing…")
        precondition(!repairing.usable)
        precondition(online.usable && !offline.usable)
        for previous in [nil, offline, online] {
            for next in [offline, online] {
                precondition(next.justConnected(after: previous) == (previous == offline && next == online))
            }
        }
        let beforeSleep = InputLink(serverPID: "10", tunnelPID: "20", connected: true)
        let networkDown = InputLink(serverPID: "10", tunnelPID: nil, connected: false)
        let routeBack = InputLink(serverPID: "10", tunnelPID: "21", connected: true)
        let restarting = InputLink(serverPID: "11", tunnelPID: "21", connected: false)
        let recovered = InputLink(serverPID: "11", tunnelPID: "21", connected: true)
        var recovery = InputRecovery()
        precondition(!recovery.shouldRestart(for: beforeSleep))
        recovery.requestRestart()
        precondition(!recovery.shouldRestart(for: networkDown))
        precondition(recovery.shouldRestart(for: routeBack))
        precondition(!recovery.shouldRestart(for: restarting))
        precondition(!recovery.shouldRestart(for: recovered))
        let newTunnel = InputLink(serverPID: "11", tunnelPID: "22", connected: true)
        precondition(recovery.shouldRestart(for: newTunnel))
        precondition(!recovery.shouldRestart(for: newTunnel))
        recovery.requestRestart()
        let paused = InputLink(serverPID: nil, tunnelPID: "22", connected: false)
        precondition(!recovery.shouldRestart(for: paused))
        recovery = InputRecovery()
        precondition(!recovery.shouldRestart(for: newTunnel))

        // macOS can keep the same SSH process while the Linux input socket reconnects.
        // One late lsof sample must not restart a session that already healed.
        let socketLost = InputLink(serverPID: "11", tunnelPID: "22", connected: false)
        precondition(!recovery.shouldRestart(for: newTunnel))
        precondition(!recovery.shouldRestart(for: socketLost))
        precondition(!recovery.shouldRestart(for: newTunnel))
        // Two consecutive lost samples latch a restart once the socket is back.
        precondition(!recovery.shouldRestart(for: socketLost, now: 20))
        precondition(!recovery.shouldRestart(for: socketLost, now: 21))
        precondition(recovery.shouldRestart(for: newTunnel, now: 22))
        precondition(!recovery.shouldRestart(for: newTunnel, now: 23))
        // A deferred restart keeps its latch for a later poll.
        recovery.requestRestart()
        recovery.deferRestart()
        precondition(recovery.shouldRestart(for: newTunnel, now: 30))

        recovery.requestRestart()
        precondition(recovery.shouldRestart(for: newTunnel, now: 100))
        recovery.restartFailed(now: 100)
        precondition(!recovery.shouldRestart(for: newTunnel, now: 107))
        precondition(recovery.shouldRestart(for: newTunnel, now: 108))
        recovery.restartFailed(now: 108)
        precondition(recovery.shouldRestart(for: newTunnel, now: 116))
        recovery.restartFailed(now: 116)
        precondition(!recovery.shouldRestart(for: newTunnel, now: 1_000))

        // Automatic Linux recovery escalates 10/30/60s and then stops until a fresh accept.
        var backoff = InputReconnectBackoff()
        precondition(backoff.canAttempt)
        precondition(backoff.failed() == 10)
        precondition(backoff.failed() == 30)
        precondition(backoff.failed() == 60)
        precondition(backoff.failed() == 60)
        precondition(!backoff.canAttempt)
        backoff.reset()
        precondition(backoff.canAttempt)
        precondition(backoff.failed() == 10)

        // Display realign, manual reconnect, and stale recovery share one kickstart window.
        var fence = KickstartFence()
        precondition(!fence.isQuiet(now: 100))
        precondition(fence.allow(now: 100))
        precondition(fence.isQuiet(now: 109))
        precondition(!fence.allow(now: 109))
        precondition(fence.allow(now: 110))
        fence.record(now: 200)
        precondition(fence.isQuiet(now: 205))
        precondition(!fence.allow(now: 205))
        precondition(fence.allow(now: 210))

        // First connection, then bounded periodic Linux probes. A noisy Mac
        // display settles after 400 ms, with a hard two-second burst limit.
        var checks = InputAlignmentSchedule()
        precondition(!checks.begin(now: 0, connected: false, busy: false))
        precondition(checks.begin(now: 1, connected: true, busy: false))
        precondition(!checks.begin(now: 12, connected: true, busy: false))
        precondition(checks.begin(now: 13, connected: true, busy: false))
        _ = checks.displayChanged(now: 14)
        _ = checks.displayChanged(now: 14.3)
        precondition(checks.isSettling(now: 14.5))
        precondition(!checks.isSettling(now: 14.8))
        precondition(!checks.begin(now: 14.5, connected: true, busy: false))
        precondition(checks.begin(now: 14.8, connected: true, busy: false))
        for i in 0...19 { _ = checks.displayChanged(now: 15 + Double(i) / 10) }
        precondition(!checks.begin(now: 16.99, connected: true, busy: false))
        precondition(!checks.begin(now: 17, connected: true, busy: true))
        precondition(checks.begin(now: 17, connected: true, busy: false))
        precondition(!checks.begin(now: 18, connected: false, busy: false))
        precondition(checks.begin(now: 19, connected: true, busy: false))

        let config = """
        section: links
          linux:
            left = studio
          studio:
            right = linux # Use the current layout
        end
        section: options
          switchDelay = 100
          keystroke(control+alt+Escape) = switchToScreen(studio)
        end
        """
        let layout = try! InputLayout(text: config, mac: "studio")
        precondition(layout.edge == .right)
        let left = layout.setting(.left)
        precondition(left.contains("left = linux # Use the current layout"))
        precondition(left.contains("right = studio"))
        precondition(left.contains("switchDelay = 100"))
        precondition(left.contains("keystroke(control+alt+Escape) = switchToScreen(studio)"))
        precondition(left.components(separatedBy: "keystroke(").count == 2)
        let configured = try! InputLayout(text: left, mac: "studio")
        precondition(configured.edge == .left)
        precondition(configured.setting(.left) == left)
        precondition(configured.setting(.right) == config)
        let linksOnly = config.components(separatedBy: "section: options")[0]
        precondition((try? InputLayout(text: linksOnly, mac: "studio"))?.edge == .right)
        let unexpectedLink = config.replacingOccurrences(of: "right = linux", with: "up = linux")
        precondition((try? InputLayout(text: unexpectedLink, mac: "studio")) == nil)

        let ranged = """
        section: links
          linux:
            left(0,74) = studio
          studio:
            right = linux # Use the current layout
        end
        section: options
          switchDelay = 100
          keystroke(control+alt+Escape) = switchToScreen(studio)
        end
        """
        let rangedLayout = try! InputLayout(text: ranged, mac: "studio")
        precondition(rangedLayout.edge == .right)
        let flippedRange = rangedLayout.setting(.left)
        precondition(flippedRange.contains("right(0,74) = studio"))
        precondition(flippedRange.contains("left = linux # Use the current layout"))
        precondition(!flippedRange.contains("relativeMouseMoves"))
        precondition(flippedRange.contains("switchDelay = 100"))
        precondition(flippedRange.components(separatedBy: "keystroke(").count == 2)
        precondition(try! InputLayout(text: flippedRange, mac: "studio").setting(.right) == ranged)
        let otherEdge = """
        section: links
          studio:
            left = linux
          linux:
            right(12,90) = studio
        end
        """
        precondition(try! InputLayout(text: otherEdge, mac: "studio").edge == .left)
        for broken in ["left(74,0)", "left(12,12)", "left(0,101)", "left(0, 74)", "left()", "up(0,74)", "left(0,74,80)"] {
            let rejected = ranged.replacingOccurrences(of: "left(0,74)", with: broken)
            precondition((try? InputLayout(text: rejected, mac: "studio")) == nil)
        }
        precondition(try! InputLayout(text: ranged.replacingOccurrences(of: "left(0,74)", with: "left(0,100)"), mac: "studio").edge == .right)

        let geometry = InputGeometry(leftStart: 0, leftEnd: 74, rightStart: 12, rightEnd: 90, width: 3200, height: 1080)
        let rightFacing = geometry!.span(on: .left)
        let leftFacing = geometry!.span(on: .right)
        precondition(rightFacing.start == 0 && rightFacing.end == 74)
        precondition(leftFacing.start == 12 && leftFacing.end == 90)
        precondition(InputGeometry(leftStart: 0, leftEnd: 100, rightStart: 0, rightEnd: 100, width: 1920, height: 1080) != nil)
        precondition(InputGeometry(leftStart: 74, leftEnd: 74, rightStart: 0, rightEnd: 100, width: 1, height: 1) == nil)
        precondition(InputGeometry(leftStart: 0, leftEnd: 101, rightStart: 0, rightEnd: 100, width: 1, height: 1) == nil)
        precondition(InputGeometry(leftStart: 0, leftEnd: 100, rightStart: 0, rightEnd: 100, width: 0, height: 1) == nil)
        let single = InputGeometry(macFrames: [CGRect(x: 0, y: 0, width: 1440, height: 900)])!
        let partial = layout.rewritingLinks(.right, mac: single, linux: geometry!)
        precondition(partial.contains("    left(0,74) = studio"))
        precondition(partial.contains("    right = linux(0,74) # Use the current layout"))
        precondition(!partial.contains("right("))
        precondition(partial.contains("switchDelay = 100"))
        let facingRight = layout.rewritingLinks(.left, mac: single, linux: geometry!)
        precondition(facingRight.contains("    right(12,90) = studio"))
        precondition(facingRight.contains("    left = linux(12,90) # Use the current layout"))
        precondition(!facingRight.contains("left("))
        let full = InputGeometry(leftStart: 0, leftEnd: 100, rightStart: 0, rightEnd: 100, width: 3200, height: 1080)!
        let wholeEdge = layout.rewritingLinks(.right, mac: single, linux: full)
        precondition(wholeEdge.contains("    left = studio"))
        precondition(!wholeEdge.contains("left("))
        precondition(!wholeEdge.contains("right("))
        let macPartial = """
        section: links
          linux:
            left = studio
          studio:
            right(5,40) = linux
        end
        """
        let cleared = try! InputLayout(text: macPartial, mac: "studio").rewritingLinks(.right, mac: single, linux: full)
        precondition(cleared.contains("right = linux"))
        precondition(!cleared.contains("("))

        // AppKit measures from the bottom. The shorter right screen is bottom aligned,
        // 200 points below the top of the combined desktop.
        let docked = InputGeometry(macFrames: [
            CGRect(x: 0, y: 0, width: 1280, height: 800),
            CGRect(x: -1600, y: 0, width: 1600, height: 1000),
        ])!
        let mixed = layout.rewritingLinks(.right, mac: docked, linux: geometry!)
        precondition(mixed.contains("right(20,100) = linux(0,74) # Use the current layout"))
        precondition(mixed.contains("left(0,74) = studio(20,100)"))
        let mixedLayout = try! InputLayout(text: mixed, mac: "studio")
        precondition(mixedLayout.rewritingLinks(.right, mac: docked, linux: geometry!) == mixed)
        precondition(mixedLayout.rewritingLinks(.left, mac: docked, linux: geometry!) == facingRight)
        precondition(mixedLayout.rewritingLinks(.right, mac: single, linux: full) == config)
        precondition((try? InputLayout(text: mixed.replacingOccurrences(of: "linux(0,74)", with: "linux(0,101)"),
                                       mac: "studio")) == nil)
        precondition(InputGeometry(macFrames: []) == nil)
        precondition(InputGeometry(macFrames: [.zero]) == nil)
        let stacked = InputGeometry(macFrames: [
            CGRect(x: 0, y: -1000, width: 1000, height: 2000),
            CGRect(x: -1000, y: -1000, width: 1000, height: 600),
            CGRect(x: -1000, y: 0, width: 1000, height: 500),
            CGRect(x: -1000, y: 500, width: 1000, height: 500),
        ])!
        precondition(stacked.leftStart == 0 && stacked.leftEnd == 50)

        let withoutRelative = layout.disablingRelativeMouseMoves()
        precondition(withoutRelative.components(separatedBy: "section: options").count == 2)
        precondition(withoutRelative.components(separatedBy: "relativeMouseMoves").count == 2)
        precondition(withoutRelative.contains("relativeMouseMoves = false"))
        precondition(withoutRelative.contains("switchDelay = 100"))
        precondition(withoutRelative.components(separatedBy: "keystroke(").count == 2)
        let stableRelative = try! InputLayout(text: withoutRelative, mac: "studio").disablingRelativeMouseMoves()
        precondition(stableRelative == withoutRelative)
        let turnedOn = withoutRelative.replacingOccurrences(of: "relativeMouseMoves = false", with: "relativeMouseMoves = true")
        let turnedOff = try! InputLayout(text: turnedOn, mac: "studio").disablingRelativeMouseMoves()
        precondition(turnedOff.contains("relativeMouseMoves = false"))
        precondition(!turnedOff.contains("relativeMouseMoves = true"))
        precondition(turnedOff.contains("switchDelay = 100"))
        precondition(try! InputLayout(text: turnedOff, mac: "studio").disablingRelativeMouseMoves() == turnedOff)
        let linksOnlyLayout = try! InputLayout(text: linksOnly, mac: "studio")
        let addedOptions = linksOnlyLayout.disablingRelativeMouseMoves()
        precondition(addedOptions.components(separatedBy: "section: options").count == 2)
        precondition(addedOptions.contains("relativeMouseMoves = false"))
        precondition(try! InputLayout(text: addedOptions, mac: "studio").edge == .right)
        precondition(try! InputLayout(text: addedOptions, mac: "studio").disablingRelativeMouseMoves() == addedOptions)

        let aligned = try! InputLayout(text: partial, mac: "studio").disablingRelativeMouseMoves()
        let alignedAgain = try! InputLayout(text: aligned, mac: "studio")
        let realigned = try! InputLayout(text: alignedAgain.rewritingLinks(.right, mac: single, linux: geometry!), mac: "studio")
            .disablingRelativeMouseMoves()
        precondition(realigned == aligned)

        let geometryReply = try! JSONDecoder().decode(PeerReply.self, from: Data("""
        {"version":1,"ok":true,"leftStart":0,"leftEnd":74,"rightStart":12,"rightEnd":90,"width":3200,"height":1080}
        """.utf8))
        precondition(geometryReply.leftStart == 0 && geometryReply.leftEnd == 74)
        precondition(geometryReply.rightStart == 12 && geometryReply.rightEnd == 90)
        precondition(geometryReply.width == 3200 && geometryReply.height == 1080)
        let oldReply = try! JSONDecoder().decode(PeerReply.self, from: Data(#"{"version":1,"ok":true,"system":"Linux"}"#.utf8))
        precondition(oldReply.leftStart == nil && oldReply.rightEnd == nil && oldReply.width == nil && oldReply.height == nil)

        let staleDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fox-ferry-stale-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: staleDir, withIntermediateDirectories: true)
        let staleLog = staleDir.appendingPathComponent("deskflow.log")
        try! "accepted client connection\nfailed to accept secure socket\n".write(
            to: staleLog, atomically: true, encoding: .utf8)
        precondition(InputService.sessionStaleness(log: staleLog) == .stale)
        try! "failed to accept secure socket\naccepted client connection\n".write(
            to: staleLog, atomically: true, encoding: .utf8)
        precondition(InputService.sessionStaleness(log: staleLog) == .fresh)
        try! "accepted client connection\nfailed to accept secure socket\n".write(
            to: staleLog, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -1_000)], ofItemAtPath: staleLog.path)
        precondition(InputService.sessionStaleness(log: staleLog) == .fresh)

        // An unreadable log is unknown, never a silent "healthy".
        let missingLog = staleDir.appendingPathComponent("missing.log")
        if case .unknown(let reason) = InputService.sessionStaleness(log: missingLog) {
            precondition(reason.contains("missing.log"))
        } else {
            preconditionFailure("A missing log must not look healthy")
        }
        if case .unknown(let reason) = InputService.sessionStaleness(log: staleDir) {
            // A directory is not a regular file, so recovery cannot read it.
            precondition(reason.contains("regular file"))
        } else {
            preconditionFailure("A directory must not look healthy")
        }

        // A tail that starts mid-UTF-8 scalar must still decode.
        precondition(!InputService.tailShowsStaleSession(Data()))
        precondition(InputService.tailShowsStaleSession(
            Data("accepted client connection\nfailed to accept secure socket\n".utf8)))
        precondition(InputService.tailShowsStaleSession(
            Data("accepted client connection\r\nfailed to accept secure socket\r\n".utf8)))
        precondition(InputService.tailShowsStaleSession(
            Data("nt connection\naccepted client connection\nfailed to accept secure socket\n".utf8)))
        var splitScalar = Data("accepted client connection\n".utf8)
        splitScalar.append(0xC3)
        splitScalar.append(contentsOf: Data("failed to accept secure socket\n".utf8))
        precondition(InputService.tailShowsStaleSession(splitScalar))
        var healedAfterSplit = Data("failed to accept secure socket\n".utf8)
        healedAfterSplit.append(0xC3)
        healedAfterSplit.append(contentsOf: Data("accepted client connection\n".utf8))
        precondition(!InputService.tailShowsStaleSession(healedAfterSplit))

        // The launch agent names the log; a missing or odd plist falls back.
        let logHome = staleDir.appendingPathComponent("home", isDirectory: true)
        let agents = logHome.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        try! FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let fallbackLog = logHome.appendingPathComponent("Library/Deskflow/\(InputService.server).log")
        precondition(InputService.deskflowLogURL(in: logHome).path == fallbackLog.path)
        func writeAgent(_ values: [String: Any]) {
            let data = try! PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
            try! data.write(to: agents.appendingPathComponent("\(InputService.server).plist"))
        }
        writeAgent(["StandardErrorPath": "/tmp/fox-ferry-error.log"])
        precondition(InputService.deskflowLogURL(in: logHome).path == "/tmp/fox-ferry-error.log")
        writeAgent(["StandardErrorPath": "/tmp/fox-ferry-error.log",
                    "StandardOutPath": "/tmp/fox-ferry-out.log"])
        precondition(InputService.deskflowLogURL(in: logHome).path == "/tmp/fox-ferry-out.log")
        writeAgent(["StandardOutPath": "relative.log"])
        precondition(InputService.deskflowLogURL(in: logHome).path == fallbackLog.path)

        try! "accepted client connection\n".write(to: staleLog, atomically: true, encoding: .utf8)
        let acceptedMarker = InputService.acceptanceMarker(log: staleLog)
        precondition(acceptedMarker?.size == 27)
        precondition(!InputService.acceptedSince(acceptedMarker!, log: staleLog))
        try! "accepted client connection\nfailed to accept secure socket\n".write(
            to: staleLog, atomically: true, encoding: .utf8)
        precondition(!InputService.acceptedSince(acceptedMarker!, log: staleLog))
        try! "accepted client connection\nfailed to accept secure socket\naccepted client connection\n".write(
            to: staleLog, atomically: true, encoding: .utf8)
        precondition(InputService.acceptedSince(acceptedMarker!, log: staleLog))
        try! "".write(to: staleLog, atomically: true, encoding: .utf8)
        let emptyMarker = InputService.acceptanceMarker(log: staleLog)
        precondition(emptyMarker?.size == 0)
        try! "accepted client connection\n".write(to: staleLog, atomically: true, encoding: .utf8)
        precondition(InputService.acceptedSince(emptyMarker!, log: staleLog))
        try? FileManager.default.removeItem(at: staleDir)

        let healthy = CitadelActivity(reviews: 0, workspaceFreeGiB: 699)
        let attention = CitadelActivity(reviews: 2, workspaceFreeGiB: 14)
        precondition(!healthy.needsAttention)
        precondition(attention.attentionSummary == "2 in review · Workspace low")
        if CommandLine.arguments.contains("--live") {
            let status = InputService.status()
            print("Deskflow running: \(status.serverRunning), tunnel running: \(status.tunnelRunning), paired: \(status.connected)")
            precondition(status.connected)
        }
        print("Desktop Link status checks passed.")
    }
}
