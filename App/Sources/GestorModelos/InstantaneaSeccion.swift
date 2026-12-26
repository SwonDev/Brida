//
//  InstantaneaSeccion.swift — instantánea de una sola sección con lista blanca
//
//  Mismo contrato que `InstantaneaLayout`: formato y versión, tope de bytes,
//  descarte de lo inválido. Las escrituras pasan por `EscritorInstantanea`:
//  nunca hay `Task.detached` suelto que pueda invertir el orden.
//
//  La galería guarda solo los campos que pinta la rejilla: nunca carpetas,
//  miniaturas, salidas, recetas, textos ni datos de papelera.
//

import Foundation
import GestorModelosCore

nonisolated struct InstantaneaSeccion<Valor: Codable & Sendable>: Codable, Sendable {
    let formato: Int
    let versionContrato: Int
    var guardada: Date
    var valor: Valor
}

nonisolated struct AlmacenInstantaneaSeccion<Valor: Codable & Sendable>: Sendable {
    static var formatoActual: Int { 1 }
    static var limiteBytesPorOmision: Int { 2 * 1024 * 1024 }

    let url: URL
    /// Nombre con el que la guardó una versión anterior: se lee mientras no haya otra con el vigente.
    let nombreAnterior: String?
    let limiteBytes: Int
    let activa: Bool
    let escritor: EscritorInstantanea

    init(
        url: URL,
        nombreAnterior: String? = nil,
        limiteBytes: Int = Self.limiteBytesPorOmision,
        activa: Bool = true,
        escritor: EscritorInstantanea? = nil
    ) {
        self.url = url
        self.nombreAnterior = nombreAnterior
        self.limiteBytes = limiteBytes
        self.activa = activa
        self.escritor = escritor ?? EscritorInstantanea(
            directorio: url.deletingLastPathComponent())
    }

    /// Usa la misma raíz segura que el layout (la biblioteca o el almacén de la
    /// ranura) y comparte su escritor. Antes la Galería caía en Application
    /// Support y quedaba fuera de la caché del resto de la app.
    static func porOmision(seccion: String) -> AlmacenInstantaneaSeccion<Valor> {
        let layout = InstantaneaLayoutAlmacen.porOmision()
        return AlmacenInstantaneaSeccion(
            url: layout.url.deletingLastPathComponent()
                .appendingPathComponent("\(seccion)-v1.json"),
            activa: layout.activa,
            escritor: layout.escritor)
    }

    /// Devuelve `(valor, fecha)` si el sobre es válido.
    func leer() -> (Valor, Date)? {
        guard activa else { return nil }
        let directorio = url.deletingLastPathComponent()
        let datos = AlmacenInstantaneasSQLite.leer(
            url.lastPathComponent, en: directorio, limite: limiteBytes
        ) ?? (try? Data(contentsOf: url))
            ?? nombreAnterior.flatMap { AlmacenInstantaneasSQLite.leer($0, en: directorio, limite: limiteBytes) }
        guard let datos, datos.count <= limiteBytes else { return nil }
        let decodificador = JSONDecoder()
        decodificador.dateDecodingStrategy = .iso8601
        guard let sobre = try? decodificador.decode(InstantaneaSeccion<Valor>.self, from: datos),
              sobre.formato == Self.formatoActual,
              sobre.versionContrato == VersionContrato().valor
        else { return nil }
        return (sobre.valor, sobre.guardada)
    }

    func escribir(_ valor: Valor, ahora: Date, generacion: Int) async throws {
        guard activa else { return }
        let sobre = InstantaneaSeccion(
            formato: Self.formatoActual, versionContrato: VersionContrato().valor,
            guardada: ahora, valor: valor)
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .iso8601
        codificador.outputFormatting = [.sortedKeys]
        guard let datos = try? codificador.encode(sobre), datos.count <= limiteBytes else { return }
        try await escritor.escribir(
            datos, en: url.lastPathComponent, generacion: generacion, fecha: ahora)
    }

    func descartar(generacion: Int) async throws {
        guard activa else { return }
        try await escritor.borrarTodo(generacion: generacion)
    }
}

/// Galería: solo lo que pinta la rejilla al abrir, con los filtros por omisión.
nonisolated struct InstantaneaGaleria: Codable, Equatable, Sendable {
    var elementos: [Fila]
    var total: Int

    nonisolated struct Fila: Codable, Equatable, Sendable {
        let jobId: String
        let tipo: String
        let modo: String?
        let motorId: String?
        let motorVersion: String?
        let estado: String?
        let aplazado: Bool?
        let fecha: String?
        let creada: String?
        let terminada: String?
        let bytes: Int?
        let duracionS: Double?
        let benchmark: Bool?
        /// Identificador del modelo, para que la tarjeta diga su nombre desde el primer momento. Si es una ruta de este
        /// Mac no se guarda.
        var modelo: String?

        init(_ elemento: ElementoGaleria) {
            jobId = elemento.jobId
            tipo = elemento.tipo
            modo = elemento.modo
            motorId = elemento.motorId
            motorVersion = elemento.motorVersion
            estado = elemento.estado
            aplazado = elemento.aplazado
            fecha = elemento.fecha
            creada = elemento.creada
            terminada = elemento.terminada
            bytes = elemento.bytes
            duracionS = elemento.duracionS
            benchmark = elemento.benchmark
            modelo = elemento.modelo?.id.flatMap { $0.hasPrefix("/") || $0.hasPrefix("~") || $0.hasPrefix("file:") ? nil : $0 }
        }

        func elemento() -> ElementoGaleria {
            ElementoGaleria(
                jobId: jobId, tipo: tipo, modo: modo, motorId: motorId, motorVersion: motorVersion,
                estado: estado, aplazado: aplazado, fecha: fecha, creada: creada, terminada: terminada,
                bytes: bytes, modelo: modelo.map { ModeloGeneracion(id: $0) }, duracionS: duracionS, benchmark: benchmark)
        }
    }
}
