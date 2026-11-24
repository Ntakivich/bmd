import Foundation

/// A throwaway directory tree for tests, removed on deinit.
final class Fixture {
    let root: String

    init() throws {
        let base = (NSTemporaryDirectory() as NSString).appendingPathComponent("bmd-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        // Resolve /var -> /private/var so paths compare equal to what the scanner reports.
        root = base.withCString { pointer in
            guard let resolved = realpath(pointer, nil) else { return base }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    deinit {
        // Restore permissions in case a test removed them.
        _ = try? FileManager.default.subpathsOfDirectory(atPath: root)
        if let enumerator = FileManager.default.enumerator(atPath: root) {
            for case let item as String in enumerator {
                chmod(path(item), 0o755)
            }
        }
        try? FileManager.default.removeItem(atPath: root)
    }

    func path(_ relative: String) -> String {
        relative.isEmpty ? root : root + "/" + relative
    }

    @discardableResult
    func dir(_ relative: String) throws -> String {
        let full = path(relative)
        try FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        return full
    }

    /// Creates a file of `bytes` non-sparse bytes, creating parent directories as needed.
    @discardableResult
    func file(_ relative: String, bytes: Int = 16, modified: Date? = nil) throws -> String {
        let full = path(relative)
        try FileManager.default.createDirectory(
            atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let chunk = Data(repeating: 0xA5, count: min(bytes, 1 << 20))
        FileManager.default.createFile(atPath: full, contents: nil)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: full))
        var remaining = bytes
        while remaining > 0 {
            let count = min(remaining, chunk.count)
            try handle.write(contentsOf: chunk.prefix(count))
            remaining -= count
        }
        try handle.close()
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: full)
        }
        return full
    }

    @discardableResult
    func text(_ relative: String, _ contents: String) throws -> String {
        let full = path(relative)
        try FileManager.default.createDirectory(
            atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try contents.write(toFile: full, atomically: true, encoding: .utf8)
        return full
    }

    /// `du -sk`-style allocated size of a path, in bytes.
    func diskUsage(_ relative: String = "") throws -> Int64 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk", path(relative)]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let field = String(decoding: data, as: UTF8.self).split(separator: "\t").first ?? "0"
        return (Int64(field) ?? 0) * 1024
    }
}
