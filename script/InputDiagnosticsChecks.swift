import Foundation

@main
struct InputDiagnosticsChecks {
    static func main() {
        let offline = InputStatus(serverRunning: true, tunnelRunning: false, connected: false)
        let connected = InputStatus(serverRunning: true, tunnelRunning: true, connected: true)
        let notRunning = InputStatus(serverRunning: false, tunnelRunning: true, connected: false)

        func unexpectedNetworkProbe() -> Bool {
            preconditionFailure("This connection state must not start an SSH probe")
        }

        precondition(InputDiagnostics.classify(status: connected, service: .running,
                                              tailscale: nil, sshReachable: unexpectedNetworkProbe()) == .connected)
        precondition(InputDiagnostics.classify(status: notRunning, service: .paused,
                                              tailscale: .stopped, sshReachable: unexpectedNetworkProbe()) == .paused)
        precondition(InputDiagnostics.classify(status: offline, service: .running,
                                              tailscale: .stopped, sshReachable: unexpectedNetworkProbe()) == .tailscaleOff)
        precondition(InputDiagnostics.classify(status: offline, service: .running,
                                              tailscale: .starting, sshReachable: unexpectedNetworkProbe()) == .tailscaleStarting)
        precondition(InputDiagnostics.classify(status: offline, service: .running,
                                              tailscale: .needsLogin, sshReachable: unexpectedNetworkProbe()) == .tailscaleSignIn)
        precondition(InputDiagnostics.classify(status: offline, service: .running,
                                              tailscale: .running, sshReachable: false) == .sshUnavailable)
        precondition(InputDiagnostics.classify(status: offline, service: .running,
                                              tailscale: nil, sshReachable: false) == .sshUnavailable)
        precondition(InputDiagnostics.classify(status: offline, service: .running,
                                              tailscale: .running, sshReachable: true) == .reconnecting)
        precondition(InputDiagnostics.classify(status: notRunning, service: .restarting,
                                              tailscale: nil, sshReachable: true) == .reconnecting)
        precondition(InputDiagnostics.classify(status: notRunning, service: .missing,
                                              tailscale: nil, sshReachable: true) == .inputUnavailable)

        for address in ["100.64.1.2", "example@100.127.255.1", "example@[fd7a:115c:a1e0::4]",
                        "example@dev.my-tailnet.ts.net", "DEV.MY-TAILNET.TS.NET."] {
            precondition(InputDiagnostics.usesTailscale(address), address)
        }
        for address in ["100.63.1.2", "100.128.1.2", "100.64.256.2", "192.168.1.10", "dev-ssh-alias",
                        "build.ts.net.example.com", "fd7a:115c:a1e1::4", "fd7a:115c:a1e0:invalid"] {
            precondition(!InputDiagnostics.usesTailscale(address), address)
        }
        precondition(InputDiagnostics.decodeTailscaleState(Data(#"{"BackendState":"Stopped","Ignored":"x"}"#.utf8)) == .stopped)
        precondition(InputDiagnostics.decodeTailscaleState(Data(#"{"BackendState":"Other"}"#.utf8)) == nil)
        print("Input diagnostics checks passed.")
    }
}
