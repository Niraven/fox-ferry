import SwiftUI

struct InputLayoutPanel: View {
    let layout: InputLayout?
    let busy: Bool
    let feedback: String?
    let peerName: String
    let choose: (InputEdge) -> Void
    @Environment(\.colorScheme) private var scheme

    private var palette: FoxPalette { FoxPalette(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let layout {
                HStack(spacing: 6) {
                    choice(.left, current: layout.edge)
                    choice(.right, current: layout.edge)
                }
                Text("Cross the \(layout.edge.rawValue) edge of your Mac desktop to reach \(peerName).")
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
                if layout.shortcutsReady {
                    LabeledContent("Jump to \(peerName)", value: InputLayout.jumpLabel)
                    LabeledContent("Return to Mac", value: InputLayout.returnLabel)
                } else {
                    Button("Enable shortcuts") { choose(layout.edge) }
                        .buttonStyle(FoxSecondaryButtonStyle(compact: true))
                        .disabled(busy)
                }
            } else if feedback == nil {
                Text("Reading the saved arrangement…")
            }
            if let feedback {
                Text(feedback).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(palette.textSecondary)
        .padding(.vertical, 4)
    }

    private func choice(_ edge: InputEdge, current: InputEdge) -> some View {
        let selected = current == edge
        return Button {
            if !selected { choose(edge) }
        } label: {
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: edge == .left ? "desktopcomputer" : "laptopcomputer")
                    Image(systemName: "arrow.left.and.right").font(.system(size: 9))
                    Image(systemName: edge == .left ? "laptopcomputer" : "desktopcomputer")
                }
                .font(.system(size: 16))
                .accessibilityHidden(true)
                HStack(spacing: 3) {
                    if selected {
                        Image(systemName: "checkmark").foregroundStyle(palette.accent)
                            .accessibilityHidden(true)
                    }
                    Text(edge == .left ? "Linux on left" : "Linux on right")
                }
                .font(.system(size: 10, weight: .medium))
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(palette.textPrimary)
            .background(palette.accent.opacity(selected ? 0.13 : 0.03), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(palette.accent.opacity(selected ? 0.65 : 0.20), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(peerName) on the \(edge.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(busy)
    }
}
