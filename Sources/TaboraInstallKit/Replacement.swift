import Darwin
import Foundation

// Stage beside the destination so even an interrupted swap keeps a complete app.
// The old bundle stays in the private staging directory until verification passes.
public struct Replacement {
    public let source: URL
    public let destination: URL
    public init(source: URL, destination: URL) {
        self.source = source
        self.destination = destination
    }

    public func commit(
        replacing: Bool, checkTarget: () throws -> Void,
        verify: (URL) throws -> Void
    ) throws -> URL {
        let manager = FileManager.default
        let folder = destination.deletingLastPathComponent()
            .appendingPathComponent(".Tabora-stage-" + UUID().uuidString)
        try manager.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let candidate = folder.appendingPathComponent(destination.lastPathComponent)
        try manager.copyItem(at: source, to: candidate)
        try verify(candidate)
        try checkTarget()
        let flags = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
        guard renamex_np(candidate.path, destination.path, flags) == 0 else { throw InstallError.permission }
        do { try verify(destination) } catch {
            guard renamex_np(destination.path, candidate.path, flags) == 0 else { throw InstallError.restore }
            throw error
        }
        return folder
    }
}
