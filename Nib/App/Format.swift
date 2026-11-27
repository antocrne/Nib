import Foundation

/// Formats d'affichage (tailles, durées, débits, dates), en français.
enum Format {
    /// Langue de l'interface avec la région du Mac : « 1,69 Go » en français, « 1.69 GB » en anglais.
    static let locale: Locale = {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let region = Locale.current.region?.identifier ?? "FR"
        return Locale(identifier: "\(language)_\(region)")
    }()

    static func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file).locale(locale))
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        "\(bytes(Int64(bytesPerSecond)))/s"
    }

    static func count(_ value: Int) -> String {
        value.formatted(.number.locale(locale))
    }

    /// « 14 min », « 1 h 20 min », « moins d’une minute ».
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        if seconds < 60 { return String(localized: "moins d’une minute") }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return String(localized: "\(minutes) min") }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? String(localized: "\(hours) h") : String(localized: "\(hours) h \(rest) min")
    }

    /// Durée écoulée précise : « 14 min 08 s », « 42 s ».
    static func elapsed(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        if total < 60 { return String(localized: "\(total) s") }
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        if hours > 0 { return String(localized: "\(hours) h \(minutes) min") }
        return String(localized: "\(minutes) min \(String(format: "%02d", secs)) s")
    }

    /// « 12 nov. »
    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
    }

    /// « 20 nov. 2026 à 14:03 »
    static func dateTime(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(locale))
    }

    /// Langue de l'interface : celle du Mac si Nib la connaît, l'anglais sinon.
    static var isFrench: Bool { locale.language.languageCode?.identifier == "fr" }

    /// « 1 fichier », « 12 fichiers ». En français, 0 est au singulier ; en anglais, au pluriel.
    static func files(_ count: Int) -> String {
        let singular = isFrench ? count <= 1 : count == 1
        return singular ? String(localized: "\(count) fichier") : String(localized: "\(Format.count(count)) fichiers")
    }

    /// « 42 % » en français, « 42% » en anglais. Arrondi vers le bas : 100 % seulement quand tout est fini.
    static func percent(_ fraction: Double) -> String {
        let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        let floored = (clamped * 100).rounded(.down) / 100
        return floored.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
}
