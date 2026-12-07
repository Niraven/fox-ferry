import Foundation

@main
struct FileDropChecks {
    static func main() throws {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fs.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fs.removeItem(at: root) }

        func write(_ text: String, to file: URL) throws {
            try Data(text.utf8).write(to: file)
        }

        let first = root.appendingPathComponent("first.txt")
        let second = root.appendingPathComponent("second.txt")
        try write("first", to: first)
        try write("not in the archive", to: second)

        let regular = try FileDropSupport.prepareDropItems([first])
        precondition(regular.map(\.url) == [first] && regular[0].cleanupDir == nil)
        regular[0].cleanup()
        precondition(fs.fileExists(atPath: first.path))

        let folder = root.appendingPathComponent("Project files", isDirectory: true)
        let nested = folder.appendingPathComponent("nested", isDirectory: true)
        try fs.createDirectory(at: nested, withIntermediateDirectories: true)
        try write("kept", to: nested.appendingPathComponent("notes.txt"))
        try write("ignored", to: folder.appendingPathComponent(".DS_Store"))
        try write("ignored too", to: nested.appendingPathComponent(".DS_Store"))
        try fs.createSymbolicLink(at: folder.appendingPathComponent("escaped.txt"), withDestinationURL: second)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fs.createDirectory(at: outside, withIntermediateDirectories: false)
        try write("outside", to: outside.appendingPathComponent("private.txt"))
        try fs.createSymbolicLink(at: nested.appendingPathComponent("escaped-dir"), withDestinationURL: outside)

        let batch = try FileDropSupport.prepareDropItems([first, folder, second])
        defer { batch.forEach { $0.cleanup() } }
        precondition(batch.count == 3 && batch[0].url == first && batch[2].url == second)
        let archived = batch[1]
        precondition(archived.url.lastPathComponent == "Project files.zip")
        guard let scratch = archived.cleanupDir else { preconditionFailure("No archive cleanup directory.") }
        let mode = try fs.attributesOfItem(atPath: scratch.path)[.posixPermissions] as? NSNumber
        precondition(mode?.intValue == 0o700)
        let leftovers = try fs.contentsOfDirectory(atPath: scratch.path)
        precondition(leftovers == ["Project files.zip"])

        let extracted = root.appendingPathComponent("extracted", isDirectory: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", archived.url.path, "-d", extracted.path]
        try unzip.run()
        unzip.waitUntilExit()
        precondition(unzip.terminationStatus == 0)
        let extractedFolder = extracted.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        let children = try fs.subpathsOfDirectory(atPath: extractedFolder.path)
        precondition(Set(children) == ["nested", "nested/notes.txt"])
        let extractedNotes = try Data(contentsOf: extractedFolder.appendingPathComponent("nested/notes.txt"))
        precondition(extractedNotes == Data("kept".utf8))

        archived.cleanup()
        precondition(!fs.fileExists(atPath: scratch.path) && fs.fileExists(atPath: folder.path))

        for name in ["private.pem", "PRIVATE.KEY", ".pem", "backup.p12", "vault.kdbx"] {
            let blocked = nested.appendingPathComponent(name)
            try write("not a real key", to: blocked)
            try expectRejection([folder], containing: "credential")
            try fs.removeItem(at: blocked)
        }
        try expectRejection([folder], maxBytes: 3, containing: "uncompressed")
        try expectRejection([folder], maxBytes: 4, containing: "ZIP")
        try expectRejection([folder, URL(string: "https://example.com/file")!], containing: "local file")
        try expectRejection([URL(string: "file://example.com/file")!], containing: "local file")
        try expectRejection([folder.appendingPathComponent("escaped.txt")], containing: "symbolic link")
        try expectRejection([nested.appendingPathComponent("escaped-dir", isDirectory: true)], containing: "symbolic link")

        let emptyFolder = root.appendingPathComponent("empty-folder", isDirectory: true)
        try fs.createDirectory(at: emptyFolder, withIntermediateDirectories: true)
        try expectRejection([emptyFolder], containing: "no files")

        let dsOnly = root.appendingPathComponent("ds-only", isDirectory: true)
        try fs.createDirectory(at: dsOnly, withIntermediateDirectories: true)
        try write("junk", to: dsOnly.appendingPathComponent(".DS_Store"))
        try expectRejection([dsOnly], containing: "no files")

        let hidden = root.appendingPathComponent(".config", isDirectory: true)
        try fs.createDirectory(at: hidden, withIntermediateDirectories: true)
        try write("ok", to: hidden.appendingPathComponent("settings.toml"))
        let hiddenPrepared = try FileDropSupport.prepareDropItems([hidden])
        defer { hiddenPrepared.forEach { $0.cleanup() } }
        precondition(hiddenPrepared.count == 1 && hiddenPrepared[0].url.lastPathComponent == "config.zip")

        print("File drop checks passed")
    }

    static func expectRejection(
        _ urls: [URL], maxBytes: Int64 = 128 * 1024 * 1024, containing reason: String
    ) throws {
        do {
            let batch = try FileDropSupport.prepareDropItems(urls, maxBytes: maxBytes)
            batch.forEach { $0.cleanup() }
            preconditionFailure("Accepted a drop that should be rejected.")
        } catch {
            precondition(error.localizedDescription.localizedCaseInsensitiveContains(reason), error.localizedDescription)
        }
    }
}
