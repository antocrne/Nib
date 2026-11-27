import AppKit

/// Presse-papiers de Nib, partagé entre l'extension Finder (sandboxée) et l'application.
///
/// « Copier avec Nib » y dépose les chemins, sans toucher au presse-papiers du système.
/// « Coller avec Nib » y ajoute une demande à usage unique, puis réveille l'application avec
/// `nib://paste?token=…`. L'URL ne contient aucun chemin : un lien trouvé sur une page web ne peut
/// donc lancer aucune copie, faute de connaître le jeton de la dernière demande.
enum FinderClipboard {
    static let urlScheme = "nib"
    static let pasteHost = "paste"
    private static let requestLifetime: TimeInterval = 60

    private struct PasteRequest: Codable {
        var token: String
        var destination: String
        var date: Date
    }

    private struct Contents: Codable {
        var sources: [String] = []
        var request: PasteRequest?
    }

    private static var pasteboard: NSPasteboard { NSPasteboard(name: .init("app.nib.clipboard")) }
    private static let contentsType = NSPasteboard.PasteboardType("app.nib.clipboard-contents")

    private static func read() -> Contents {
        pasteboard.data(forType: contentsType)
            .flatMap { try? JSONDecoder().decode(Contents.self, from: $0) } ?? Contents()
    }

    private static func write(_ contents: Contents) {
        guard let data = try? JSONEncoder().encode(contents) else { return }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: contentsType)
    }

    /// Éléments en attente d'être collés. Ils restent après un collage, comme dans le Finder.
    static var sources: [URL] {
        read().sources.map { URL(fileURLWithPath: $0) }
    }

    static func setSources(_ urls: [URL]) {
        write(Contents(sources: urls.map(\.path)))
    }

    static func clear() {
        write(Contents())
    }

    /// Enregistre une demande de collage et renvoie l'URL qui réveille l'application.
    static func makePasteRequest(into destination: URL) -> URL? {
        var contents = read()
        let token = UUID().uuidString
        contents.request = PasteRequest(token: token, destination: destination.path, date: Date())
        write(contents)
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = pasteHost
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        return components.url
    }

    /// Consomme la demande désignée par l'URL. Une demande inconnue, expirée ou déjà traitée ne donne rien.
    static func takePasteRequest(from url: URL) -> (sources: [URL], destination: URL)? {
        guard url.scheme == urlScheme, url.host == pasteHost,
              let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "token" })?.value else { return nil }
        var contents = read()
        guard let request = contents.request, request.token == token,
              abs(request.date.timeIntervalSinceNow) < requestLifetime, !contents.sources.isEmpty else { return nil }
        contents.request = nil
        write(contents)
        return (contents.sources.map { URL(fileURLWithPath: $0) }, URL(fileURLWithPath: request.destination))
    }
}
