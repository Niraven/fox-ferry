import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import OSLog

struct ClipboardFrame: Codable, Sendable {
    let kind: String
    var text: String?
    var mime: String?
    var sha256: String?
    var data: String?
}

private enum ClipboardLimits {
    static let maxImageBytes = 16 * 1024 * 1024
    static let maxImageFrameBytes = 24 * 1024 * 1024
}

@MainActor
final class ClipboardSync: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var ready = false

    @Published private(set) var address: String?
    @Published private var devicePreferences: [String: Bool]

    private let defaults: UserDefaults?
    private static let preferencesKey = "clipboardSharingByDevice"
    private let board: NSPasteboard
    private let sshConfig: URL?
    private let writes = DispatchQueue(label: "io.github.niraven.handofffox.clipboard")
    private let log = Logger(subsystem: "io.github.niraven.handofffox", category: "Clipboard")
    private var connected = false
    private var session: ClipboardSession?
    private var loop: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var process: Process?
    private var writer: ClipboardWriter?
    private var channel: UUID?
    private var frames = Data()
    private var retryAfter = Date.distantPast
    private var heartbeat = Date.distantPast

    init(address: String?, enabled: Bool, board: NSPasteboard = .general, sshConfig: URL? = nil,
         defaults: UserDefaults? = nil) {
        let address = address.flatMap { PeerClient.validAddress($0) ? $0 : nil }
        let migrated = address.map { [$0: enabled] } ?? [:]
        let saved = defaults?.dictionary(forKey: Self.preferencesKey) as? [String: Bool]
        let devices = saved ?? migrated
        self.address = address
        self.enabled = address.flatMap { devices[$0] } ?? false
        self.devicePreferences = devices
        self.board = board
        self.sshConfig = sshConfig
        self.defaults = defaults
        if saved == nil, !migrated.isEmpty {
            defaults?.set(migrated, forKey: Self.preferencesKey)
        }
    }

    func isEnabled(for address: String) -> Bool {
        devicePreferences[address] ?? false
    }

    func setEnabled(_ value: Bool, for address: String) {
        guard PeerClient.validAddress(address) else { return }
        devicePreferences[address] = value
        defaults?.set(devicePreferences, forKey: Self.preferencesKey)
        if address == self.address {
            enabled = value
            reconcile()
        }
    }

    func setEnabled(_ value: Bool) {
        guard let address else { return }
        setEnabled(value, for: address)
    }

    func setTarget(_ target: String?, connected: Bool) {
        let target = target.flatMap { PeerClient.validAddress($0) ? $0 : nil }
        if address != target {
            loop?.cancel()
            loop = nil
            close()
            address = target
            enabled = target.map(isEnabled(for:)) ?? false
        }
        setConnected(connected)
    }

    func setConnected(_ value: Bool) {
        connected = value
        reconcile()
    }

    private func reconcile() {
        guard enabled, connected, address != nil else {
            loop?.cancel()
            loop = nil
            close()
            return
        }
        if loop == nil {
            retryAfter = .distantPast
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    self?.tick()
                    try? await Task.sleep(for: .milliseconds(140))
                }
            }
        }
    }

    private func tick() {
        let now = Date()
        if process == nil {
            if now >= retryAfter { start() }
            return
        }
        if now >= heartbeat {
            heartbeat = now.addingTimeInterval(8)
            send(ClipboardFrame(kind: "ping"))
        }
        session?.poll()
    }

    private func start() {
        guard let address, let arguments = try? PeerClient.sshArguments(
            address: address, config: sshConfig, command: ".local/bin/desktop-link-peer --watch-clipboard"
        ) else {
            retryAfter = Date().addingTimeInterval(4)
            return
        }
        let ssh = Process()
        let input = Pipe()
        let output = Pipe()
        let handle = input.fileHandleForWriting
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = arguments
        ssh.standardInput = input
        ssh.standardOutput = output
        ssh.standardError = FileHandle.nullDevice
        do { try ssh.run() } catch {
            retryAfter = Date().addingTimeInterval(4)
            return
        }
        let identity = UUID()
        channel = identity
        process = ssh
        writer = ClipboardWriter(handle)
        heartbeat = .distantPast
        let source = output.fileHandleForReading
        reader = Task.detached { [weak self] in
            defer { try? source.close() }
            var buffer = [UInt8](repeating: 0, count: 8192)
            while !Task.isCancelled {
                let count = buffer.withUnsafeMutableBytes {
                    Darwin.read(source.fileDescriptor, $0.baseAddress, $0.count)
                }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                await self?.receive(Data(buffer.prefix(count)), on: identity)
            }
            await self?.ended(identity)
        }
    }

    private func send(_ frame: ClipboardFrame) {
        guard let writer else { return }
        writes.async {
            let encoder = JSONEncoder()
            // Escaping base64 slashes can push a 16 MiB PNG over the frame limit.
            encoder.outputFormatting = .withoutEscapingSlashes
            guard var bytes = try? encoder.encode(frame) else { return }
            bytes.append(10)
            writer.write(bytes)
        }
    }

    private func receive(_ bytes: Data, on identity: UUID) {
        guard identity == channel else { return }
        // Scan only the new chunk. Rescanning the entire partial image for
        // each 8 KiB read stalls the main actor on full-size screenshots.
        var remaining = bytes
        while let newline = remaining.firstIndex(of: 10) {
            frames.append(remaining[..<newline])
            remaining = remaining[remaining.index(after: newline)...]
            guard frames.count <= ClipboardLimits.maxImageFrameBytes,
                  let frame = try? JSONDecoder().decode(ClipboardFrame.self, from: frames) else {
                close()
                return
            }
            frames.removeAll(keepingCapacity: false)
            if frame.kind == "ready" {
                guard !ready else { continue }
                session = ClipboardSession(board: board) { [weak self] frame in self?.send(frame) }
                ready = true
                log.info("Automatic clipboard sharing connected")
            } else {
                session?.receive(frame)
            }
        }
        frames.append(remaining)
        if frames.count > ClipboardLimits.maxImageFrameBytes { close() }
    }

    private func ended(_ identity: UUID) {
        if identity == channel { close() }
    }

    private func close() {
        channel = nil
        writer?.invalidate()
        reader?.cancel()
        reader = nil
        session?.cancel()
        session = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        if let writer { writes.async { writer.close() } }
        writer = nil
        frames.removeAll(keepingCapacity: false)
        ready = false
        retryAfter = Date().addingTimeInterval(4)
    }
}

// Each ready channel gets its own baseline. A selection from a previous
// device, a pause or a disconnected interval never becomes a pending send.
@MainActor
final class ClipboardSession {
    private let board: NSPasteboard
    private let send: (ClipboardFrame) -> Void
    private var observed: Int
    private var imageTask: Task<Void, Never>?

    init(board: NSPasteboard, send: @escaping (ClipboardFrame) -> Void) {
        self.board = board
        self.send = send
        observed = board.changeCount
    }

    func cancel() {
        imageTask?.cancel()
        imageTask = nil
    }

    func poll() {
        let count = board.changeCount
        guard observed != count else { return }
        cancel()
        observed = count
        guard !ClipboardTransfer.isManualImport(board, count: count),
              !ClipboardTransfer.isProtected(board), board.types?.contains(.fileURL) != true else { return }
        if let text = board.string(forType: .string), !text.isEmpty {
            guard ClipboardTransfer.valid(text), board.changeCount == count else { return }
            send(ClipboardFrame(kind: "clipboard", text: text))
            return
        }
        let png = board.data(forType: .png)
        let tiff = png == nil ? board.data(forType: .tiff) : nil
        guard png != nil || tiff != nil, board.changeCount == count else { return }
        imageTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let data = png ?? tiff.flatMap {
                NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
            }
            let frame = data.flatMap(ClipboardFrame.image)
            await MainActor.run { [weak self] in
                guard !Task.isCancelled, let self, self.observed == count else { return }
                self.imageTask = nil
                guard let frame, self.board.changeCount == count,
                      !ClipboardTransfer.isProtected(self.board) else { return }
                self.send(frame)
            }
        }
    }

    func receive(_ frame: ClipboardFrame) {
        // A fresh local copy wins the race with a remote update. Do not
        // overwrite a screenshot still being converted or a sensitive item.
        guard board.changeCount == observed else {
            poll()
            return
        }
        guard imageTask == nil, !ClipboardTransfer.isProtected(board) else { return }
        switch frame.kind {
        case "clipboard":
            guard let text = frame.text, ClipboardTransfer.valid(text),
                  board.string(forType: .string)?.utf8.elementsEqual(text.utf8) != true,
                  board.changeCount == observed else { return }
            board.clearContents()
            board.setString(text, forType: .string)
        case "clipboard-image":
            guard frame.mime == "image/png", let encoded = frame.data,
                  let raw = Data(base64Encoded: encoded), ClipboardFrame.validPNG(raw),
                  frame.sha256 == nil || frame.sha256 == ClipboardFrame.digest(raw),
                  board.data(forType: .png) != raw, board.changeCount == observed else { return }
            board.clearContents()
            board.setData(raw, forType: .png)
        default:
            return
        }
        observed = board.changeCount
    }
}

private extension ClipboardFrame {
    static func validPNG(_ data: Data) -> Bool {
        data.count <= ClipboardLimits.maxImageBytes &&
            data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func image(_ png: Data) -> ClipboardFrame? {
        guard validPNG(png) else { return nil }
        return ClipboardFrame(kind: "clipboard-image", mime: "image/png",
                              sha256: digest(png), data: png.base64EncodedString())
    }
}

// Closing a channel invalidates queued writes before the next target starts.
private final class ClipboardWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private var active = true

    init(_ handle: FileHandle) { self.handle = handle }

    func invalidate() {
        lock.withLock { active = false }
    }

    func write(_ data: Data) {
        guard lock.withLock({ active }) else { return }
        try? handle.write(contentsOf: data)
    }

    func close() { try? handle.close() }
}
