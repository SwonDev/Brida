//
//  GuardadoDiagnosticoSalud.swift — panel y escritura privada del diagnóstico
//
//  El contenido llega ya saneado por `diagnostico_exportable` y no se recompone:
//  se escriben sus bytes exactos. La escritura va a un temporal 0600 en la misma
//  carpeta, se verifica byte a byte y solo entonces se renombra sobre el destino,
//  que es atómico en APFS. Cancelar el panel no escribe nada. Los textos no
//  muestran rutas personales; la ruta elegida se queda en la app y nunca viaja al
//  backend.
//
//  El escritor es `nonisolated` y `@concurrent`: la E/S corre fuera del hilo
//  principal aunque el destino sea una unidad lenta. El panel se queda en
//  `@MainActor`. Un destino que sea enlace simbólico no se sigue ni se
//  reemplaza: se avisa y no se toca.
//

import AppKit
import Foundation
import GestorModelosCore

/// Resultado del guardado, con texto de cara a la persona. No devuelve la ruta
/// personal: solo el nombre del archivo, que es lo único que puede mostrarse.
public enum ResultadoGuardadoDiagnostico: Equatable, Sendable {
    case cancelado
    case guardado(nombre: String)
    case fallo(String)
}

/// Fallos internos del escritor; nunca contienen la ruta del destino. Los casos
/// de sistema llevan el `errno` de la llamada que falló para poder distinguir
/// permiso, volumen de solo lectura y disco lleno.
public nonisolated enum ErrorEscritura: Error, Equatable, Sendable {
    case noSePudoCrear(Int32)
    case noSePudoEscribir(Int32)
    case noSePudoSincronizar(Int32)
    case noSePudoMover(Int32)
    case noSePudoLeer
    case bytesNoCoinciden
    case destinoEsEnlaceSimbólico
}

/// Escritura atómica y privada de un documento ya saneado.
public nonisolated enum EscritorDiagnosticoSalud {
    /// Comprueba los bytes ya escritos en el temporal. Inyectable para probar la
    /// discrepancia sin depender de un fallo real del disco.
    public typealias Verificador = @Sendable (URL, Data) throws -> Bool

    /// Escribe `datos` en `destino` con permisos 0600 y comprueba los bytes del
    /// temporal antes de publicarlo. Ante cualquier error no queda archivo
    /// parcial ni temporal, y el destino previo (si existía) se conserva.
    @concurrent
    public static func escribirAtomicoPrivado(
        _ datos: Data,
        en destino: URL,
        verificar: Verificador? = nil
    ) async throws {
        // No se sigue un enlace: reemplazarlo por un archivo normal sin avisar
        // dejaría al objetivo intacto pero con una sorpresa para la persona.
        if esEnlaceSimbólico(destino) { throw ErrorEscritura.destinoEsEnlaceSimbólico }
        let comprobar = verificar ?? { url, esperado in try leerBytes(url) == esperado }
        let carpeta = destino.deletingLastPathComponent()
        let temporal = carpeta.appendingPathComponent(".brida-diagnostico-\(UUID().uuidString).tmp")
        var descriptor: Int32 = -1
        do {
            descriptor = open(temporal.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw ErrorEscritura.noSePudoCrear(errno) }
            // Un `umask` restrictivo puede dejar 0400 aunque el modo pedido sea
            // 0600. Se fija antes de escribir, así no hay ventana de exposición.
            guard fchmod(descriptor, 0o600) == 0 else { throw ErrorEscritura.noSePudoCrear(errno) }
            try escribirTodo(descriptor, datos)
            // En macOS `fsync` no vacía la caché del disco; `F_FULLFSYNC` sí.
            let sincronizado = fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0
            guard sincronizado else { throw ErrorEscritura.noSePudoSincronizar(errno) }
            close(descriptor)
            descriptor = -1
            guard try comprobar(temporal, datos) else { throw ErrorEscritura.bytesNoCoinciden }
            // `rename` no sigue el enlace del destino: sustituye el propio
            // enlace, nunca su objetivo.
            guard rename(temporal.path, destino.path) == 0 else {
                throw ErrorEscritura.noSePudoMover(errno)
            }
        } catch {
            if descriptor >= 0 { close(descriptor) }
            do {
                try FileManager.default.removeItem(at: temporal)
            } catch {
                // El error original explica el fallo; si la limpieza también falla,
                // no lo sustituimos ni exponemos la ruta temporal.
            }
            throw error
        }
    }

    static func esEnlaceSimbólico(_ url: URL) -> Bool {
        do {
            return try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
        } catch {
            return false
        }
    }

    private static func escribirTodo(_ descriptor: Int32, _ datos: Data) throws {
        try datos.withUnsafeBytes { crudo in
            var pendiente = crudo.count
            var puntero = crudo.baseAddress
            while pendiente > 0 {
                guard let base = puntero else { throw ErrorEscritura.noSePudoEscribir(EIO) }
                let escritos = write(descriptor, base, pendiente)
                guard escritos > 0 else { throw ErrorEscritura.noSePudoEscribir(errno) }
                pendiente -= escritos
                puntero = base.advanced(by: escritos)
            }
        }
    }

    private static func leerBytes(_ url: URL) throws -> Data {
        do { return try Data(contentsOf: url) }
        catch { throw ErrorEscritura.noSePudoLeer }
    }
}

/// Textos del panel y del resultado. Sin rutas personales ni datos de la sesión.
/// Los errores ajenos al guardado se traducen con `ErrorLegible`, el traductor
/// único de la app: ninguna pantalla pinta un error en crudo.
public enum TextosDiagnosticoSalud {
    public static var tituloPanel: String { TextosZona02b.texto("zona02b.guardadodiagnosticosaludswift.001") }
    public static var mensajePanel: String { TextosZona02b.texto("zona02b.guardadodiagnosticosaludswift.002") }
    public static var mensajeCancelado: String { TextosZona02b.texto("zona02b.guardadodiagnosticosaludswift.003") }
    public static var mensajeFallo: String { TextosZona02b.texto("zona02b.guardadodiagnosticosaludswift.004") }
    public static var mensajeBytesNoCoinciden: String { TextosZona02b.texto("zona02b.guardadodiagnosticosaludswift.005") }
    public static let mensajeEnlaceSimbólico =
        TextosZona02b.texto("zona02b.guardadodiagnosticosaludswift.006")

    /// Texto de un error ya tipado. Nunca repite el mensaje crudo del backend ni
    /// interpola un código que no cumpla la regla de `diagnostico_exportable`
    /// (`^[a-z0-9_.:-]{1,64}$`).
    public static func mensaje(para error: Error) -> String {
        switch error {
        case let ErrorBackend.fallo(codigo, _):
            let sufijo = codigoSaneado(codigo).map { TextosZona02b.texto("zona02b.guardadodiagnosticosaludswift.007", [String(describing: ($0))]) } ?? ""
            return TextosZona02b.texto("zona02b.guardadodiagnosticosaludswift.008", [String(describing: (sufijo))])
        case ErrorBackend.datosNoValidos, ErrorBackend.confirmacionInvalida:
            return TextosZona02b.texto("zona02b.guardadodiagnosticosaludswift.009")
        case let escritura as ErrorEscritura:
            return mensaje(para: escritura)
        default:
            return ErrorLegible.causa(error, respaldo: mensajeFallo)
        }
    }

    public static func nombrePorDefecto(fecha: Date = Date()) -> String {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.calendar = Calendar(identifier: .gregorian)
        formato.timeZone = TimeZone(secondsFromGMT: 0)
        formato.dateFormat = "yyyy-MM-dd"
        return "diagnostico-salud-\(formato.string(from: fecha)).brida.json"
    }

    private static func mensaje(para error: ErrorEscritura) -> String {
        switch error {
        case .bytesNoCoinciden:
            return mensajeBytesNoCoinciden
        case .destinoEsEnlaceSimbólico:
            return mensajeEnlaceSimbólico
        case .noSePudoLeer:
            return mensajeFallo
        case let .noSePudoCrear(codigo), let .noSePudoEscribir(codigo),
             let .noSePudoSincronizar(codigo), let .noSePudoMover(codigo):
            return mensaje(paraErrno: codigo)
        }
    }

    private static func mensaje(paraErrno codigo: Int32) -> String {
        switch codigo {
        case EACCES, EPERM:
            return ErrorLegible.causa(CocoaError(.fileWriteNoPermission))
        case EROFS:
            return ErrorLegible.causa(CocoaError(.fileWriteVolumeReadOnly))
        case ENOSPC:
            return ErrorLegible.causa(CocoaError(.fileWriteOutOfSpace))
        default:
            return mensajeFallo
        }
    }

    static func codigoSaneado(_ codigo: String) -> String? {
        codigo.range(of: #"^[a-z0-9_.:-]{1,64}$"#, options: .regularExpression) == nil ? nil : codigo
    }
}

/// Flujo de guardado con el panel. `elegirDestino` es inyectable para probar la
/// cancelación y los fallos sin abrir interfaz. El panel se queda en el actor
/// principal; la escritura se espera fuera de él.
public enum GuardadoDiagnosticoSalud {
    public static func guardar(
        _ exportacion: ExportacionSalud,
        nombreSugerido: String = TextosDiagnosticoSalud.nombrePorDefecto(),
        elegirDestino: @MainActor (String) -> URL? = pedirDestino
    ) async -> ResultadoGuardadoDiagnostico {
        guard let destino = elegirDestino(nombreSugerido) else { return .cancelado }
        do {
            try await EscritorDiagnosticoSalud.escribirAtomicoPrivado(exportacion.datos, en: destino)
            return .guardado(nombre: destino.lastPathComponent)
        } catch {
            return .fallo(TextosDiagnosticoSalud.mensaje(para: error))
        }
    }

    /// Panel de guardado. El mensaje no incluye rutas; el destino se queda local.
    @MainActor
    public static func pedirDestino(_ nombreSugerido: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = TextosDiagnosticoSalud.tituloPanel
        panel.message = TextosDiagnosticoSalud.mensajePanel
        panel.nameFieldStringValue = nombreSugerido
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.setAccessibilityLabel(TextosDiagnosticoSalud.tituloPanel)
        panel.setAccessibilityHelp(TextosDiagnosticoSalud.mensajePanel)
        return panel.runModal() == .OK ? panel.url : nil
    }
}
