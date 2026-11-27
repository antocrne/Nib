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
