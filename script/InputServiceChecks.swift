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
        let socketLost = InputLink(serverPID: "11", tunnelPID: "22", connected: false)
        precondition(!recovery.shouldRestart(for: socketLost))
        precondition(recovery.shouldRestart(for: newTunnel))
        precondition(!recovery.shouldRestart(for: newTunnel))

        recovery.requestRestart()
        precondition(recovery.shouldRestart(for: newTunnel, now: 100))
        recovery.restartFailed(now: 100)
        precondition(!recovery.shouldRestart(for: newTunnel, now: 107))
        precondition(recovery.shouldRestart(for: newTunnel, now: 108))
        recovery.restartFailed(now: 108)
        precondition(recovery.shouldRestart(for: newTunnel, now: 116))
        recovery.restartFailed(now: 116)
        precondition(!recovery.shouldRestart(for: newTunnel, now: 1_000))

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
        let rightFacing = geometry!.linuxSpan(facing: .right)
        let leftFacing = geometry!.linuxSpan(facing: .left)
        precondition(rightFacing.start == 0 && rightFacing.end == 74)
        precondition(leftFacing.start == 12 && leftFacing.end == 90)
        precondition(InputGeometry(leftStart: 0, leftEnd: 100, rightStart: 0, rightEnd: 100, width: 1920, height: 1080) != nil)
        precondition(InputGeometry(leftStart: 74, leftEnd: 74, rightStart: 0, rightEnd: 100, width: 1, height: 1) == nil)
        precondition(InputGeometry(leftStart: 0, leftEnd: 101, rightStart: 0, rightEnd: 100, width: 1, height: 1) == nil)
        let partial = layout.rewritingLinks(.right, geometry: geometry!)
        precondition(partial.contains("    left(0,74) = studio"))
        precondition(partial.contains("    right = linux # Use the current layout"))
        precondition(!partial.contains("right("))
        precondition(partial.contains("switchDelay = 100"))
        let facingRight = layout.rewritingLinks(.left, geometry: geometry!)
        precondition(facingRight.contains("    right(12,90) = studio"))
        precondition(facingRight.contains("    left = linux # Use the current layout"))
        precondition(!facingRight.contains("left("))
        let full = InputGeometry(leftStart: 0, leftEnd: 100, rightStart: 0, rightEnd: 100, width: 3200, height: 1080)!
        let wholeEdge = layout.rewritingLinks(.right, geometry: full)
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
        let cleared = try! InputLayout(text: macPartial, mac: "studio").rewritingLinks(.right, geometry: full)
        precondition(cleared.contains("right = linux"))
        precondition(!cleared.contains("("))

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
        let realigned = try! InputLayout(text: alignedAgain.rewritingLinks(.right, geometry: geometry!), mac: "studio")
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
        precondition(InputService.sessionLooksStale(log: staleLog))
        try! "failed to accept secure socket\naccepted client connection\n".write(
            to: staleLog, atomically: true, encoding: .utf8)
        precondition(!InputService.sessionLooksStale(log: staleLog))
        try! "accepted client connection\nfailed to accept secure socket\n".write(
            to: staleLog, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -1_000)], ofItemAtPath: staleLog.path)
        precondition(!InputService.sessionLooksStale(log: staleLog))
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
