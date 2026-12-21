#if os(macOS)
import AppKit
import Foundation

/// Versión de la app. Una sola fuente: la usan Ajustes → Novedades y
/// el comprobador de actualizaciones.
///
/// OJO: sube en cada cambio o grupo de cambios (ver «Versionado
/// continuo» en docs/DEVELOPER.md) y hay que añadir su entrada en
/// `NotchNews.releases`.
enum AppVersion {
    static let current = "v1.8.8"
}

/// Comprueba y aplica actualizaciones desde GitHub.
///
/// Dos vías, porque no siempre hay release publicado:
///  1. **Release con `NOTCH.zip`** más nuevo que `AppVersion.current`
///     → se descarga, se sustituye la app y se relanza (auto-update).
///  2. **Sin release** → se compara el último commit del repo con la
///     fecha de compilación de ESTE binario: si hay cambios, se abre
///     GitHub para que el usuario los vea (no se puede instalar un
///     commit sin compilar).
///
/// Solo se lee `api.github.com`; nada de telemetría.
enum NotchUpdater {
    static let repo = "adrian-9559/NOTCH"
    static var repoURL: URL { URL(string: "https://github.com/\(repo)")! }
    static var releasesURL: URL { URL(string: "https://github.com/\(repo)/releases")! }

    struct Release: Decodable {
        let tag_name: String
        let html_url: String
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        var zipURL: URL? {
            assets.first { $0.name == "NOTCH.zip" }
                .flatMap { URL(string: $0.browser_download_url) }
        }
    }

    enum Failure: Error {
        case network
        case http(Int)
        case malformed
        case noZip
    }

    enum Outcome {
        /// Nada más nuevo que lo instalado.
        case upToDate
        /// Hay un release más nuevo con zip listo para instalar.
        case release(Release)
        /// Hay commits más nuevos que esta compilación (sin release).
        case commits(Date)
        case failure(Failure)
    }

    // MARK: - Versión y compilación

    /// "v1.2.3" → [1,2,3] (compara por números, no por texto).
    private static func numbers(_ s: String) -> [Int] {
        s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }

    static func isNewer(_ tag: String) -> Bool {
        let a = numbers(tag), b = numbers(AppVersion.current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Fecha de compilación de este binario (mtime del ejecutable):
    /// es con lo que se compara el último commit de GitHub.
    static var buildDate: Date? {
        guard let p = Bundle.main.executablePath,
              let attrs = try? FileManager.default.attributesOfItem(atPath: p)
        else { return nil }
        return attrs[.modificationDate] as? Date
    }

    /// Fecha corta y legible para el estado («1 dic, 13:42»).
    static func dateLabel(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "d MMM, HH:mm"
        return f.string(from: d)
    }

    // MARK: - Consulta

    /// ¿Se puede auto-instalar? Solo si la app vive en Aplicaciones:
    /// sustituir un build de desarrollo no tendría sentido.
    static var canAutoInstall: Bool {
        Bundle.main.bundleURL.path.contains("/Applications/")
    }

    static func check(completion: @escaping (Outcome) -> Void) {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            completion(.failure(.malformed)); return
        }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, response, error in
            if error != nil { completion(.failure(.network)); return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200, let data = data {
                guard let rel = try? JSONDecoder().decode(Release.self, from: data) else {
                    completion(.failure(.malformed)); return
                }
                if isNewer(rel.tag_name) {
                    if rel.zipURL != nil { completion(.release(rel)) }
                    else { completion(.failure(.noZip)) }
                } else {
                    completion(.upToDate)
                }
                return
            }
            if code == 404 { checkCommits(completion: completion); return } // sin releases aún
            completion(.failure(.http(code)))
        }.resume()
    }

    /// Último commit del repo por defecto (fallback sin releases).
    private static func checkCommits(completion: @escaping (Outcome) -> Void) {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/commits?per_page=1") else {
            completion(.failure(.malformed)); return
        }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, response, error in
            if error != nil { completion(.failure(.network)); return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let data = data else {
                completion(.failure(.http(code))); return
            }
            struct Item: Decodable {
                struct CommitBody: Decodable {
                    struct When: Decodable { let date: String }
                    let committer: When
                }
                let commit: CommitBody
            }
            guard let items = try? JSONDecoder().decode([Item].self, from: data),
                  let first = items.first else { completion(.failure(.malformed)); return }
            let fmt = ISO8601DateFormatter()
            guard let last = fmt.date(from: first.commit.committer.date) else {
                completion(.failure(.malformed)); return
            }
            guard let built = buildDate else { completion(.commits(last)); return }
            completion(last > built.addingTimeInterval(-60) ? .commits(last) : .upToDate)
        }.resume()
    }

    // MARK: - Instalación

    /// Descarga el zip del release, lo descomprime y SUSTITUYE la app
    /// actual (solo si está en /Applications). Devuelve la ruta de la
    /// app nueva ya instalada.
    static func install(_ rel: Release,
                        completion: @escaping (Result<URL, Failure>) -> Void) {
        guard let zip = rel.zipURL else { completion(.failure(.noZip)); return }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("notch-update-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        URLSession.shared.downloadTask(with: zip) { loc, response, error in
            if error != nil { completion(.failure(.network)); return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(code) else { completion(.failure(.http(code))); return }
            guard let loc else { completion(.failure(.network)); return }
            let zipFile = tmp.appendingPathComponent("NOTCH.zip")
            do {
                if fm.fileExists(atPath: zipFile.path) { try fm.removeItem(at: zipFile) }
                try fm.moveItem(at: loc, to: zipFile)
            } catch { completion(.failure(.network)); return }

            // ditto es el descomprimir de macOS (respeta recursos y firmas).
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", zipFile.path, tmp.path]
            ditto.standardError = FileHandle.nullDevice
            guard (try? ditto.run()) != nil else { completion(.failure(.malformed)); return }
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else { completion(.failure(.malformed)); return }

            // El zip trae NotchApp.app (Scripts/make-release.sh); NOTCH.app
            // solo existe si el usuario renombró la app instalada. Se busca
            // cualquier .app descomprimido, con preferencia por esos dos.
            let candidates = ["NOTCH.app", "NotchApp.app"]
                .map { tmp.appendingPathComponent($0) }
            let looseApp = (try? fm.contentsOfDirectory(atPath: tmp.path))?
                .filter { $0.hasSuffix(".app") }.sorted()
                .first.map { tmp.appendingPathComponent($0) }
            guard let newApp = candidates.first(where: { fm.fileExists(atPath: $0.path) })
                ?? looseApp else { completion(.failure(.noZip)); return }
            // Descuarentena: el zip descargado llega marcado y Gatekeeper
            // volvería a quejarse de la app nueva.
            let xattr = Process()
            xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            xattr.arguments = ["-dr", "com.apple.quarantine", newApp.path]
            xattr.standardError = FileHandle.nullDevice
            if (try? xattr.run()) != nil { xattr.waitUntilExit() }

            let target = Bundle.main.bundleURL
            do {
                // A la papelera (deshacer posible) y luego la nueva.
                if fm.fileExists(atPath: target.path) {
                    try fm.trashItem(at: target, resultingItemURL: nil)
                }
                try fm.moveItem(at: newApp, to: target)
            } catch { completion(.failure(.malformed)); return }
            try? fm.removeItem(at: tmp)   // ya no hace falta el zip
            completion(.success(target))
        }.resume()
    }

    /// Relanza la app nueva cuando ésta termine de salir.
    static func relaunch(installing app: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c",
            "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; open '\(app.path)'"]
        sh.standardError = FileHandle.nullDevice
        try? sh.run()   // sin esperar: si no, no llegaríamos a terminate
    }
}
#endif
