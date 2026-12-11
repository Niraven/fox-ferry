import Combine
import Darwin
import Foundation

enum PortHandoff {
    private static let safeSSHKeys: Set<String> = [
        "hostname", "user", "port", "identityfile", "identitiesonly",
        "proxyjump", "proxycommand", "userknownhostsfile", "globalknownhostsfile",
        "certificatefile",
    ]

    static func isBrowserLoopback(_ url: URL) -> Bool {
        guard let rawHost = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedHost?.lowercased(),
              !rawHost.isEmpty else { return false }
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        if host == "localhost" || host.hasSuffix(".localhost") || host == "[::1]" || host == "::1" {
            return true
        }
        var addr = in_addr()
        if inet_aton(host, &addr) != 0 {
            let ip = UInt32(bigEndian: addr.s_addr)
            return (ip & 0xFF00_0000) == 0x7F00_0000
        }
        return false
    }

    static func isLoopback(_ url: URL) -> Bool {
        guard let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedHost?.lowercased()
        else { return false }
        return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
    }

    static func localTarget(for url: URL) -> (scheme: String, remoteHost: String, port: Int, pathAndQuery: String)? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let rawHost = parts.percentEncodedHost?.lowercased(),
              isLoopback(url),
              parts.user == nil, parts.password == nil,
              parts.rangeOfPort == nil || parts.port != nil else { return nil }
        let port = parts.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        let remoteHost = (rawHost == "[::1]" || rawHost == "::1") ? "[::1]" : "127.0.0.1"
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        return (scheme, remoteHost, port, path + (parts.percentEncodedQuery.map { "?" + $0 } ?? ""))
    }

    static func forwardedURL(for url: URL, localPort: Int, isolationToken: String = "local") -> URL? {
        guard let target = localTarget(for: url), (1...65535).contains(localPort),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let label = isolationToken.lowercased().filter { $0.isLetter || $0.isNumber }
        let suffix = label.isEmpty ? "local" : String(label.prefix(12))
        parts.scheme = target.scheme
        parts.host = "p\(target.port)-\(suffix).localhost"
        parts.port = localPort
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        return parts.url
    }

    /// Resolve only safe connection parameters via `ssh -G` so inherited
    /// LocalForward / RemoteForward / DynamicForward directives can never be opened.
    static func sanitizedSSHOptions(fromResolvedConfig text: String) -> [String] {
        var options: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(where: \.isWhitespace) else { continue }
            let key = String(line[..<space]).lowercased()
            let value = String(line[space...]).trimmingCharacters(in: .whitespaces)
            guard safeSSHKeys.contains(key), !value.isEmpty, value.lowercased() != "none" else { continue }
            options += ["-o", "\(key)=\(value)"]
        }
        return options
    }
}

@MainActor
final class PortForwardManager: ObservableObject {
    struct ActiveForward: Identifiable {
        let id: UUID
        let address: String
        let remoteHost: String
        let remotePort: Int
        let localPort: Int
        let isolationToken: String
    }

    @Published private(set) var activeForwards: [ActiveForward] = []

    private struct Key: Hashable {
        let address: String
        let remoteHost: String
        let port: Int
    }

    private struct Forward {
        let info: ActiveForward
        let process: Process
        let keepaliveInput: Pipe
        let ready: Task<Void, Error>
    }

    private var forwards: [Key: Forward] = [:]

    func forwardURL(_ url: URL, from address: String, sshConfig: URL? = nil) async throws -> URL {
        try Task.checkCancellation()
        guard let target = PortHandoff.localTarget(for: url), PeerClient.validAddress(address) else {
            throw PeerClient.Failure(reason: "Choose a paired Linux device and a valid localhost link.")
        }
        let key = Key(address: address, remoteHost: target.remoteHost, port: target.port)
        if let existing = forwards[key], !existing.process.isRunning {
            stop(existing.info.id)
        }
        let isNew = forwards[key] == nil
        let forward = try forwards[key] ?? start(key, sshConfig: sshConfig)
        let id = forward.info.id
        try await withTaskCancellationHandler {
            try await forward.ready.value
        } onCancel: {
            if isNew {
                Task { @MainActor [weak self] in self?.stop(id) }
            }
        }
        try Task.checkCancellation()
        guard forwards[key]?.info.id == forward.info.id, forward.process.isRunning,
              let rewritten = PortHandoff.forwardedURL(
                  for: url, localPort: forward.info.localPort, isolationToken: forward.info.isolationToken
              ) else {
            throw PeerClient.Failure(reason: "The SSH port forward is no longer running. Retry the link to reopen it.")
        }
        return rewritten
    }

    func stop(_ id: UUID) {
        guard let key = forwards.first(where: { $0.value.info.id == id })?.key,
              let forward = forwards.removeValue(forKey: key) else { return }
        forward.ready.cancel()
        try? forward.keepaliveInput.fileHandleForWriting.close()
        if forward.process.isRunning { forward.process.terminate() }
        activeForwards.removeAll { $0.id == id }
    }

    func stopAll() {
        for id in forwards.values.map({ $0.info.id }) { stop(id) }
    }

    private func start(_ key: Key, sshConfig: URL?) throws -> Forward {
        let id = UUID()
        let token = String(id.uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
        let localPort = try Self.freeLocalPort()
        let info = ActiveForward(id: id, address: key.address, remoteHost: key.remoteHost,
                                 remotePort: key.port, localPort: localPort, isolationToken: token)
        let resolvedOptions = Self.resolveSafeSSHOptions(for: key.address, sshConfig: sshConfig)
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let fd = output.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else {
            throw PeerClient.Failure(reason: "Could not monitor the SSH port forward.")
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        // Use -F /dev/null plus only resolved connection options so no inherited
        // LocalForward/RemoteForward/DynamicForward directives can be opened.
        // Run `cat >/dev/null` instead of -N so an app crash closes stdin and
        // terminates the remote session and SSH tunnel promptly.
        process.arguments = ["-F", "/dev/null"] + resolvedOptions + [
            "-T", "-S", "none", "-o", "ControlMaster=no", "-o", "ControlPersist=no",
            "-o", "ForkAfterAuthentication=no", "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=5",
            "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=2",
            "-o", "ExitOnForwardFailure=yes", "-o", "ClearAllForwardings=no", "-o", "GatewayPorts=no",
            "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
            "-o", "PermitLocalCommand=yes", "-o", "LocalCommand=/usr/bin/printf F",
            "-L", "127.0.0.1:\(localPort):\(key.remoteHost):\(key.port)", "--", key.address,
            "sh -c 'cat >/dev/null'",
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.forwards[key]?.info.id == id else { return }
                self.stop(id)
            }
        }
        try process.run()
        try? input.fileHandleForReading.close()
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
        let forward = Forward(info: info, process: process, keepaliveInput: input, ready: ready)
        forwards[key] = forward
        return forward
    }

    private static func resolveSafeSSHOptions(for address: String, sshConfig: URL?) -> [String] {
        let probe = Process()
        let out = Pipe()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        probe.arguments = (sshConfig.map { ["-F", $0.path] } ?? []) + ["-G", "--", address]
        probe.standardInput = FileHandle.nullDevice
        probe.standardOutput = out
        probe.standardError = FileHandle.nullDevice
        do {
            try probe.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            probe.waitUntilExit()
            guard probe.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return [] }
            return PortHandoff.sanitizedSSHOptions(fromResolvedConfig: text)
        } catch {
            return []
        }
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
