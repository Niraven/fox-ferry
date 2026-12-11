import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import OSLog

private struct ClipboardFrame: Codable, Sendable {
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
    private var observed = 0
    private var loop: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var imageTask: Task<Void, Never>?
    private var imageAttempt: UUID?
    private var imageAttemptCount = 0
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
        if ready { _ = sendNewMacCopy() }
    }

    private func sendNewMacCopy() -> Bool {
        let count = board.changeCount
        guard count != observed else { return false }
        if ClipboardTransfer.isProtected(board) {
            observed = count
            return false
        }
        if let text = board.string(forType: .string) {
            observed = count
            guard ClipboardTransfer.valid(text), board.changeCount == count else { return false }
            cancelImageSend()
            send(ClipboardFrame(kind: "clipboard", text: text))
            return true
        }
        let pngData = board.data(forType: .png)
        let tiffData = pngData == nil ? board.data(forType: .tiff) : nil
        guard pngData != nil || tiffData != nil else {
            observed = count
            return false
        }
        guard board.changeCount == count else { return false }
        // The encode can outlast a tick. Marking the change now would drop a
        // failed image; cancelling the in-flight task would drop it too.
        if imageAttempt != nil, imageAttemptCount == count { return true }
        let identity = channel
        let attempt = UUID()
        imageAttempt = attempt
        imageAttemptCount = count
        imageTask?.cancel()
        imageTask = Task.detached(priority: .utility) { [weak self] in
            let png: Data?
            if let pngData {
                png = pngData
            } else if let tiffData, let rep = NSBitmapImageRep(data: tiffData) {
                png = rep.representation(using: .png, properties: [:])
            } else {
                png = nil
            }
            await MainActor.run { [weak self] in
                self?.finishImageSend(attempt, count: count, identity: identity, png: png)
            }
        }
        return true
    }

    private func finishImageSend(_ attempt: UUID, count: Int, identity: UUID?, png: Data?) {
        guard imageAttempt == attempt else { return }
        // Keep the attempt when the channel is gone so reconnect can retry this
        // change. A newer copy replaces the attempt itself.
        guard channel == identity, board.changeCount == count else { return }
        imageAttempt = nil
        imageTask = nil
        guard !Task.isCancelled else { return }
        guard let png, !png.isEmpty else { return }
        if png.count > ClipboardLimits.maxImageBytes {
            observed = count
            return
        }
        guard ready else { return }
        let digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        guard send(ClipboardFrame(kind: "clipboard-image", mime: "image/png",
                                  sha256: digest, data: png.base64EncodedString())) else { return }
        observed = count
    }

    private func cancelImageSend() {
        imageAttempt = nil
        imageTask?.cancel()
        imageTask = nil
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
        let count = board.changeCount
        let retryImage = imageAttempt != nil && imageAttemptCount == count
        if !retryImage {
            observed = count
            imageAttempt = nil
        }
        do { try ssh.run() } catch {
            retryAfter = Date().addingTimeInterval(4)
            return
        }
        if retryImage {
            // The image frame never went out. Leave the change count dirty so
            // this channel sends it once the receiver is ready.
            imageAttempt = nil
            imageTask = nil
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

    @discardableResult
    private func send(_ frame: ClipboardFrame) -> Bool {
        guard let writer, var bytes = try? JSONEncoder().encode(frame) else { return false }
        bytes.append(10)
        let payload = bytes
        writes.async { writer.write(payload) }
        return true
    }

    private func receive(_ bytes: Data, on identity: UUID) {
        guard identity == channel else { return }
        frames.append(bytes)
        while let newline = frames.firstIndex(of: 10) {
            let line = frames[..<newline]
            frames.removeSubrange(...newline)
            guard line.count <= ClipboardLimits.maxImageFrameBytes,
                  let frame = try? JSONDecoder().decode(ClipboardFrame.self, from: line) else {
                close()
                return
            }
            switch frame.kind {
            case "ready":
                ready = true
                log.info("Automatic clipboard sharing connected")
            case "clipboard":
                guard ready, let text = frame.text, ClipboardTransfer.valid(text),
                      !sendNewMacCopy(), !ClipboardTransfer.isProtected(board) else { continue }
                board.clearContents()
                board.setString(text, forType: .string)
                observed = board.changeCount
            case "clipboard-image":
                guard ready, frame.mime == "image/png", let encoded = frame.data,
                      let raw = Data(base64Encoded: encoded),
                      !raw.isEmpty, raw.count <= ClipboardLimits.maxImageBytes else { continue }
                if let expected = frame.sha256 {
                    let digest = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
                    guard digest == expected else { continue }
                }
                guard !sendNewMacCopy(), !ClipboardTransfer.isProtected(board) else { continue }
                board.clearContents()
                board.setData(raw, forType: .png)
                observed = board.changeCount
            default:
                continue
            }
        }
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
        imageTask?.cancel()
        imageTask = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        if let writer { writes.async { writer.close() } }
        writer = nil
        frames.removeAll(keepingCapacity: false)
        ready = false
        retryAfter = Date().addingTimeInterval(4)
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
