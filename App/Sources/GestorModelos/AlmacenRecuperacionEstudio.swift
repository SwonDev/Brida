//
//  AlmacenRecuperacionEstudio.swift — disco y registro de la recuperación
//
//  La instantánea de la sesión del Estudio se guarda como un único JSON dentro
//  del almacén de Brida, con escritura atómica. El registro es un JSONL acotado
//  que indica qué se recuperó (y qué se descartó) en cada arranque: sirve para
//  saber qué quedó en marcha y qué se venció, sin releer logs de procesos.
//
//  Nada aquí lanza ni lee trabajos: solo archivos propios. El estado en memoria
//  lo administra `AlmacenEstudio`.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenRecuperacionEstudio {
    static let compartido = AlmacenRecuperacionEstudio()

    /// Tope del registro JSONL; cuando se supera, se conserva la mitad más reciente.
    static let topeRegistro = 200

    @ObservationIgnored @RutaDeBrida var directorio: URL
    /// Cambia con cada episodio registrado: las vistas que leen el registro se actualizan.
    private(set) var cambios = 0

    init(directorio: URL? = nil) {
        _directorio = RutaDeBrida((directorio ?? AlmacenBrida.base().appendingPathComponent("recuperacion", isDirectory: true))
            .standardizedFileURL)
    }

    var archivoSnapshot: URL { directorio.appendingPathComponent("estudio-recuperacion.json", isDirectory: false) }
    var archivoRegistro: URL { directorio.appendingPathComponent("registro-recuperacion.jsonl", isDirectory: false) }

    // MARK: - Instantánea

    /// Lee la instantánea; `nil` si no existe o es inválida. Un archivo corrupto
    /// se retira: nunca se resucita un estado que la validación rechazó.
    func cargar() -> SnapshotRecuperacionEstudio? {
        guard FileManager.default.fileExists(atPath: archivoSnapshot.path) else { return nil }
        let datos: Data
        do {
            datos = try Data(contentsOf: archivoSnapshot)
        } catch {
            return nil
        }
        guard let snapshot = try? JSONDecoder().decode(SnapshotRecuperacionEstudio.self, from: datos) else {
            try? FileManager.default.removeItem(at: archivoSnapshot)
            return nil
        }
        guard snapshot.esValido else {
            try? FileManager.default.removeItem(at: archivoSnapshot)
            return nil
        }
        return snapshot
    }

    /// Guarda el estado con escritura atómica; nunca deja un archivo a medias.
    @discardableResult
    func guardar(_ snapshot: SnapshotRecuperacionEstudio) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
            let datos = try JSONEncoder().encode(snapshot)
            try datos.write(to: archivoSnapshot, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func descartar() {
        try? FileManager.default.removeItem(at: archivoSnapshot)
    }

    // MARK: - Registro

    /// Añade una línea al registro y acota el archivo. Los fallos de escritura
    /// no se propagan: el registro es informativo, no una orden.
    @discardableResult
    func registrar(tipo: String, modalidad: String, jobId: String? = nil,
                   detalle: String? = nil, fecha: Date = Date()) -> LineaRegistroRecuperacion {
        cambios += 1
        let linea = LineaRegistroRecuperacion(tipo: tipo, modalidad: modalidad,
                                              jobId: jobId, detalle: detalle, fecha: fecha)
        do {
            try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
            var texto = ""
            if let datos = try? String(contentsOf: archivoRegistro, encoding: .utf8) {
                texto = datos
            }
            let nueva = linea.jsonLine()
            texto += (texto.isEmpty ? "" : "\n") + nueva
            let lineas = texto.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            let recortadas = Array(lineas.suffix(Self.topeRegistro))
            try recortadas.joined(separator: "\n").write(to: archivoRegistro, atomically: true, encoding: .utf8)
        } catch {
            // Informativo; no interrumpe la acción que registra.
        }
        return linea
    }

    /// Últimas líneas del registro, más reciente primero.
    func registro(limite: Int = 5) -> [LineaRegistroRecuperacion] {
        guard let datos = try? String(contentsOf: archivoRegistro, encoding: .utf8) else { return [] }
        let lineas = datos.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        return lineas.suffix(Self.topeRegistro).compactMap { linea in
            guard let linea = linea.data(using: .utf8),
                  let registro = try? JSONDecoder().decode(LineaRegistroRecuperacion.self, from: linea) else { return nil }
            return registro
        }.reversed().prefix(limite).map { $0 }
    }
}

private extension LineaRegistroRecuperacion {
    func jsonLine() -> String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}
