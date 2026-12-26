//
//  MedicionArranque.swift — medidor de arranque, sección y miniaturas
//
//  Los signposts (`OSSignposter`) se emiten siempre y cuestan casi nada; se leen
//  con Instruments o `log stream --signpost`. El registro en JSON solo existe en
//  compilaciones DEBUG y solo si `BRIDA_MEDIR_S24` apunta a un archivo. Así las
//  mediciones «antes» y «después» salen del mismo medidor, sin tocar la release.
//
//  Vive en `GestorModelosCore` porque el cargador de imágenes (también en Core)
//  necesita medir memoria, disco, red, decodificación y presentación con el mismo
//  origen de tiempo que las secciones. El origen es el lanzamiento real del
//  proceso (sysctl), no la primera llamada: incluye dyld y la inicialización.
//

import Darwin
import Foundation
import OSLog

nonisolated public enum MedicionArranque {
    private static let signposter = OSSignposter(
        subsystem: IdentidadBrida.aplicacion, category: "arranque-s24")

    /// Instante del lanzamiento del proceso según el kernel. Se fuerza en lo
    /// primero de `AppEntry.init`; si el kernel no lo da, cae a `Date()`.
    private static let arranque: Date = DatosProceso.inicio(getpid()) ?? Date()

    /// Llamar en lo primero de `AppEntry.init`: fija el origen de los milisegundos.
    public static func iniciar() {
        _ = arranque
    }

    /// Milisegundos desde el lanzamiento del proceso.
    public static var desdeArranqueMs: Double { milisegundos(desde: arranque) }

    /// Registra un hito con su milisegundo desde el arranque y, en DEBUG, lo añade al JSON.
    /// `duracionMs` mide un tramo concreto (una miniatura, una decodificación); `ms`
    /// sigue siendo el instante absoluto desde el lanzamiento.
    public static func registrar(
        _ evento: String, seccion: String, origen: String = "", duracionMs: Double? = nil
    ) {
        let ms = Date().timeIntervalSince(arranque) * 1000
        if let duracionMs {
            signposter.emitEvent(
                "s24", id: .exclusive,
                "\(evento, privacy: .public) \(seccion, privacy: .public) \(origen, privacy: .public) \(duracionMs, privacy: .public)")
        } else {
            signposter.emitEvent(
                "s24", id: .exclusive,
                "\(evento, privacy: .public) \(seccion, privacy: .public) \(origen, privacy: .public)")
        }
        #if DEBUG
        escribirJSON(evento: evento, seccion: seccion, origen: origen, ms: ms, duracionMs: duracionMs)
        #endif
    }

    /// Milisegundos transcurridos desde `inicio`, redondeados a una décima.
    public static func milisegundos(desde inicio: Date) -> Double {
        let ms = Date().timeIntervalSince(inicio) * 1000
        return (ms * 10).rounded() / 10
    }

    #if DEBUG
    private static func escribirJSON(
        evento: String, seccion: String, origen: String, ms: Double, duracionMs: Double?
    ) {
        guard let ruta = ProcessInfo.processInfo.environment["BRIDA_MEDIR_S24"], !ruta.isEmpty else { return }
        var linea: [String: Any] = [
            "evento": evento, "seccion": seccion, "origen": origen,
            "ms": (ms * 10).rounded() / 10,
        ]
        if let duracionMs { linea["duracion_ms"] = (duracionMs * 10).rounded() / 10 }
        guard var datos = try? JSONSerialization.data(withJSONObject: linea, options: [.sortedKeys]) else { return }
        datos.append(0x0A)
        let url = URL(fileURLWithPath: ruta)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let manejador = try? FileHandle(forWritingTo: url) else { return }
        defer { try? manejador.close() }
        _ = try? manejador.seekToEnd()
        try? manejador.write(contentsOf: datos)
    }
    #endif
}
