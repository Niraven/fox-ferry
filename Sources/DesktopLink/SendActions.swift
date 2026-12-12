import SwiftUI

/// Use the same order and targets in the menu bar and keyboard shortcut panel.
struct SendActions: View {
    @ObservedObject var model: WorkbenchModel
    @ObservedObject var sync: ClipboardSync
    let close: () -> Void
    let enterLink: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: String?

    var body: some View {
        HStack(spacing: 8) {
            Button { close(); model.chooseFile() } label: {
                tile("Files", icon: "folder")
            }
            .help("Send files and folders")
            .disabled(model.running != nil)
            Button(action: enterLink) {
                tile("Link", icon: "link")
            }
            .help("Open a link on Linux")
            .disabled(model.running != nil)
            Menu {
                ClipboardActions(model: model, sync: sync)
            } label: {
                tile(model.clipboardBusy ? "Copying…" : "Clipboard", icon: "doc.on.clipboard")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .disabled(model.clipboardBusy)
        }
        .buttonStyle(.plain)
    }

    private func tile(_ title: String, icon: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(FoxPalette(scheme: scheme).accent)
                .frame(height: 20)
            Text(title).font(.system(size: 12, weight: .medium))
        }
        .frame(maxWidth: .infinity, minHeight: 62)
        .contentShape(Rectangle())
        .foxCard(radius: 17)
        .overlay {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(FoxPalette(scheme: scheme).accent.opacity(hovered == icon ? 0.45 : 0))
                .allowsHitTesting(false)
        }
        .offset(y: !reduceMotion && hovered == icon ? -1 : 0)
        .animation(reduceMotion ? nil : FoxMotion.perk, value: hovered)
        .onHover { inside in
            if inside { hovered = icon } else if hovered == icon { hovered = nil }
        }
    }
}
