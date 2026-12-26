//
//  ArchivoVistaAbierta.swift — la sección y la pestaña que se ven ahora, para el Asistente.
//
//  La herramienta `ui_estado` de brida_mcp lee este archivo: así responde con lo que hay en pantalla y no
//  con lo último que ella misma pidió abrir. Solo guarda identificadores de sección y de pestaña.
//

import Foundation
import GestorModelosCore
import OSLog

nonisolated struct ArchivoVistaAbierta: Sendable {
    private struct Vista: Encodable {
        let seccion: String
        let pestana: String?
    }

    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "asistente-vista")
    /// En serie y en el orden de los cambios: la última pestaña que se abre es la que queda escrita.
    private static let cola = DispatchQueue(label: "\(IdentidadBrida.aplicacion).vista-abierta", qos: .utility)

    let url: URL

    init(carpeta: URL) {
        url = carpeta.appending(path: "vista.json")
    }

    /// El de la app instalada, en la carpeta del servidor MCP. Una app de pruebas solo anota en su propia carpeta.
    @MainActor static func deEstaApp(bundle: String = Bundle.main.bundleIdentifier ?? "") -> ArchivoVistaAbierta? {
        #if DEBUG
        if let carpeta = ModoE2EAsistente.directorioDatos {
            return ArchivoVistaAbierta(carpeta: URL(filePath: carpeta, directoryHint: .isDirectory))
        }
        #endif
        guard bundle == SeleccionAlmacenFirmaBrida.bundleIDInstalado, !ArgumentosCaptura.esCaptura else { return nil }
        return ArchivoVistaAbierta(carpeta: URL.homeDirectory.appending(
            path: ".local/state/modelos-motores/asistente", directoryHint: .isDirectory))
    }

    func anotar(seccion: String, pestana: String?) {
        Self.cola.async { [self] in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(Vista(seccion: seccion, pestana: pestana)).write(to: url, options: .atomic)
            } catch {
                Self.registro.error("No se pudo anotar la vista abierta: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Espera a que se escriba lo ya anotado.
    static func terminarEscrituras() {
        cola.sync {}
    }
}
