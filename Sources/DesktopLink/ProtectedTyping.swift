import SwiftUI

/// Keep the last confirmed value on screen until the Linux receiver has applied the change.
struct ProtectedTyping: View {
    let address: String
    @State private var enabled: Bool?
    @State private var pending = false
    @State private var failed = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let enabled {
                Toggle("Protected typing", isOn: Binding(get: { enabled }, set: { value in
                    Task { await refresh(value) }
                }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12, weight: .medium))
                .disabled(pending)
                .help("Changing this briefly reconnects active keyboard sharing.")
                Text("One letter per press, even when held. Backspace and arrows still repeat.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if pending {
                Text(enabled == nil ? "Checking typing settings…" : "Applying on Linux…")
            } else if failed {
                Text("Couldn’t confirm the typing setting on Linux.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { Task { await refresh() } }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(FoxPalette(scheme: scheme).textSecondary)
        .task { await refresh() }
    }

    private func refresh(_ value: Bool? = nil) async {
        guard !pending else { return }
        pending = true
        failed = false
        defer { pending = false }
        let host = address
        do {
            let reply = try await Task.detached(priority: .userInitiated) {
                try PeerClient.request(PeerRequest(action: "input-typing", enabled: value), on: host)
            }.value
            enabled = reply.supported == true ? reply.enabled : nil
            failed = value != nil && enabled != value
        } catch {
            failed = true
        }
    }
}
