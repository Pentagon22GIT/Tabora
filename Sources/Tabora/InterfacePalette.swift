import AppKit

/// Application-specific colors. Native controls and text use AppKit's semantic colors directly.
enum InterfacePalette {
    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    private static func gray(_ level: CGFloat) -> NSColor {
        NSColor(srgbRed: level, green: level, blue: level, alpha: 1)
    }

    private static func row(_ level: CGFloat) -> NSColor {
        NSColor(srgbRed: level, green: level + 0.005, blue: level + 0.014, alpha: 1)
    }

    static let primaryText = adaptive(light: .black, dark: .white)
    static let sidebar = adaptive(
        light: NSColor(srgbRed: 0.969, green: 0.969, blue: 0.975, alpha: 1),
        dark: NSColor(srgbRed: 0.17, green: 0.17, blue: 0.18, alpha: 1)
    )
    static let settingsRow = adaptive(light: row(0.976), dark: row(0.17))
    static let selectedSettingsRow = adaptive(light: row(0.950), dark: row(0.22))
    static let previewScreen = adaptive(light: gray(0.975), dark: gray(0.19))
    static let previewBlue = adaptive(
        light: NSColor(srgbRed: 0.18, green: 0.43, blue: 0.76, alpha: 1), dark: .systemBlue
    )
    static let previewTeal = adaptive(
        light: NSColor(srgbRed: 0.13, green: 0.56, blue: 0.52, alpha: 1), dark: .systemTeal
    )
    static let placementGuide = adaptive(
        light: NSColor(srgbRed: 80/255, green: 141/255, blue: 229/255, alpha: 1), dark: .systemBlue
    )
    // Resolve dynamic system colors in the corresponding light appearance, including
    // increased contrast. Keep the provider dynamic so accent preference changes still apply.
    private static func lightVariant(of color: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .darkAqua])
            let name: NSAppearance.Name = match == .accessibilityHighContrastDarkAqua
                ? .accessibilityHighContrastAqua : .aqua
            var resolved = color
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                resolved = color.usingColorSpace(.sRGB) ?? color
            }
            return resolved
        }
    }

    static let resizeBoundary = adaptive(light: .systemGray, dark: lightVariant(of: .systemGray))
    static let resizeHandle = adaptive(light: .white, dark: .white)
    static let handleOutline = adaptive(light: .black, dark: .black).withAlphaComponent(0.28)
    static let resizeAccent = adaptive(light: .controlAccentColor, dark: lightVariant(of: .controlAccentColor))

    static func pickerMaterial(for appearance: NSAppearance) -> NSVisualEffectView.Material {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .popover : .hudWindow
    }
    static let pickerTint = adaptive(light: .black.withAlphaComponent(0.12), dark: .clear)
    static let thumbnailFill = adaptive(
        light: .black.withAlphaComponent(0.18), dark: .white.withAlphaComponent(0.10)
    )

    // These pairs sit on desktop imagery of unknown brightness in either appearance.
    static let scrim = NSColor.black
    static let textOnScrim = NSColor.white
    static let pointerFill = NSColor.black
    static let pointerOutline = NSColor.white
}

/// Layer colors are snapshots. Resolve them in the owning view's appearance.
extension NSView {
    func layerColor(_ color: NSColor) -> CGColor {
        var result: CGColor!
        effectiveAppearance.performAsCurrentDrawingAppearance { result = color.cgColor }
        return result
    }
}

extension NSTextField {
    static func primaryLabel(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.textColor = InterfacePalette.primaryText
        return field
    }
}
