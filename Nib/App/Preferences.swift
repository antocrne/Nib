import Foundation
import Observation
import ServiceManagement
import NibCore

/// Préréglage : une ou plusieurs destinations habituelles et leurs options (manifeste, éjection).
struct Preset: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Chemins des destinations (disques ou dossiers).
    var destinations: [String]
    var writeManifest: Bool
    var hashAlgorithm: HashAlgorithm
    var ejectWhenDone: Bool
}

/// Préférences de l'utilisateur, enregistrées dans `UserDefaults`.
@MainActor
@Observable
final class Preferences {
    /// Destinations épinglées, en tête de liste.
    var favorites: [String] { didSet { save() } }
    /// Dernières destinations utilisées, la plus récente d'abord.
    private(set) var recents: [String] { didSet { save() } }
    var presets: [Preset] { didSet { save() } }
    /// Déposer un manifeste de contrôle avec chaque copie.
    var writeManifest: Bool { didSet { save() } }
    var hashAlgorithm: HashAlgorithm { didSet { save() } }
    /// Relire chaque fichier copié et le comparer à l'original (activé par défaut).
    var verifyAfterCopy: Bool { didSet { save() } }
    var onboardingDone: Bool { didSet { save() } }

    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let favorites = "favorites"
        static let recents = "recents"
        static let presets = "presets"
        static let manifest = "writeManifest"
        static let algorithm = "hashAlgorithm"
        static let verify = "verifyAfterCopy"
        static let onboarding = "onboardingDone"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = defaults.stringArray(forKey: Key.favorites) ?? []
        recents = defaults.stringArray(forKey: Key.recents) ?? []
        presets = defaults.data(forKey: Key.presets).flatMap { try? JSONDecoder().decode([Preset].self, from: $0) } ?? []
        writeManifest = defaults.object(forKey: Key.manifest) as? Bool ?? false
        hashAlgorithm = defaults.string(forKey: Key.algorithm).flatMap(HashAlgorithm.init(rawValue:)) ?? .xxh64
        verifyAfterCopy = defaults.object(forKey: Key.verify) as? Bool ?? true
        onboardingDone = defaults.bool(forKey: Key.onboarding)
    }

    private func save() {
        defaults.set(favorites, forKey: Key.favorites)
        defaults.set(recents, forKey: Key.recents)
        defaults.set(try? JSONEncoder().encode(presets), forKey: Key.presets)
        defaults.set(writeManifest, forKey: Key.manifest)
        defaults.set(hashAlgorithm.rawValue, forKey: Key.algorithm)
        defaults.set(verifyAfterCopy, forKey: Key.verify)
        defaults.set(onboardingDone, forKey: Key.onboarding)
    }

    // MARK: Favoris et récents

    func isFavorite(_ url: URL) -> Bool {
        favorites.contains(url.standardizedFileURL.path)
    }

    func toggleFavorite(_ url: URL) {
        let path = url.standardizedFileURL.path
        if let index = favorites.firstIndex(of: path) {
            favorites.remove(at: index)
        } else {
            favorites.append(path)
        }
    }

    /// Mémorise les destinations d'une copie lancée.
    func noteUsed(_ destinations: [Destination]) {
        var list = recents
        for destination in destinations.reversed() {
            let path = destination.url.standardizedFileURL.path
            list.removeAll { $0 == path }
            list.insert(path, at: 0)
        }
        recents = Array(list.prefix(8))
    }

    // MARK: Préréglages

    func addPreset(_ preset: Preset) {
        presets.append(preset)
    }

    func deletePreset(_ preset: Preset) {
        presets.removeAll { $0.id == preset.id }
    }
}

/// Ouvrir Nib à l'ouverture de session (élément de connexion de l'app).
enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static var requiresApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
