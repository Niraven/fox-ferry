import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct PreparedDropItem: Sendable {
    let url: URL
    let cleanupDir: URL?

    func cleanup() {
        if let cleanupDir { try? FileManager.default.removeItem(at: cleanupDir) }
    }
}

enum FileDropSupport {
    private static let limit: Int64 = 10 * 1024 * 1024 * 1024

    static func prepareDropItems(_ urls: [URL], maxBytes: Int64 = limit) throws -> [PreparedDropItem] {
        guard urls.allSatisfy({ url in
            let host = url.host?.lowercased() ?? ""
            return url.isFileURL && (host.isEmpty || host == "localhost")
        }) else { throw Failure("Drop local files or folders.") }
        let cap = min(max(maxBytes, 0), limit)
        var prepared: [PreparedDropItem] = []
        do {
            for url in urls { prepared.append(try prepare(url, cap: cap)) }
            return prepared
        } catch {
            prepared.forEach { $0.cleanup() }
            throw error
        }
    }

    private static func prepare(_ url: URL, cap: Int64) throws -> PreparedDropItem {
        var path = url.path
        while path.count > 1 && path.last == "/" { path.removeLast() }
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw Failure("Could not read “\(url.lastPathComponent)”.")
        }
        switch fileType(info) {
        case mode_t(S_IFREG):
            // Keep filename, size and snapshot validation in FileHandoff.
            return PreparedDropItem(url: url, cleanupDir: nil)
        case mode_t(S_IFDIR):
            let directory = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { throw Failure("Could not open “\(url.lastPathComponent)” safely.") }
            defer { _ = close(directory) }
            _ = try verifiedStat(directory, matching: info, name: url.lastPathComponent)
            return try archive(directory, named: url.lastPathComponent, cap: cap)
        case mode_t(S_IFLNK):
            throw Failure("Drop the original file or folder instead of a symbolic link.")
        default:
            throw Failure("Drop local files or folders.")
        }
    }

    private static let maxEntries = 2_000
    private static let maxDepth = 32
    private static let maxArchiveNameBytes = 220

    static func archiveBasename(for folderName: String) -> String {
        var stem = String(folderName.drop(while: { $0 == "." }))
        if stem.isEmpty { stem = "folder" }
        while (stem + ".zip").utf8.count > maxArchiveNameBytes, !stem.isEmpty {
            stem.removeLast()
        }
        return (stem.isEmpty ? "folder" : stem)
    }

    private static func archive(_ directory: Int32, named name: String, cap: Int64) throws -> PreparedDropItem {
        // Do not turn a filesystem root or an unusable path component into a ZIP name.
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\") else {
            throw Failure("Choose a named folder to send.")
        }
        let safeStem = archiveBasename(for: name)
        let fs = FileManager.default
        var template = fs.temporaryDirectory.appendingPathComponent("fox-drop.XXXXXX").path.utf8CString
        let scratch = try template.withUnsafeMutableBufferPointer { buffer -> URL in
            guard let path = buffer.baseAddress, mkdtemp(path) != nil else {
                throw Failure("Could not create a private folder for the ZIP.")
            }
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }
        let output = PreparedDropItem(url: scratch.appendingPathComponent(safeStem + ".zip"), cleanupDir: scratch)
        var ready = false
        defer { if !ready { output.cleanup() } }

        let staging = scratch.appendingPathComponent("staging", isDirectory: true)
        let copy = staging.appendingPathComponent(safeStem, isDirectory: true)
        try fs.createDirectory(at: copy, withIntermediateDirectories: true)
        var remaining = cap
        var entries = 0
        var packedFiles = 0
        try copyDirectory(directory, to: copy, depth: 0, remaining: &remaining,
                          entries: &entries, packedFiles: &packedFiles)
        guard packedFiles > 0 else {
            throw Failure("That folder has no files to send.")
        }

        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = staging
        // Zip only the private snapshot. -y also prevents dereferencing any symlink.
        zip.arguments = ["-q", "-r", "-y", "-MM", output.url.path, "./" + safeStem]
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "ZIP")
        environment.removeValue(forKey: "ZIPOPT")
        zip.environment = environment
        zip.standardInput = FileHandle.nullDevice
        zip.standardOutput = FileHandle.nullDevice
        zip.standardError = FileHandle.nullDevice
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw Failure("Could not create a ZIP for “\(name)”.") }
        let attributes = try fs.attributesOfItem(atPath: output.url.path)
        guard let size = attributes[.size] as? NSNumber, size.int64Value <= cap else {
            throw Failure("The ZIP for “\(name)” exceeds the transfer size limit.")
        }
        try fs.removeItem(at: staging)
        ready = true
        return output
    }

    private static func copyDirectory(
        _ directory: Int32, to destination: URL, depth: Int,
        remaining: inout Int64, entries: inout Int, packedFiles: inout Int
    ) throws {
        guard depth <= maxDepth else {
            throw Failure("That folder is nested too deeply to send.")
        }
        // Enumerate relative to the already-open directory, not its path. A directory
        // replaced by a symlink during the walk cannot redirect a later file open.
        let descriptor = fcntl(directory, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else { throw Failure("Could not read a folder safely.") }
        guard let iterator = fdopendir(descriptor) else {
            _ = close(descriptor)
            throw Failure("Could not read a folder safely.")
        }
        defer { _ = closedir(iterator) }
        while true {
            errno = 0
            guard let entry = readdir(iterator) else {
                if errno != 0 { throw Failure("Could not read a folder completely.") }
                return
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            guard let name else { throw Failure("A folder contains a name that could not be read.") }
            if [".", "..", ".DS_Store"].contains(name) { continue }
            guard !name.contains("\\") else {
                throw Failure("The folder contains an unsupported filename (“\(name)”).")
            }
            entries += 1
            guard entries <= maxEntries else {
                throw Failure("That folder has too many items to send at once.")
            }
            try copyEntry(name, in: directory, to: destination, depth: depth,
                          remaining: &remaining, entries: &entries, packedFiles: &packedFiles)
        }
    }

    private static func copyEntry(
        _ name: String, in directory: Int32, to destination: URL, depth: Int,
        remaining: inout Int64, entries: inout Int, packedFiles: inout Int
    ) throws {
        var entry = stat()
        guard fstatat(directory, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw Failure("Could not inspect “\(name)” safely.")
        }
        let kind = fileType(entry)
        if kind == mode_t(S_IFLNK) { return }
        guard kind == mode_t(S_IFREG) || kind == mode_t(S_IFDIR) else {
            throw Failure("The folder contains a special file that cannot be sent.")
        }
        if kind == mode_t(S_IFREG) {
            let lower = name.lowercased()
            if ["credentials", "cookies"].contains(lower) ||
                [".pem", ".key", ".p12", ".kdbx"].contains(where: { lower.hasSuffix($0) }) {
                throw Failure("The folder contains a blocked credential file (“\(name)”).")
            }
        }

        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let child = openat(directory, name, kind == mode_t(S_IFDIR) ? flags | O_DIRECTORY : flags)
        guard child >= 0 else { throw Failure("Could not open “\(name)” safely.") }
        defer { _ = close(child) }
        let info = try verifiedStat(child, matching: entry, name: name)
        let target = destination.appendingPathComponent(name, isDirectory: kind == mode_t(S_IFDIR))
        if kind == mode_t(S_IFDIR) {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            try copyDirectory(child, to: target, depth: depth + 1,
                              remaining: &remaining, entries: &entries, packedFiles: &packedFiles)
        } else {
            guard info.st_size >= 0, info.st_size <= remaining else { throw uncompressedLimit }
            try copyFile(child, to: target, remaining: &remaining)
            packedFiles += 1
        }
    }

    private static func copyFile(_ descriptor: Int32, to target: URL, remaining: inout Int64) throws {
        let source = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        let copy = open(target.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard copy >= 0 else { throw Failure("Could not create a private copy for the ZIP.") }
        let output = FileHandle(fileDescriptor: copy, closeOnDealloc: true)
        defer { try? output.close() }
        while let bytes = try source.read(upToCount: 262_144), !bytes.isEmpty {
            guard bytes.count <= remaining else { throw uncompressedLimit }
            remaining -= Int64(bytes.count)
            try output.write(contentsOf: bytes)
        }
    }

    private static func verifiedStat(_ descriptor: Int32, matching entry: stat, name: String) throws -> stat {
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, fileType(opened) == fileType(entry),
              opened.st_ino == entry.st_ino, opened.st_dev == entry.st_dev else {
            throw Failure("“\(name)” changed while preparing the ZIP.")
        }
        return opened
    }

    private static func fileType(_ info: stat) -> mode_t { info.st_mode & mode_t(S_IFMT) }

    private static var uncompressedLimit: Failure {
        Failure("The folder exceeds the uncompressed transfer size limit.")
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

#if canImport(AppKit)
import AppKit

@MainActor
final class StatusBarDropOverlay: NSView {
    private weak var button: NSStatusBarButton?
    private let onDrop: @MainActor ([URL]) -> Bool

    init(button: NSStatusBarButton, onDrop: @escaping @MainActor ([URL]) -> Bool) {
        self.button = button
        self.onDrop = onDrop
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(button:onDrop:).") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Keep the status button's normal tracking, action, and accessibility behavior.
    override func mouseDown(with event: NSEvent) { button?.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { button?.rightMouseDown(with: event) }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepts = sender.draggingSourceOperationMask.contains(.copy)
        button?.highlight(accepts)
        return accepts ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { button?.highlight(false) }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let accepts = sender.draggingSourceOperationMask.contains(.copy)
        if !accepts { button?.highlight(false) }
        return accepts
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        button?.highlight(false)
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        return onDrop(urls)
    }
}
#endif
