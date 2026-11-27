import Foundation
import UserNotifications
import NibCore

/// Notifications, quand Nib n'est pas au premier plan : fin d'une copie, collage qui attend une décision.
final class Notifier: Sendable {
    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notify(title: String, body: String, id: String = UUID().uuidString, sound: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func notifyFinished(_ summary: JobReportSummary) {
        let size = Format.bytes(summary.copiedBytes)
        let body: String
        switch summary.finalState {
        case .completed:
            body = summary.wasVerified
                ? String(localized: "Copie terminée et vérifiée : \(Format.files(summary.copiedFiles)) (\(size)).")
                : String(localized: "Copie terminée, sans vérification : \(Format.files(summary.copiedFiles)) (\(size)).")
        case .completedWithErrors:
            body = summary.problemCount == 1
                ? String(localized: "Copie terminée, 1 fichier non copié.")
                : String(localized: "Copie terminée, \(Format.count(summary.problemCount)) fichiers non copiés.")
        case .cancelled:
            body = String(localized: "Copie annulée.")
        default:
            body = String(localized: "La copie a échoué.")
        }
        notify(title: summary.name, body: body, id: summary.id.uuidString, sound: true)
    }
}
