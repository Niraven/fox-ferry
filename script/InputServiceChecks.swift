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
        let healthy = CitadelActivity(scraperReady: true, hermesActive: true,
                                     herdrAgents: 0, reviews: 0, workspaceFreeGiB: 699)
        let attention = CitadelActivity(scraperReady: true, hermesActive: true,
                                       herdrAgents: 0, reviews: 2, workspaceFreeGiB: 14)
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
