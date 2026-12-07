import Combine
import Darwin
import Foundation

enum PortHandoff {
    static func isLoopback(_ url: URL) -> Bool {
        guard let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedHost?.lowercased()
        else { return false }
        return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
    }

    static func localTarget(for url: URL) -> (scheme: String, port: Int, pathAndQuery: String)? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              isLoopback(url),
              parts.user == nil, parts.password == nil,
              parts.rangeOfPort == nil || parts.port != nil else { return nil }
        let port = parts.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        return (scheme, port, path + (parts.percentEncodedQuery.map { "?" + $0 } ?? ""))
    }

    static func forwardedURL(for url: URL, localPort: Int) -> URL? {
        guard let target = localTarget(for: url), (1...65535).contains(localPort),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = target.scheme
        parts.host = "127.0.0.1"
        parts.port = localPort
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        return parts.url
    }
}

@MainActor
final class PortForwardManager: ObservableObject {
    struct ActiveForward: Identifiable {
        let id: UUID
        let address: String
        let remotePort: Int
        let localPort: Int
    }

    @Published private(set) var activeForwards: [ActiveForward] = []

    private struct Key: Hashable {
        let address: String
        let port: Int
    }

    private struct Forward {
        let info: ActiveForward
        let process: Process
        let ready: Task<Void, Error>
    }

    private var forwards: [Key: Forward] = [:]

    func forwardURL(_ url: URL, from address: String, sshConfig: URL? = nil) async throws -> URL {
        try Task.checkCancellation()
        guard let target = PortHandoff.localTarget(for: url), PeerClient.validAddress(address) else {
            throw PeerClient.Failure(reason: "Choose a paired Linux device and a valid localhost link.")
        }
        let key = Key(address: address, port: target.port)
        if let existing = forwards[key], !existing.process.isRunning {
            stop(existing.info.id)
        }
        let forward = try forwards[key] ?? start(key, sshConfig: sshConfig)
        try await forward.ready.value
        try Task.checkCancellation()
        guard forwards[key]?.info.id == forward.info.id, forward.process.isRunning,
              let rewritten = PortHandoff.forwardedURL(for: url, localPort: forward.info.localPort) else {
            throw PeerClient.Failure(reason: "The SSH port forward is no longer running. Retry the link to reopen it.")
        }
        return rewritten
    }

    func stop(_ id: UUID) {
        guard let key = forwards.first(where: { $0.value.info.id == id })?.key,
              let forward = forwards.removeValue(forKey: key) else { return }
        forward.ready.cancel()
        if forward.process.isRunning { forward.process.terminate() }
        activeForwards.removeAll { $0.id == id }
    }

    func stopAll() {
        for id in forwards.values.map({ $0.info.id }) { stop(id) }
    }

    private func start(_ key: Key, sshConfig: URL?) throws -> Forward {
        let id = UUID()
        let localPort = try Self.freeLocalPort()
        let info = ActiveForward(id: id, address: key.address, remotePort: key.port, localPort: localPort)
        let process = Process()
        let output = Pipe()
        let fd = output.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else {
            throw PeerClient.Failure(reason: "Could not monitor the SSH port forward.")
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        // OpenSSH runs LocalCommand only after authentication and local listener setup.
        // A fixed byte from this process distinguishes readiness from another listener
        // that wins the bind race between selecting the port and launching SSH.
        process.arguments = (sshConfig.map { ["-F", $0.path] } ?? []) + [
            "-T", "-N", "-S", "none", "-o", "ControlMaster=no", "-o", "ControlPersist=no",
            "-o", "ForkAfterAuthentication=no", "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=5",
            "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=2",
            "-o", "ExitOnForwardFailure=yes", "-o", "ClearAllForwardings=no", "-o", "GatewayPorts=no",
            "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
            "-o", "PermitLocalCommand=yes", "-o", "LocalCommand=/usr/bin/printf F",
            "-L", "127.0.0.1:\(localPort):127.0.0.1:\(key.port)", "--", key.address,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeForwards.contains(where: { $0.id == id }) else { return }
                self.stop(id)
            }
        }
        try process.run()
        try? output.fileHandleForWriting.close()

        let deadline = ContinuousClock.now + .seconds(2)
        let ready = Task<Void, Error> {
            defer { try? output.fileHandleForReading.close() }
            do {
                while ContinuousClock.now < deadline, process.isRunning {
                    try Task.checkCancellation()
                    var byte: UInt8 = 0
                    let count = Darwin.read(fd, &byte, 1)
                    if count == 1, byte == 70, process.isRunning, forwards[key]?.info.id == id {
                        activeForwards.append(info)
                        return
                    }
                    if count == -1, errno != EAGAIN, errno != EINTR { break }
                    try await Task.sleep(for: .milliseconds(40))
                }
                throw PeerClient.Failure(reason: "Could not forward Linux port \(key.port). Check the paired SSH connection and retry.")
            } catch {
                stop(id)
                throw error
            }
        }
        let forward = Forward(info: info, process: process, ready: ready)
        forwards[key] = forward
        return forward
    }

    private static func freeLocalPort() throws -> Int {
        let unavailable = PeerClient.Failure(reason: "Could not reserve a local port for the Linux link.")
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw unavailable }
        defer { Darwin.close(fd) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) }
        }
        guard bound == 0 else { throw unavailable }
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard result == 0 else { throw unavailable }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
