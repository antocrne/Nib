import AppKit
import SwiftUI

/// Apparence de Nib, réglable dans les Réglages. Sombre par défaut.
enum Appearance: String, CaseIterable, Identifiable {
    case dark, light, system

    static let storageKey = "appearance"
    static let `default` = Appearance.dark

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .dark: "Sombre"
        case .light: "Clair"
        case .system: "Automatique"
        }
    }

    /// `nil` : l'apparence de macOS.
    var nsAppearance: NSAppearance? {
        switch self {
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        case .system: nil
        }
    }

    @MainActor
    func apply() {
        NSApp.appearance = nsAppearance
    }

    @MainActor
    static func applyStored() {
        let stored = UserDefaults.standard.string(forKey: storageKey).flatMap(Appearance.init(rawValue:))
        (stored ?? .default).apply()
    }
}

/// Couleur d'accent de Nib (bouton principal, sélection, progression de la copie), réglable dans
/// les Réglages. Graphite par défaut : blanc sur noir, noir sur blanc en thème clair.
/// Pas de vert, d'orange ni de rouge : ils sont réservés aux états (vérifié, décision, échec).
enum AccentChoice: String, CaseIterable, Identifiable {
    case graphite, plum, blue, pink, copper

    static let storageKey = "accent"
    static let `default` = AccentChoice.graphite

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .graphite: "Graphite"
        case .plum: "Prune"
        case .blue: "Bleu"
        case .pink: "Rose"
        case .copper: "Cuivre"
        }
    }

    /// Teinte en thème clair (assez foncée pour du texte blanc) et en thème sombre (assez claire pour du texte noir).
    var hex: (light: UInt32, dark: UInt32) {
        switch self {
        case .graphite: (0x1D1D1F, 0xF5F5F7)
        case .plum: (0x7A3FC4, 0xC4A1FF)
        case .blue: (0x0A5FD1, 0x7DB8FF)
        case .pink: (0xB8266A, 0xFF8EC4)
        case .copper: (0x9C4A22, 0xF0A57E)
        }
    }

    /// Choix actuel, lu dans les préférences.
    static var current: AccentChoice {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AccentChoice.init(rawValue:)) ?? .default
    }
}
