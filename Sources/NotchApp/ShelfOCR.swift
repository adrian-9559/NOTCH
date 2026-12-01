#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Vision

// MARK: - OCR de las capturas (framework Vision)

/// Extrae el texto de las imágenes de la estantería para que el
/// estudiante pueda BUSCAR en sus capturas de clase («¿dónde estaba
/// ese teorema?»).
///
/// Vision es nativo de macOS: cero dependencias nuevas. Corre siempre
/// en background (una imagen tarda ~100-300 ms); el hilo principal no
/// se entera.
enum ShelfOCR {
    /// Idiomas de reconocimiento según el idioma de la app.
    /// Vision no hace transcripción fonética: lista los que aplica y
    /// además inglés, por si la captura mezcla idiomas.
    static func languages(for langCode: String) -> [String] {
        switch langCode {
        case "es": return ["es-ES", "en-US"]
        case "fr": return ["fr-FR", "en-US"]
        case "de": return ["de-DE", "en-US"]
        default: return ["en-US"]
        }
    }

    /// Texto del archivo de imagen, o `nil` si no hay nada legible.
    static func recognize(url: URL, languages: [String]) -> String? {
        // ImageIO en vez de NSImage: sin montar en memoria una imagen
        // grande de más (una captura retina son ~8 MB decodificados).
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return recognize(image, languages: languages)
    }

    static func recognize(_ image: CGImage, languages: [String]) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            // Imagen corrupta o sin permiso: no rompe la estantería.
            return nil
        }
        let lines = (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
#endif
