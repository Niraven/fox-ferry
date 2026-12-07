import Darwin
import Foundation

enum PeerDiscovery {
    struct Candidate: Identifiable, Equatable, Sendable {
        let address: String
        let name: String
        var dnsName: String? = nil

        var id: String { address.lowercased() }
    }

    static func sshCandidates(_ config: String) -> [Candidate] {
        var aliases: [Candidate] = []
        for line in config.split(whereSeparator: \.isNewline) {
            let directive = line.drop(while: \.isWhitespace)
            let key = directive.prefix(while: { !$0.isWhitespace && $0 != "=" })
            // A Host directive starts a new block, so Match criteria and its options
            // never contribute candidates, even if a criterion is named "host".
            guard key.lowercased() == "host" else { continue }
            let value = directive.dropFirst(key.count).drop(while: { $0.isWhitespace || $0 == "=" })
            for token in value.prefix(while: { $0 != "#" }).split(whereSeparator: \.isWhitespace) {
                let quoted = token.hasPrefix("\"") && token.hasSuffix("\"") ||
                             token.hasPrefix("'") && token.hasSuffix("'")
                let alias = quoted ? String(token.dropFirst().dropLast()) : String(token)
                guard !alias.contains(where: { "*?!".contains($0) }),
                      !alias.contains("@"), PeerClient.validAddress(alias) else { continue }
                aliases.append(Candidate(address: alias, name: alias))
            }
        }
        return merge(ssh: aliases, tailscale: [])
    }

    static func tailscaleCandidates(_ data: Data) -> [Candidate] {
        struct Status: Decodable {
            struct Node: Decodable {
                let OS: String?
                let Online: Bool?
                let DNSName: String?
                let HostName: String?
                let TailscaleIPs: [String]?
            }
            let Peer: [String: Node]?
        }

        guard let peers = (try? JSONDecoder().decode(Status.self, from: data))?.Peer else { return [] }
        let candidates = peers.values.compactMap { peer -> Candidate? in
            guard peer.OS == "linux", peer.Online == true,
                  let address = peer.TailscaleIPs?.first(where: isIPv4),
                  PeerClient.validAddress(address) else { return nil }
            let dns = peer.DNSName.map { String($0.dropLast($0.hasSuffix(".") ? 1 : 0)) }
                .flatMap { !$0.isEmpty && PeerClient.validAddress($0) ? $0 : nil }
            let hostname = peer.HostName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = hostname.flatMap { $0.isEmpty ? nil : $0 } ?? dns ?? address
            return Candidate(address: address, name: name, dnsName: dns)
        }.sorted { ($0.name.lowercased(), $0.address, $0.name, $0.dnsName ?? "") <
                   ($1.name.lowercased(), $1.address, $1.name, $1.dnsName ?? "") }
        return merge(ssh: [], tailscale: candidates)
    }

    static func merge(ssh: [Candidate], tailscale: [Candidate]) -> [Candidate] {
        var seen = Set<String>()
        return (ssh + tailscale).filter { candidate in
            let keys = [candidate.id, candidate.dnsName?.lowercased()].compactMap { $0 }
                .map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
            let unique = keys.allSatisfy { !seen.contains($0) }
            seen.formUnion(keys)
            return unique
        }
    }

    static func discover() async -> [Candidate] {
        await Task.detached(priority: .utility) {
            let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
            let aliases = (try? String(contentsOf: config, encoding: .utf8)).map(sshCandidates) ?? []
            let candidates = tailscaleStatus().map(tailscaleCandidates) ?? []
            return merge(ssh: aliases, tailscale: candidates)
        }.value
    }

    private static func isIPv4(_ address: String) -> Bool {
        var parsed = in_addr()
        return inet_pton(AF_INET, address, &parsed) == 1
    }

    private static func tailscaleStatus() -> Data? {
        let paths = ["/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale",
                     "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }

        let process = Process()
        let pipe = Pipe()
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { return nil }
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["status", "--json"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        defer { if process.isRunning { process.terminate() } }
        try? pipe.fileHandleForWriting.close()

        // Drain while the process runs so a large peer list cannot fill the pipe.
        let deadline = ContinuousClock.now + .seconds(2)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while ContinuousClock.now < deadline {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                data.append(contentsOf: buffer.prefix(count))
                if data.count > 8 * 1024 * 1024 { return nil }
                continue
            }
            if count == 0, !process.isRunning {
                return process.terminationStatus == 0 ? data : nil
            }
            if count == -1, errno != EAGAIN, errno != EINTR { return nil }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return nil
    }
}
