import AppKit
import CryptoKit
import Foundation

// Exercise the same selection handling used after the watcher's "ready" frame,
// with a private pasteboard, an in-memory frame sink, and no SSH connection.
@main
struct ClipboardSyncChecks {
    @MainActor
    static func main() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var sent: [ClipboardFrame] = []
        func copy(_ value: String) {
            board.clearContents()
            precondition(board.setString(value, forType: .string))
        }

        copy("before connecting")
        let session = ClipboardSession(board: board) { sent.append($0) }
        session.poll()
        precondition(sent.isEmpty)
        let text = "Mac → Linux 🦊\n"
        for count in 1...2 {
            copy(text)
            session.poll()
            session.poll()
            precondition(sent.count == count && sent.last?.text == text)
        }
        let incoming = ClipboardFrame(kind: "clipboard", text: "Linux → Mac λ\n")
        session.receive(incoming)
        let applied = board.changeCount
        session.receive(incoming)
        session.poll()
        precondition(board.string(forType: .string) == incoming.text)
        precondition(board.changeCount == applied && sent.count == 2)

        copy("newer local copy")
        session.receive(incoming)
        precondition(board.string(forType: .string) == "newer local copy")
        precondition(sent.count == 3 && sent.last?.text == "newer local copy")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        var image = ClipboardFrame(kind: "clipboard-image", mime: "image/png",
                                   sha256: "bad", data: png.base64EncodedString())
        session.receive(image)
        precondition(board.string(forType: .string) == "newer local copy")
        image.sha256 = digest
        session.receive(image)
        let imageApplied = board.changeCount
        session.receive(image)
        session.poll()
        precondition(board.data(forType: .png) == png && board.changeCount == imageApplied)
        precondition(sent.count == 3)

        let tiff = NSBitmapImageRep(data: png)!.representation(using: .tiff, properties: [:])!
        for (type, bytes) in [(NSPasteboard.PasteboardType.png, png), (.tiff, tiff)] {
            board.clearContents()
            precondition(board.setData(bytes, forType: type))
            let before = sent.count
            session.poll()
            session.poll()
            let deadline = Date().addingTimeInterval(5)
            while sent.count == before && Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            session.poll()
            precondition(sent.count == before + 1 && sent.last?.kind == "clipboard-image")
            let raw = Data(base64Encoded: sent.last!.data!)!
            precondition(NSBitmapImageRep(data: raw) != nil)
            if type == .png { precondition(raw == png && sent.last?.sha256 == digest) }
        }

        board.clearContents()
        board.setData(png, forType: .png)
        session.poll()
        session.cancel()
        let resumed = ClipboardSession(board: board) { sent.append($0) }
        resumed.poll()
        try await Task.sleep(for: .milliseconds(200))
        precondition(sent.count == 5, "A pending screenshot crossed a session boundary")

        let marked = NSPasteboardItem()
        marked.setData(png, forType: .png)
        marked.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        precondition(board.writeObjects([marked]))
        resumed.poll()
        resumed.receive(incoming)
        precondition(ClipboardTransfer.isProtected(board) && sent.count == 5)
        copy("before manual pull")
        try ClipboardTransfer.importText(text, into: board, original: board.changeCount)
        resumed.poll()
        precondition(sent.count == 5)
        copy(text)
        resumed.poll()
        precondition(sent.count == 6 && sent.last?.text == text)
        print("Clipboard baselines, new copies, repeats, privacy, PNG and TIFF passed.")
    }
}
