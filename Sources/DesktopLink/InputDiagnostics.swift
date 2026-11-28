import Darwin
import Foundation

enum InputDiagnostic: Equatable, Sendable {
    case connected
    case paused
    case tailscaleOff
    case tailscaleStarting
    case tailscaleSignIn
    case tailscaleApproval
    case sshUnavailable
    case inputUnavailable
    case reconnecting

    var title: String {
        switch self {
        case .connected: "Input connected"
        case .paused: "Input paused"
        case .tailscaleOff: "Tailscale is off"
        case .tailscaleStarting: "Tailscale is reconnecting"
        case .tailscaleSignIn: "Tailscale needs sign-in"
        case .tailscaleApproval: "Tailscale needs approval"
        case .sshUnavailable: "SSH unavailable"
        case .inputUnavailable: "Input unavailable"
        case .reconnecting: "Input reconnecting"
        }
    }

    var detail: String {
        switch self {
        case .connected: "Mouse and keyboard sharing is ready."
        case .paused: "Resume mouse and keyboard sharing when you're ready."
        case .tailscaleOff: "Connect this Mac from the Tailscale menu."
        case .tailscaleStarting: "Handoff Fox will check again as the route comes back."
        case .tailscaleSignIn: "Open Tailscale on this Mac to sign in."
        case .tailscaleApproval: "Check this Mac's approval in Tailscale."
        case .sshUnavailable: "Check that Linux is awake and connected, then use Check connection for SSH details."
        case .inputUnavailable: "SSH is ready. Set up mouse and keyboard sharing on the Mac."
        case .reconnecting: "SSH is ready. Handoff Fox is waiting for Linux input sharing."
        }
    }
}

enum InputDiagnostics {
    enum ServiceState {
        case running, paused, restarting, missing
    }

    enum TailscaleState: String, Decodable {
        case stopped = "Stopped"
        case starting = "Starting"
        case needsLogin = "NeedsLogin"
        case needsApproval = "NeedsMachineAuth"
        case running = "Running"
    }

    // Call off the main actor. SSH is checked only when the input socket is down.
    static func check(address: String, status: InputStatus) -> InputDiagnostic {
        if status.connected { return .connected }
        return classify(status: status, service: serviceState(serverRunning: status.serverRunning),
                 tailscale: usesTailscale(address) ? tailscaleState() : nil,
                 sshReachable: canReachSSH(address))
    }

    static func classify(status: InputStatus, service: ServiceState,
                         tailscale: @autoclosure () -> TailscaleState?,
                         sshReachable: @autoclosure () -> Bool) -> InputDiagnostic {
        if status.connected { return .connected }
        if service == .paused { return .paused }
        switch tailscale() {
        case .stopped: return .tailscaleOff
        case .starting: return .tailscaleStarting
        case .needsLogin: return .tailscaleSignIn
        case .needsApproval: return .tailscaleApproval
        case .running, nil: break
        }
        if !sshReachable() { return .sshUnavailable }
        return service == .missing ? .inputUnavailable : .reconnecting
    }

    static func usesTailscale(_ address: String) -> Bool {
        let host = (address.split(separator: "@").last ?? "")
            .lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if host.hasSuffix(".ts.net") { return true }
        if host.hasPrefix("fd7a:115c:a1e0:") {
            var ipv6 = in6_addr()
            return inet_pton(AF_INET6, host, &ipv6) == 1
        }
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = pieces.compactMap { UInt8($0) }
        return pieces.count == 4 && octets.count == 4 && octets[0] == 100 && (64...127).contains(octets[1])
    }

    static func decodeTailscaleState(_ data: Data) -> TailscaleState? {
        struct Status: Decodable {
            let BackendState: TailscaleState
        }
        return (try? JSONDecoder().decode(Status.self, from: data))?.BackendState
    }

    private static func tailscaleState() -> TailscaleState? {
        let candidates = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale",
                          "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }),
              let data = run(path, ["status", "--json", "--peers=false"], captureOutput: true, timeout: 2)
        else { return nil }
        return decodeTailscaleState(data)
    }

    private static func serviceState(serverRunning: Bool) -> ServiceState {
        if serverRunning { return .running }
        if InputService.isServerLoaded() { return .restarting }
        let agent = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(InputService.server).plist")
        return FileManager.default.fileExists(atPath: agent.path) ? .paused : .missing
    }

    private static func canReachSSH(_ address: String) -> Bool {
        guard PeerClient.validAddress(address) else { return false }
        return run("/usr/bin/ssh", ["-T", "-S", "none", "-o", "BatchMode=yes",
                                    "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=3",
                                    "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no",
                                    "-o", "ForwardX11=no", "--", address, "true"], timeout: 4) != nil
    }

    private static func run(_ path: String, _ arguments: [String],
                            captureOutput: Bool = false, timeout: TimeInterval) -> Data? {
        let process = Process()
        let pipe = Pipe()
        let finished = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = captureOutput ? pipe : FileHandle.nullDevice
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        if captureOutput { try? pipe.fileHandleForWriting.close() }
        guard finished.wait(timeout: .now() + timeout) == .success else {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return nil
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return captureOutput ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
    }
}
