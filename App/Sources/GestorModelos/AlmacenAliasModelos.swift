//
//  AlmacenAliasModelos.swift — persistencia local de los alias de modelo
//
//  Un único archivo `aliasModelos.json` versionado dentro de los datos de Brida
//  (`AlmacenBrida.base()`, que respeta la ranura de pruebas). La carpeta se crea
//  solo al guardar; la lectura nunca escribe. Un fallo de escritura se devuelve a
//  quien llama y no cambia el estado en memoria: el alias que se ve es el que
//  quedó guardado. Sin `UserDefaults`. El Asistente cambia el mismo archivo: cada cambio
//  parte de lo que hay en el disco (`ArchivoCompartido`).
//

import Foundation
import GestorModelosCore
import Observation

enum ErrorGuardarAlias: LocalizedError, Equatable {
    case versionPosterior
    case escritura
    /// El Asistente ha cambiado el alias mientras la persona escribía el suyo.
    case cambiadoPorFuera

    var errorDescription: String? {
        switch self {
        case .versionPosterior:
            return TextosZona02a.t("zona02a.almacenaliasmodelosswift.001")
        case .escritura:
            return TextosZona02a.t("zona02a.almacenaliasmodelosswift.002")
        case .cambiadoPorFuera:
            return TextosZona02e.t("edicion-compartida.aviso-uno")
        }
    }
}

@MainActor
@Observable
final class AlmacenAliasModelos {
    typealias GuardarDatos = @MainActor (Data, URL) throws -> Void

    /// Instancia de la app: lee y escribe en los datos de esta ranura o de la persona.
    static let compartido = AlmacenAliasModelos()

    private(set) var estado: EstadoAliasModelos
    @ObservationIgnored @RutaDeBrida private var archivo: URL
    @ObservationIgnored private let guardarDatos: GuardarDatos
    @ObservationIgnored private let compartido: ArchivoCompartido
    /// El archivo existe y no se entiende: se aparta antes de escribir otro en su sitio.
    private(set) var ilegible = false
    /// Se recuerda hasta decirlo, aunque el guardado que la apartó falle.
    @ObservationIgnored private var copiaSinAnunciar: URL?

    /// Dice dónde ha quedado un archivo que no se entendía.
    @ObservationIgnored private let anunciar: @MainActor (String) -> Void

    init(directorio: URL? = nil,
         anunciar: @escaping @MainActor (String) -> Void = { PilaDeshacer.compartida.mostrarAviso($0) },
         guardarDatos: @escaping GuardarDatos = { datos, destino in
             try FileManager.default.createDirectory(
                 at: destino.deletingLastPathComponent(), withIntermediateDirectories: true)
             try datos.write(to: destino, options: .atomic)
         }) {
        let archivo = (directorio ?? AlmacenBrida.base()).appendingPathComponent("aliasModelos.json", isDirectory: false)
        let ruta = RutaDeBrida(archivo)
        _archivo = ruta
        self.guardarDatos = guardarDatos
        self.anunciar = anunciar
        self.compartido = ArchivoCompartido { ruta.wrappedValue }
        self.estado = EstadoAliasModelos()
        recargar()
    }

    /// Lee lo guardado. Un archivo que no se entiende no borra lo que ya se veía.
    func recargar() {
        do {
            estado = try compartido.leer {
                guard FileManager.default.fileExists(atPath: archivo.path) else { return EstadoAliasModelos() }
                let datos = try Data(contentsOf: archivo)
                guard EstadoAliasModelos.seEntiende(datos) else { throw CocoaError(.fileReadCorruptFile) }
                return EstadoAliasModelos.decodificar(datos)
            }
            ilegible = false
        } catch { ilegible = true }
    }

    func alias(de id: String) -> String? { estado.alias[id] }

    /// Nombre de inventario de un modelo con su alias aplicado (si lo tiene).
    func nombreInventario(_ modelo: ModeloSnapshot) -> NombreVisible {
        PresentacionEvento.nombreInventario(modelo.nombre).conAlias(alias(de: modelo.idBackend))
    }

    /// Aplica el alias de `id` a un nombre ya calculado por quien llama.
    func aplicar(_ visible: NombreVisible, a id: String) -> NombreVisible {
        visible.conAlias(alias(de: id))
    }

    /// Alias si lo hay; si no, el nombre que ya mostraba Brida.
    func nombre(de id: String, porDefecto: String) -> String { estado.alias[id] ?? porDefecto }

    /// Fija o quita (texto vacío) el alias. Devuelve el alias guardado o `nil` si se quitó.
    /// - Parameter otrosNombres: id → nombre con el que Brida muestra a los demás modelos
    ///   (con su alias aplicado), para no repetir un nombre.
    @discardableResult
    func fijar(_ texto: String, para id: String, otrosNombres: [String: String]) throws -> String? {
        try compartido.editar(releer: recargar) {
            guard !estado.esDeVersionPosterior else { throw ErrorGuardarAlias.versionPosterior }
            let nuevo = try ValidacionAliasModelo.validar(texto, paraId: id, otrosNombres: otrosNombres)
            var siguiente = estado
            siguiente.alias[id] = nuevo
            if siguiente == estado { return nuevo }
            try guardar(siguiente)
            return nuevo
        }
    }

    /// Lo que se escribe en la ficha, que decía `alAbrir`. Si el alias ya no es ese ni el que se guarda, no se pisa.
    func guardarEdicion(_ texto: String, para id: String, alAbrir: String, otrosNombres: [String: String]) throws {
        try compartido.editar(releer: recargar) {
            let ahora = alias(de: id) ?? ""
            guard ahora == alAbrir || ahora == ValidacionAliasModelo.normalizar(texto) else {
                throw ErrorGuardarAlias.cambiadoPorFuera
            }
            try fijar(texto, para: id, otrosNombres: otrosNombres)
        }
    }

    func quitar(_ id: String) throws {
        _ = try fijar("", para: id, otrosNombres: [:])
    }

    private func guardar(_ siguiente: EstadoAliasModelos) throws {
        if ilegible {
            guard let copia = AlmacenBrida.apartarDanado(archivo) else { throw ErrorGuardarAlias.escritura }
            copiaSinAnunciar = copia
            ilegible = false
        }
        do {
            try guardarDatos(try siguiente.codificado(), archivo)
        } catch {
            throw ErrorGuardarAlias.escritura
        }
        estado = siguiente
        if let copia = copiaSinAnunciar { anunciar(ArchivoApartado.aviso(copia)) }
        copiaSinAnunciar = nil
    }
}
