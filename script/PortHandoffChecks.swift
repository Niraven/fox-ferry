import Foundation

@main
struct PortHandoffChecks {
    static func main() {
        checkDiscovery()
        checkLocalTargets()
        print("Peer discovery and port handoff checks passed.")
    }

    private static func checkDiscovery() {
        let config = """
        # Host commented
          Host lab build-box * build-? !skip
            HostName not-an-alias
          Match host match-only exec "echo Host ignored"
            User example
          Host = "dev.example" LAB scratch -option user@not-alias
          HOST=another # trailing comment
        """
        let aliases = PeerDiscovery.sshCandidates(config)
        precondition(aliases.map(\.address) == ["lab", "build-box", "dev.example", "scratch", "another"])

        let status = Data("""
        {
          "Self": {"OS":"linux","Online":true,"TailscaleIPs":["100.64.0.1"]},
          "Peer": {
            "a":{"OS":"linux","Online":true,"DNSName":"dev.example.","HostName":"Dev","TailscaleIPs":["fd7a:115c:a1e0::2","100.64.0.2"]},
            "b":{"OS":"linux","Online":false,"HostName":"Offline","TailscaleIPs":["100.64.0.3"]},
            "c":{"OS":"macOS","Online":true,"HostName":"Mac","TailscaleIPs":["100.64.0.4"]},
            "d":{"OS":"linux","Online":true,"DNSName":"ipv6.example.","TailscaleIPs":["fd7a:115c:a1e0::5"]},
            "e":{"OS":"linux","Online":true,"DNSName":"other.example.","TailscaleIPs":["100.64.0.6"]},
            "f":{"OS":"linux","Online":true,"HostName":"Malformed IP","TailscaleIPs":["100.64.999.7"]},
            "g":{"OS":"linux","HostName":"Unknown","TailscaleIPs":["100.64.0.8"]}
          }
        }
        """.utf8)
        let peers = PeerDiscovery.tailscaleCandidates(status)
        precondition(peers.map(\.address) == ["100.64.0.2", "100.64.0.6"])
        precondition(peers.map(\.name) == ["Dev", "other.example"])
        precondition(peers.first?.dnsName == "dev.example")
        precondition(PeerDiscovery.tailscaleCandidates(Data("not JSON".utf8)).isEmpty)
        let merged = PeerDiscovery.merge(ssh: aliases, tailscale: peers)
        precondition(merged.map(\.address) == aliases.map(\.address) + ["100.64.0.6"])
        precondition(merged.allSatisfy { PeerClient.validAddress($0.address) })
        precondition(PeerClient.validAddress("example@100.64.0.6"))
        precondition(!PeerClient.validAddress("-oProxyCommand=no"))
    }

    private static func checkLocalTargets() {
        func check(_ text: String, scheme: String, remoteHost: String, port: Int, path: String, rewritten: String) {
            guard let url = URL(string: text), let target = PortHandoff.localTarget(for: url) else {
                preconditionFailure("Missing local target for \(text)")
            }
            precondition(target.scheme == scheme && target.remoteHost == remoteHost && target.port == port && target.pathAndQuery == path, text)
            precondition(PortHandoff.forwardedURL(for: url, localPort: 49152, isolationToken: "abc123")?.absoluteString == rewritten, text)
        }

        check("http://LOCALHOST", scheme: "http", remoteHost: "127.0.0.1", port: 80, path: "/",
              rewritten: "http://p80-abc123.localhost:49152/")
        check("https://127.0.0.1?ready=", scheme: "https", remoteHost: "127.0.0.1", port: 443, path: "/?ready=",
              rewritten: "https://p443-abc123.localhost:49152/?ready=")
        check("http://[::1]:8080/a%2Fb?q=x%2Fy#section", scheme: "http", remoteHost: "[::1]", port: 8080, path: "/a%2Fb?q=x%2Fy",
              rewritten: "http://p8080-abc123.localhost:49152/a%2Fb?q=x%2Fy#section")
        check("http://127.0.0.1:65535//example.invalid", scheme: "http", remoteHost: "127.0.0.1", port: 65535, path: "//example.invalid",
              rewritten: "http://p65535-abc123.localhost:49152//example.invalid")

        for shorthand in ["http://127.1:8080", "http://foo.localhost:3000", "http://localhost.:3000"] {
            let url = URL(string: shorthand)!
            precondition(PortHandoff.isBrowserLoopback(url), shorthand)
            precondition(PortHandoff.localTarget(for: url) == nil, shorthand)
        }

        let sanitized = PortHandoff.sanitizedSSHOptions(fromResolvedConfig: """
            hostname 10.0.0.5
            user dev
            port 2222
            localforward 0.0.0.0:9999 127.0.0.1:9999
            remoteforward 8888 127.0.0.1:8888
            dynamicforward 1080
            identityfile ~/.ssh/id_ed25519
            """)
        precondition(sanitized.contains("hostname=10.0.0.5") && sanitized.contains("user=dev") && sanitized.contains("port=2222"))
        precondition(!sanitized.contains { $0.contains("forward") })

        for text in ["ftp://localhost:80", "https://localhost.example:80", "http://127.0.0.2:80",
                     "http://[::2]:80", "http://user@localhost:80", "http://localhost:0",
                     "http://127.0.0.1:65536", "http://localhost:99999999999999999999", "/localhost"] {
            if let url = URL(string: text) {
                precondition(PortHandoff.localTarget(for: url) == nil, text)
                precondition(PortHandoff.forwardedURL(for: url, localPort: 49152) == nil, text)
            }
        }
        precondition(PortHandoff.forwardedURL(for: URL(string: "http://localhost")!, localPort: 0) == nil)
    }
}
