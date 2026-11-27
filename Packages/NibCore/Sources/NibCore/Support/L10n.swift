import Foundation

/// Accès aux chaînes localisées du moteur (bundle du package, anglais + français).
/// Les clés sont les phrases anglaises : sans traduction, l'anglais s'affiche.
enum L10n {
    static func tr(_ key: String.LocalizationValue) -> String {
        String(localized: key, bundle: bundle)
    }

    /// Les messages suivent la langue de l'application qui utilise le moteur : une app en français seul
    /// (Nib Beta) les affiche en français même sur un Mac réglé en anglais. Une app en anglais et en
    /// français suit l'ordre des langues du système, comme avant.
    private static let bundle: Bundle = {
        if let language = Bundle.main.preferredLocalizations.first,
           let path = Bundle.module.path(forResource: language, ofType: "lproj"),
           let localized = Bundle(path: path) {
            return localized
        }
        return .module
    }()
}

/// Formatage partagé des tailles pour les messages du moteur.
enum Formatting {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
