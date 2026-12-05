import Foundation
import ImagingCore
import CryptoKit
import Darwin

/// Durable Balanced files before a photo enters any selected color style.
public enum CaptureRAWStore {
    public static var root: URL {
        FileManager.default.urls(for: .documentDirectory,in: .userDomainMask)[0]
            .appendingPathComponent("RAWCaptures",isDirectory: true)
    }
    public static var archivedRoots: [URL] {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return ["RAWCaptures", "F5Archives", "F5Samples"].map {
            documents.appendingPathComponent($0, isDirectory: true)
        }
    }
    public static func directory(id: UUID) -> URL { root.appendingPathComponent(id.uuidString,isDirectory: true) }

    public struct StorageUsage: Equatable, Sendable {
        public let setCount: Int
        public let bytes: Int64
        public init(setCount: Int = 0, bytes: Int64 = 0) {
            self.setCount = setCount
            self.bytes = bytes
        }
        public var isEmpty: Bool { setCount == 0 && bytes == 0 }
    }

    public static func storageUsage(roots: [URL] = archivedRoots) -> StorageUsage {
        let fm = FileManager.default
        var setCount = 0
        var totalBytes: Int64 = 0
        for root in roots where fm.fileExists(atPath: root.path) {
            guard let items = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for item in items {
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isSymbolicLink != true else { continue }
                if values?.isDirectory == true,
                   !item.lastPathComponent.hasPrefix("Incoming-"),
                   !item.lastPathComponent.hasPrefix("Writing-"),
                   !item.lastPathComponent.hasPrefix("Removing-") {
                    setCount += 1
                }
                totalBytes += regularFileBytes(at: item)
            }
        }
        return StorageUsage(setCount: setCount, bytes: totalBytes)
    }

    public static func clearArchives(roots: [URL] = archivedRoots) throws {
        let fm = FileManager.default
        for root in roots where fm.fileExists(atPath: root.path) {
            let parent = root.deletingLastPathComponent()
            let retired = parent.appendingPathComponent("Removing-\(root.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
            try fm.moveItem(at: root, to: retired)
            try fm.removeItem(at: retired)
        }
    }

    private static func regularFileBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isSymbolicLink != true else { return 0 }
        if values?.isRegularFile == true { return Int64(values?.fileSize ?? 0) }
        guard values?.isDirectory == true,
              let enumerator = fm.enumerator(
                  at: url,
                  includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                  options: [.skipsHiddenFiles]
              ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let props = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if props?.isSymbolicLink != true, props?.isRegularFile == true {
                total += Int64(props?.fileSize ?? 0)
            }
        }
        return total
    }

    package struct Entry: Codable {
        let revision: Int, id: UUID, quality: CaptureQuality, sourceIdentity: String
        let variant: String?
        let files: [String: CaptureJournal.Blob]

        init(revision: Int, id: UUID, quality: CaptureQuality, sourceIdentity: String,
             variant: String? = nil, files: [String: CaptureJournal.Blob]) {
            self.revision = revision
            self.id = id
            self.quality = quality
            self.sourceIdentity = sourceIdentity
            self.variant = variant
            self.files = files
        }
    }

    package static func retain(
        id: UUID,
        quality: CaptureQuality,
        sourceIdentity: String,
        subfolder: String? = nil,
        root: URL? = nil,
        write: (URL) throws -> Void
    ) throws -> URL {
        guard quality == .balanced, !sourceIdentity.isEmpty else { throw CaptureJournal.Failure.damaged }
        let folderName: String
        if let subfolder {
            guard isValidSubfolder(subfolder) else { throw CaptureJournal.Failure.damaged }
            folderName = subfolder
        } else {
            folderName = quality.rawValue
        }
        let scene = (root ?? Self.root).appendingPathComponent(id.uuidString, isDirectory: true)
        let target = scene.appendingPathComponent(folderName, isDirectory: true)
        guard target.deletingLastPathComponent().standardizedFileURL == scene.standardizedFileURL else {
            throw CaptureJournal.Failure.damaged
        }
        let manifest = target.appendingPathComponent("archive.json")
        if FileManager.default.fileExists(atPath: target.path) {
            let entry = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: manifest))
            guard entry.revision == 1,
                  entry.id == id,
                  entry.quality == quality,
                  entry.sourceIdentity == sourceIdentity,
                  entry.variant == subfolder else {
                throw CaptureJournal.Failure.anotherPhoto
            }
            for (name, blob) in entry.files {
                guard name == URL(fileURLWithPath: name).lastPathComponent else { throw CaptureJournal.Failure.damaged }
                let file = target.appendingPathComponent(name)
                guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == blob.bytes,
                      try digest(file) == blob.sha256 else { throw CaptureJournal.Failure.damaged }
            }
            return target
        }
        try FileManager.default.createDirectory(at: scene, withIntermediateDirectories: true, attributes: ImageFileProtection.attributes)
        let temporary = scene.appendingPathComponent("Incoming-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true, attributes: ImageFileProtection.attributes)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try write(temporary)
        var files = [String: CaptureJournal.Blob]()
        for file in try FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard properties.isRegularFile == true, file.lastPathComponent != "archive.json" else { throw CaptureJournal.Failure.damaged }
            files[file.lastPathComponent] = .init(sha256: try digest(file), bytes: properties.fileSize ?? 0)
        }
        guard !files.isEmpty else { throw CaptureJournal.Failure.damaged }
        let entry = Entry(revision: 1, id: id, quality: quality, sourceIdentity: sourceIdentity, variant: subfolder, files: files)
        try CaptureJournal.writeProtected(JSONEncoder().encode(entry), to: temporary.appendingPathComponent("archive.json"))
        try FileManager.default.moveItem(at: temporary, to: target)
        return target
    }

    private static func isValidSubfolder(_ name: String) -> Bool {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains(".."),
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("\0"),
              !name.hasPrefix("Incoming-"),
              !name.hasPrefix("Writing-"),
              !name.hasPrefix("Removing-"),
              URL(fileURLWithPath: name).lastPathComponent == name else {
            return false
        }
        return true
    }

    private static func digest(_ url: URL) throws -> String {
        let fd: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                errno = EINVAL
                return -1
            }
            return Darwin.open(path, O_RDONLY | O_CLOEXEC)
        }
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { Darwin.close(fd) }
        _ = Darwin.fcntl(fd, F_NOCACHE, 1)

        let chunkSize = 1024 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var hash = SHA256()
        try buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while true {
                let count = Darwin.read(fd, base, chunkSize)
                if count > 0 {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                } else if count == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
