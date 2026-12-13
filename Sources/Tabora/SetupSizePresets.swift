import AppKit
import Security

struct SetupSizePreset {
    enum Publisher { case apple, google }

    let bundleID: String
    let publisher: Publisher
    let width: CGFloat
    let height: CGFloat
    let selectedByDefault: Bool

    // Minimum sizes in points. Changes apply only to new registrations during setup.
    static let all: [Self] = [
        .init(bundleID: "com.apple.finder", publisher: .apple, width: 499, height: 280, selectedByDefault: true),
        .init(bundleID: "com.apple.Safari", publisher: .apple, width: 574, height: 220, selectedByDefault: false),
        .init(bundleID: "com.google.Chrome", publisher: .google, width: 500, height: 375, selectedByDefault: false),
    ]
}

struct SetupApplication: Identifiable {
    let identity: AppConstraintIdentity
    let name: String
    let minimum: CGSize
    let icon: NSImage
    var selectedByDefault = false
    var id: String { identity.storageKey }

    static func available(in registry: AppConstraintRegistry) -> [Self] {
        let resolver = AppConstraintIdentityResolver()
        return SetupSizePreset.all.compactMap { preset in
            let identifier = preset.bundleID
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
                let app = resolver.resolve(bundleURL: url, name: url.deletingPathExtension().lastPathComponent),
                app.identity.kind == .nativeApplication,
                app.identity.bundleIdentifier == identifier,
                registry.record(for: app.identity) == nil,
                matchesPublisher(url, preset: preset)
            else { return nil }
            return Self(
                identity: app.identity, name: app.displayName,
                minimum: CGSize(width: preset.width, height: preset.height),
                icon: NSWorkspace.shared.icon(forFile: url.path),
                selectedByDefault: preset.selectedByDefault)
        }
    }

    private static func matchesPublisher(_ url: URL, preset: SetupSizePreset) -> Bool {
        let identifier = preset.bundleID
        let anchor =
            preset.publisher == .google
            ? "anchor apple generic and certificate leaf[subject.OU] = \"EQHXZ8M8AV\"" : "anchor apple"
        let rule = "identifier \"\(identifier)\" and " + anchor
        var requirement: SecRequirement?
        var code: SecStaticCode?
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
            let requirement, SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
            let code
        else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), requirement)
            == errSecSuccess
    }
}
