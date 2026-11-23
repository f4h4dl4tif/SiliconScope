import SwiftUI

/// Optional Liquid Glass theme (macOS 26+). Off by default; with it off the UI is unchanged.
enum GlassPrefs {
    static let key = "appearance.glass"
    static let defaultValue = false

    static var isSupported: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }
}

/// Card background: Liquid Glass when the theme is on (macOS 26+), otherwise the original quaternary fill.
struct CardBackground: ViewModifier {
    let glass: Bool
    var cornerRadius: CGFloat = 10

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), glass {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content.background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}

/// Small status capsule (e.g. thermal state): tinted glass when on, original tinted fill otherwise.
struct CapsuleBadge: ViewModifier {
    let glass: Bool
    let tint: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), glass {
            content.glassEffect(.regular.tint(tint.opacity(0.35)), in: Capsule())
        } else {
            content.background(tint.opacity(0.18), in: Capsule())
        }
    }
}

/// Groups glass shapes so they blend and share one sampling region (macOS 26+); a no-op otherwise.
struct GlassGroup<Content: View>: View {
    let glass: Bool
    var spacing: CGFloat = 10
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26, *), glass {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// Glass buttons when on, leaves the existing button style untouched otherwise.
struct GlassButtons: ViewModifier {
    let glass: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), glass {
            content.buttonStyle(.glass)
        } else {
            content
        }
    }
}
