import Darwin
import Foundation

public enum InstallError: Error, Equatable {
    case invalid, unreadable, busy, older, conflict, permission, restore
}

public struct Product: Codable, Equatable, Sendable {
    public static let official = "dev.pent.Tabora"
    public static let community = "dev.pent.Tabora.community"
    public static let preview = "dev.pent.Tabora.preview"
    public let domain: String
    public let edition: String
    public let generation: Int
    public let signing: String
    public let version: String
    public let build: Int

    public init(info: [String: Any], allowLegacy: Bool = false) throws {
        guard let id = info["CFBundleIdentifier"] as? String,
            let edition = info["TaboraEdition"] as? String,
            let version = info["CFBundleShortVersionString"] as? String,
            let number = info["CFBundleVersion"] as? String, let build = Int(number)
        else { throw InstallError.invalid }
        self.domain = id
        self.edition = edition
        self.version = version
        self.build = build
        if allowLegacy, info["TaboraGeneration"] == nil, info["TaboraSigning"] == nil {
            generation = 0
            signing = "legacy"
        } else {
            guard let g = info["TaboraGeneration"] as? Int, g > 0,
                let s = info["TaboraSigning"] as? String
            else { throw InstallError.invalid }
            generation = g
            signing = s
        }
        try validate()
    }

    public func validate() throws {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
            parts.allSatisfy({ part in
                guard let value = UInt32(part) else { return false }
                return String(value) == part
            }), build > 0, generation >= 0
        else { throw InstallError.invalid }
        let expected: (String, String)
        switch domain {
        case Self.official: expected = ("official", "developerID-v1")
        case Self.community: expected = ("community", "adhoc-v1")
        case Self.preview: expected = ("preview", "preview-v1")
        default: throw InstallError.invalid
        }
        guard edition == expected.0, signing == (generation == 0 ? "legacy" : expected.1)
        else { throw InstallError.invalid }
    }

    public enum Change: Equatable { case project, signature, upgrade, same }
    public func change(from old: Self) throws -> Change {
        try validate()
        try old.validate()
        guard domain == old.domain else { throw InstallError.conflict }
        guard generation >= old.generation else { throw InstallError.older }
        if generation > old.generation { return .project }
        if signing != old.signing { return .signature }
        let a = version.split(separator: ".").compactMap { UInt32($0) }
        let b = old.version.split(separator: ".").compactMap { UInt32($0) }
        guard !a.lexicographicallyPrecedes(b), build >= old.build else { throw InstallError.older }
        return self == old ? .same : .upgrade
    }
}

public enum LocalFiles {
    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    public static var support: URL { home.appendingPathComponent("Library/Application Support/Tabora") }
    public static var applications: [URL] {
        [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
    }
    public static func installed(_ app: URL, roots: [URL] = applications) -> Bool {
        let path = app.resolvingSymlinksInPath().standardizedFileURL.path
        return roots.contains { path.hasPrefix($0.resolvingSymlinksInPath().standardizedFileURL.path + "/") }
            && !path.contains(".app/") && !path.contains("/AppTranslocation/") && !path.contains("/.Tabora-stage-")
    }

    // Absence, inaccessible paths, and symbolic links must never be interchangeable.
    public static func exists(_ url: URL, directory: Bool = false) throws -> Bool {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            if errno == ENOENT { return false }
            throw InstallError.unreadable
        }
        guard (st.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG) else { throw InstallError.invalid }
        return true
    }
    public static func read(_ url: URL) throws -> Data? {
        guard try exists(url) else { return nil }
        return try Data(contentsOf: url)
    }
    public static func ensureFolder(_ url: URL) throws {
        if try exists(url, directory: true) { return }
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }
}

// All editions take the same per-user lock. No PID files, polling or persistent helper.
// Never unlink a lock file: a second inode would allow concurrent owners.
public final class SessionLock {
    private let fd: Int32
    public init(_ name: String, root: URL = LocalFiles.support) throws {
        try LocalFiles.ensureFolder(root)
        let file = root.appendingPathComponent(name)
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw InstallError.unreadable }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(),
            info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
        else {
            close(descriptor)
            throw InstallError.invalid
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let reason = errno
            close(descriptor)
            throw reason == EWOULDBLOCK ? InstallError.busy : InstallError.unreadable
        }
        fd = descriptor
    }
    deinit { close(fd) }
}
