import AppKit
import SwiftUI

/// Couleurs de Nib : noir graphite. L'accent est graphite par défaut (blanc sur noir, noir sur blanc
/// en thème clair) ou une couleur choisie dans les Réglages ; les couleurs des états restent fixes :
/// vert (vérifié), orange (décision), rouge (échec ou irréversible).
enum Theme {
    static let window = Color(light: 0xF5F5F7, dark: 0x0B0B0E)
    static let card = Color(lightWhite: 1, alpha: 1, darkWhite: 1, alpha: 0.05)
    static let cardBorder = Color(lightWhite: 0, alpha: 0.09, darkWhite: 1, alpha: 0.08)
    static let tile = Color(lightWhite: 0, alpha: 0.05, darkWhite: 1, alpha: 0.07)
    static let hairline = Color(lightWhite: 0, alpha: 0.08, darkWhite: 1, alpha: 0.07)
    static let track = Color(lightWhite: 0, alpha: 0.08, darkWhite: 1, alpha: 0.10)
    static let dash = Color(lightHex: 0x000000, alpha: 0.24, darkHex: 0xEBEBF5, alpha: 0.28)

    static let text = Color(light: 0x1D1D1F, dark: 0xF5F5F7)
    static let secondary = Color(lightHex: 0x6E6E73, alpha: 1, darkHex: 0xEBEBF5, alpha: 0.62)

    /// Action principale, progression, éléments sélectionnés : la couleur d'accent choisie
    /// (graphite par défaut). Les vues se redessinent quand elle change (voir `accentRefresh`).
    static var accent: Color {
        let hex = AccentChoice.current.hex
        return Color(light: hex.light, dark: hex.dark)
    }
    /// Texte posé sur `accent`.
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x0B0B0E)
    static var accentTint: Color {
        let choice = AccentChoice.current
        guard choice != .graphite else { return Color(lightWhite: 0, alpha: 0.04, darkWhite: 1, alpha: 0.06) }
        return Color(lightHex: choice.hex.light, alpha: 0.08, darkHex: choice.hex.dark, alpha: 0.12)
    }
    static var accentLine: Color {
        let choice = AccentChoice.current
        guard choice != .graphite else { return Color(lightWhite: 0, alpha: 0.16, darkWhite: 1, alpha: 0.20) }
        return Color(lightHex: choice.hex.light, alpha: 0.35, darkHex: choice.hex.dark, alpha: 0.40)
    }

    static let success = Color(light: 0x1A7F37, dark: 0x3DD068)
    static let successTint = Color(lightHex: 0x1A7F37, alpha: 0.12, darkHex: 0x3DD068, alpha: 0.15)
    static let warning = Color(light: 0xB25000, dark: 0xFFB340)
    static let warningTint = Color(lightHex: 0xFF9500, alpha: 0.09, darkHex: 0xFFB340, alpha: 0.10)
    static let warningLine = Color(lightHex: 0xB25000, alpha: 0.30, darkHex: 0xFFB340, alpha: 0.32)
    static let danger = Color(light: 0xC9252D, dark: 0xFF6961)
    static let dangerFill = Color(hex: 0xD92D35)
    static let dangerTint = Color(lightHex: 0xD92D35, alpha: 0.08, darkHex: 0xFF6961, alpha: 0.10)
    static let dangerLine = Color(lightHex: 0xC9252D, alpha: 0.28, darkHex: 0xFF6961, alpha: 0.30)
    static let neutralTint = Color(lightWhite: 0, alpha: 0.06, darkWhite: 1, alpha: 0.10)

    /// Les deux pièces du logo, en graphite.
    static let logoFirst = Color(light: 0x8E8E93, dark: 0xF5F5F7)
    static let logoSecond = Color(light: 0x1D1D1F, dark: 0x8E8E93)

    static let quick = Animation.easeOut(duration: 0.18)
}

/// Échelle typographique : quatre tailles, plus une taille réservée aux chiffres de progression.
enum TypeScale {
    static let display = Font.system(size: 44, weight: .semibold).monospacedDigit()
    static let title = Font.system(size: 22, weight: .semibold)
    static let headline = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 13)
    static let bodyEmphasis = Font.system(size: 13, weight: .semibold)
    static let caption = Font.system(size: 11)
    static let captionEmphasis = Font.system(size: 11, weight: .semibold)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    init(light: UInt32, dark: UInt32) {
        self.init(lightHex: light, alpha: 1, darkHex: dark, alpha: 1)
    }

    init(lightHex: UInt32, alpha lightAlpha: Double, darkHex: UInt32, alpha darkAlpha: Double) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(Color(hex: isDark ? darkHex : lightHex).opacity(isDark ? darkAlpha : lightAlpha))
        })
    }

    init(lightWhite: Double, alpha lightAlpha: Double, darkWhite: Double, alpha darkAlpha: Double) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(white: isDark ? darkWhite : lightWhite, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

// MARK: - Couleur d'accent

extension View {
    /// Redessine la vue quand la couleur d'accent change dans les Réglages.
    func accentRefresh() -> some View {
        modifier(AccentRefresh())
    }
}

private struct AccentRefresh: ViewModifier {
    @AppStorage(AccentChoice.storageKey) private var accent: AccentChoice = .default

    func body(content: Content) -> some View {
        content
            .tint(Theme.accent)
            .id(accent)
    }
}

// MARK: - Halo lumineux

extension View {
    /// Petit halo autour de ce qui vit : la progression, une validation, une erreur.
    /// Plus discret en thème clair, où un halo sombre salirait le fond.
    func glow(_ color: Color, radius: CGFloat = 8, active: Bool = true) -> some View {
        modifier(GlowModifier(color: color, radius: radius, active: active))
    }

    /// Fond arrondi des cartes.
    func card(padding: CGFloat = 14, radius: CGFloat = 14, fill: Color = Theme.card, stroke: Color = Theme.cardBorder) -> some View {
        self.padding(padding)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(stroke))
    }
}

private struct GlowModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let color: Color
    let radius: CGFloat
    let active: Bool

    func body(content: Content) -> some View {
        let strength = colorScheme == .dark ? 1.0 : 0.45
        content
            .shadow(color: active ? color.opacity(0.55 * strength) : .clear, radius: radius)
            .shadow(color: active ? color.opacity(0.35 * strength) : .clear, radius: radius / 3)
    }
}

// MARK: - Boutons

/// Bouton principal : capsule pleine, blanche sur noir (noire sur blanc en thème clair).
struct PrimaryButtonStyle: ButtonStyle {
    var destructive = false
    /// Version du panneau de la barre des menus.
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? TypeScale.captionEmphasis : TypeScale.bodyEmphasis)
            .foregroundStyle(destructive ? Color.white : Theme.onAccent)
            .padding(.horizontal, compact ? 12 : 22)
            .frame(height: compact ? 24 : 36)
            .background(Capsule().fill(destructive ? Theme.dangerFill : Theme.accent))
            .overlay(Capsule().strokeBorder(.white.opacity(0.14)).blendMode(.plusLighter))
            .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.35)
            .contentShape(Capsule())
    }
}

/// Lien d'action discret (« Modifier », « Nouvelle copie »).
struct TextActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.accent)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
    static var destructivePrimary: PrimaryButtonStyle { PrimaryButtonStyle(destructive: true) }
    static var compactPrimary: PrimaryButtonStyle { PrimaryButtonStyle(compact: true) }
}

extension ButtonStyle where Self == TextActionStyle {
    static var textAction: TextActionStyle { TextActionStyle() }
}

// MARK: - Éléments communs

/// Carré arrondi contenant une icône (disque, carte, dossier).
struct IconTile: View {
    let systemName: String
    var highlighted = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(highlighted ? Theme.accent : Theme.secondary)
            .frame(width: 32, height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(highlighted ? Theme.accentTint : Theme.tile))
    }
}

/// Petit titre de section (« À copier », « Vers »).
struct SectionLabel: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(TypeScale.captionEmphasis)
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 4)
    }
}

/// Ligne d'information avec une icône (durée, fichiers ignorés, espace restant…).
struct InfoLine: View {
    let systemName: String
    let text: String
    var color: Color = Theme.secondary

    var body: some View {
        Label {
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemName)
                .frame(width: 16)
        }
        .foregroundStyle(color)
    }
}
