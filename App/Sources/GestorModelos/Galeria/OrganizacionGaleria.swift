//
//  OrganizacionGaleria.swift — tableros y etiquetas de la Galería
//
//  Solo guardan referencias por `jobId`: un tablero no contiene archivos, así que
//  borrarlo nunca toca una generación. El estado vive en UserDefaults, como los
//  favoritos, y se lee al preparar la sección, no en el init de la vista.
//

import Foundation
import Observation

/// Colección nombrada de generaciones.
nonisolated struct TableroGaleria: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var nombre: String
    var jobIds: [String]
}

/// Filtro de la rejilla por organización. `.todas` no filtra.
nonisolated enum FiltroOrganizacionGaleria: Equatable, Sendable {
    case todas
    case tablero(String)
    case etiqueta(String)
}

/// Tableros, etiquetas y versiones editadas, por generación original.
nonisolated struct OrganizacionGaleria: Codable, Equatable, Sendable {
    static let longitudMaximaNombre = 60
    static let longitudMaximaEtiqueta = 24

    private(set) var tableros: [TableroGaleria] = []
    /// `jobId` → etiquetas en el orden en que se añadieron.
    private(set) var etiquetasPorJob: [String: [String]] = [:]
    /// `jobId` original → versiones editadas, de la más antigua a la más reciente.
    private(set) var versionesPorJob: [String: [VersionEditadaGaleria]] = [:]

    /// Crea un tablero y devuelve su id, o nil si el nombre queda vacío.
    @discardableResult
    mutating func crearTablero(nombre: String, id: String = UUID().uuidString) -> String? {
        guard let limpio = Self.normalizarNombre(nombre) else { return nil }
        guard !tableros.contains(where: { $0.nombre.caseInsensitiveCompare(limpio) == .orderedSame }) else {
            return nil
        }
        tableros.append(TableroGaleria(id: id, nombre: limpio, jobIds: []))
        return id
    }

    /// Añade generaciones al final del tablero, sin repetir las que ya estaban.
    mutating func añadir(_ jobIds: [String], alTablero id: String) {
        guard let indice = tableros.firstIndex(where: { $0.id == id }) else { return }
        var vistos = Set(tableros[indice].jobIds)
        for jobId in jobIds where vistos.insert(jobId).inserted {
            tableros[indice].jobIds.append(jobId)
        }
    }

    mutating func quitar(_ jobIds: [String], delTablero id: String) {
        guard let indice = tableros.firstIndex(where: { $0.id == id }) else { return }
        let fuera = Set(jobIds)
        tableros[indice].jobIds.removeAll { fuera.contains($0) }
    }

    /// Borra el tablero. Las generaciones no se tocan.
    mutating func borrarTablero(_ id: String) {
        tableros.removeAll { $0.id == id }
    }

    /// Añade etiquetas a las generaciones indicadas. Sin distinguir mayúsculas, cada etiqueta aparece una vez por generación.
    @discardableResult
    mutating func etiquetar(_ jobIds: [String], con etiqueta: String) -> Bool {
        guard let limpia = Self.normalizarEtiqueta(etiqueta) else { return false }
        for jobId in jobIds {
            var actuales = etiquetasPorJob[jobId] ?? []
            guard !actuales.contains(where: { $0.caseInsensitiveCompare(limpia) == .orderedSame }) else { continue }
            actuales.append(limpia)
            etiquetasPorJob[jobId] = actuales
        }
        return true
    }

    mutating func quitarEtiqueta(_ etiqueta: String, de jobIds: [String]) {
        for jobId in jobIds {
            etiquetasPorJob[jobId]?.removeAll { $0.caseInsensitiveCompare(etiqueta) == .orderedSame }
            if etiquetasPorJob[jobId]?.isEmpty == true { etiquetasPorJob[jobId] = nil }
        }
    }

    /// Etiquetas distintas de toda la Galería, ordenadas para los chips.
    var todasLasEtiquetas: [String] {
        let grupos = Dictionary(grouping: etiquetasPorJob.values.joined()) {
            $0.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        return grupos.values.compactMap { grupo in
            grupo.sorted {
                let orden = $0.localizedCaseInsensitiveCompare($1)
                return orden == .orderedSame ? $0 < $1 : orden == .orderedAscending
            }.first
        }.sorted {
            let orden = $0.localizedCaseInsensitiveCompare($1)
            return orden == .orderedSame ? $0 < $1 : orden == .orderedAscending
        }
    }

    func jobIds(conEtiqueta etiqueta: String) -> Set<String> {
        Set(etiquetasPorJob.compactMap { jobId, valores in
            valores.contains { $0.caseInsensitiveCompare(etiqueta) == .orderedSame } ? jobId : nil
        })
    }

    func jobIds(delTablero id: String) -> Set<String> {
        Set(tableros.first { $0.id == id }?.jobIds ?? [])
    }

    func etiquetasDe(_ jobId: String) -> [String] { etiquetasPorJob[jobId] ?? [] }

    func tablerosQueContienen(_ jobId: String) -> [TableroGaleria] {
        tableros.filter { $0.jobIds.contains(jobId) }
    }

    /// Guarda una versión editada bajo la generación original.
    mutating func registrarVersion(_ version: VersionEditadaGaleria) {
        versionesPorJob[version.jobIdOriginal, default: []].append(version)
    }

    /// Quita del store una versión; el archivo lo borra `EditorRapidoImagen.eliminarVersion`.
    mutating func eliminarVersion(_ id: String, de jobIdOriginal: String) {
        versionesPorJob[jobIdOriginal]?.removeAll { $0.id == id }
        if versionesPorJob[jobIdOriginal]?.isEmpty == true { versionesPorJob[jobIdOriginal] = nil }
    }

    func versionesDe(_ jobId: String) -> [VersionEditadaGaleria] { versionesPorJob[jobId] ?? [] }

    static func normalizarNombre(_ texto: String) -> String? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return nil }
        return String(limpio.prefix(longitudMaximaNombre))
    }

    static func normalizarEtiqueta(_ texto: String) -> String? {
        var limpia = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        while limpia.first == "#" {
            limpia.removeFirst()
            limpia = limpia.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !limpia.isEmpty else { return nil }
        return String(limpia.prefix(longitudMaximaEtiqueta))
    }
}

/// Estado observable con persistencia local. `cargar()` se llama desde la vista, no en su init.
@MainActor
@Observable
final class AlmacenOrganizacionGaleria {
    /// Cada cambio del estado sube la revisión: basta con compararla para saber si cambió algo.
    private(set) var estado = OrganizacionGaleria() {
        didSet { revision &+= 1 }
    }
    private(set) var revision = 0
    private let almacenamiento: UserDefaults
    private let clave: String
    private var cargado = false

    init(almacenamiento: UserDefaults = RanuraPruebasBrida.dominioOrganizacion(),
         clave: String = "galeria.organizacion.v1") {
        self.almacenamiento = almacenamiento
        self.clave = clave
    }

    func cargar() {
        guard !cargado else { return }
        cargado = true
        guard let datos = almacenamiento.data(forKey: clave),
              let guardado = try? JSONDecoder().decode(OrganizacionGaleria.self, from: datos) else { return }
        estado = guardado
    }

    @discardableResult
    func crearTablero(nombre: String) -> String? {
        let id = estado.crearTablero(nombre: nombre)
        guardar()
        return id
    }

    func añadir(_ jobIds: [String], alTablero id: String) {
        estado.añadir(jobIds, alTablero: id)
        guardar()
    }

    func quitar(_ jobIds: [String], delTablero id: String) {
        estado.quitar(jobIds, delTablero: id)
        guardar()
    }

    func borrarTablero(_ id: String) {
        estado.borrarTablero(id)
        guardar()
    }

    @discardableResult
    func etiquetar(_ jobIds: [String], con etiqueta: String) -> Bool {
        guard estado.etiquetar(jobIds, con: etiqueta) else { return false }
        guardar()
        return true
    }

    func quitarEtiqueta(_ etiqueta: String, de jobIds: [String]) {
        estado.quitarEtiqueta(etiqueta, de: jobIds)
        guardar()
    }

    func registrarVersion(_ version: VersionEditadaGaleria) {
        estado.registrarVersion(version)
        guardar()
    }

    func eliminarVersion(_ id: String, de jobIdOriginal: String) {
        estado.eliminarVersion(id, de: jobIdOriginal)
        guardar()
    }

    private func guardar() {
        guard let datos = try? JSONEncoder().encode(estado) else { return }
        almacenamiento.set(datos, forKey: clave)
    }
}
