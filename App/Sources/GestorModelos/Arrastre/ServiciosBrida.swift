//
//  ServiciosBrida.swift — «Enviar a Brida» y «Abrir en el Estudio» en Finder
//
//  macOS entrega la selección de otra app por el portapapeles del servicio.
//  El servicio no copia nada: clasifica y entrega al mismo enrutador que un
//  arrastre, con las rutas de alta y descarga que ya existen.
//
//  Los nombres y los tipos aceptados viven en Info.plist (NSServices), que
//  genera App/empaquetar.sh; sin esa declaración el servicio no aparece.
//

import AppKit
import Foundation
import GestorModelosCore

@MainActor
final class ServiciosBrida: NSObject {
    static let compartido = ServiciosBrida()

    /// «Enviar a Brida»: modelos, imágenes, vídeos, audio, documentos y
    /// carpetas. Decide el destino igual que soltar sobre la ventana.
    @objc func enviarABrida(_ pboard: NSPasteboard,
                            userData: String?,
                            error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        entregar(pboard, zona: .ventana, error: error)
    }

    /// «Abrir en el Estudio»: solo medios que el Estudio sabe usar como
    /// entrada. Un documento o un modelo se rechazan con su causa.
    @objc func abrirEnElEstudio(_ pboard: NSPasteboard,
                                userData: String?,
                                error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = leerURLs(de: pboard)
        guard !urls.isEmpty else {
            error.pointee = TextosZona02a.t("zona02a.arrastreserviciosbridaswift.001") as NSString
            return
        }
        for url in urls {
            // La validación usa la misma entrada que el clasificador: una ruta
            // local o el enlace completo, no solo su componente de ruta.
            let texto = url.isFileURL ? url.path : url.absoluteString
            switch ClasificadorSoltarBrida.clasificar(texto).tipo {
            case .imagen, .video, .audio:
                continue
            default:
                let nombre = url.isFileURL ? url.lastPathComponent : (url.host ?? url.absoluteString)
                error.pointee = TextosZona02a.t("zona02a.arrastreserviciosbridaswift.002", String(describing: (nombre))) as NSString
                return
            }
        }
        entregar(pboard, zona: .estudio, error: error)
    }

    /// «Trabajar aquí con Brida»: una carpeta. No empieza nada: la deja elegida.
    @objc func trabajarAqui(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let carpeta = leerURLs(de: pboard).first(where: { $0.isFileURL && $0.hasDirectoryPath }),
              let enlace = EnlaceTrabajar.url(carpeta: carpeta) else {
            error.pointee = TextosZona02c.t("trabajar.servicio.sin-carpeta") as NSString
            return
        }
        error.pointee = nil
        Task { await AperturaPrograma.abrirEnEstaBrida(enlace) }
    }

    // MARK: - Puerta común

    private func entregar(_ pboard: NSPasteboard, zona: ZonaSoltarBrida,
                          error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = leerURLs(de: pboard)
        guard !urls.isEmpty else {
            error.pointee = TextosZona02a.t("zona02a.arrastreserviciosbridaswift.003") as NSString
            return
        }
        error.pointee = nil
        Task { @MainActor in
            NSApp?.activate()
            await EnrutadorSoltarBrida.compartido.soltar(urls: urls, zona: zona)
        }
    }

    /// Archivos o enlaces del portapapeles del servicio. Nunca interpreta
    /// imágenes sueltas como archivos: el Servicio entrega rutas.
    private func leerURLs(de pboard: NSPasteboard) -> [URL] {
        let clases: [AnyClass] = [NSURL.self]
        let opciones: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: false]
        if let objetos = pboard.readObjects(forClasses: clases, options: opciones) as? [URL],
           !objetos.isEmpty {
            return objetos
        }
        if let texto = pboard.string(forType: .URL) ?? pboard.string(forType: .string) {
            let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
            if !limpio.isEmpty { return [URL(string: limpio) ?? URL(fileURLWithPath: limpio)] }
        }
        return []
    }
}
