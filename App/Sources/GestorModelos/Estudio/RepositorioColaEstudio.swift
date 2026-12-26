//
//  RepositorioColaEstudio.swift — persistencia atómica de la cola del Estudio
//
//  Un único JSON versionado bajo `AlmacenBrida.base()/estudio/cola-generaciones.json`. Directorio 0700 y
//  archivo 0600; escritura por archivo temporal en el mismo directorio y `rename`, de modo que un lector
//  ve el JSON anterior o el nuevo completo, nunca un prefijo. Lo ilegible (JSON truncado, versión futura,
//  demasiado grande, enlace simbólico, campos inválidos) se aparta a una copia `.danado` única que jamás
//  se borra ni se reemplaza; la cola se abre vacía y suspendida con un aviso. Sin `UserDefaults`, sin
//  rutas personales fijas y sin registrar textos del usuario.
//

import Darwin
import Foundation
import GestorModelosCore

nonisolated enum MotivoDanoCola: String, Sendable, Equatable {
    case jsonInvalido, versionFutura, demasiadoGrande, enlaceSimbolico, noEsArchivoRegular, camposInvalidos
}

nonisolated enum AvisoCargaCola: Equatable, Sendable {
    /// El archivo se apartó a `copia` (o no se pudo apartar: `copia == nil`) y la cola se abrió vacía.
    case danado(motivo: MotivoDanoCola, copia: URL?)
    /// El directorio no es seguro (enlace simbólico o no es directorio): no se lee ni se escribe.
    case directorioInseguro
    /// Solo se apartaron entradas que superan los límites (`elementos` de la cola y `borradores`); el resto
    /// de la cola se abrió, suspendida. `copia` conserva el archivo original (`nil` si no se pudo copiar:
    /// entonces `guardar` se niega a sobrescribirlo).
    case entradasAisladas(elementos: Int, borradores: Int, copia: URL?)
}

nonisolated struct ResultadoCargaCola: Equatable, Sendable {
    var cola: ColaEstudio
    var aviso: AvisoCargaCola?
    /// Con aviso nunca se despacha nada: la cola nueva queda suspendida.
    var puedeDespachar: Bool { aviso == nil && !cola.colaSuspendida }
}

nonisolated enum ErrorRepositorioCola: Error, Equatable, Sendable, LocalizedError {
    case directorioInseguro
    case archivoNoSeguro
    case demasiadoGrande
    case escrituraFallida
    case reemplazoFallido
    /// El archivo actual no se puede leer entero y no se logró guardar una copia suya: no se sobrescribe.
    case copiaDanadaNoPreservada

    var errorDescription: String? {
        switch self {
        case .directorioInseguro: TextosZona02a.t("zona02a.estudiorepositoriocolaestudioswi.001")
        case .archivoNoSeguro: TextosZona02a.t("zona02a.estudiorepositoriocolaestudioswi.002")
        case .demasiadoGrande: TextosZona02a.t("zona02a.estudiorepositoriocolaestudioswi.003")
        case .escrituraFallida: TextosZona02a.t("zona02a.estudiorepositoriocolaestudioswi.004")
        case .reemplazoFallido: TextosZona02a.t("zona02a.estudiorepositoriocolaestudioswi.005")
        case .copiaDanadaNoPreservada: TextosZona02a.t("zona02a.estudiorepositoriocolaestudioswi.006")
        }
    }
}

/// Solo la versión, para decidir antes de decodificar el documento completo.
private nonisolated struct CabeceraCola: Decodable { let version: Int? }

nonisolated protocol RepositorioColaEstudioProtocolo: Sendable {
    /// Nunca falla ni cae: ante cualquier problema devuelve una cola vacía y suspendida con su aviso.
    func cargar() -> ResultadoCargaCola
    /// Si lanza, la cola no está persistida: quien llama no debe despachar ni presentarla como guardada.
    func guardar(_ cola: ColaEstudio) throws
}

nonisolated struct RepositorioColaEstudio: RepositorioColaEstudioProtocolo {
    static let nombreArchivo = "cola-generaciones.json"
    static let limiteBytesPorDefecto = 4 * 1024 * 1024

    @RutaDeBrida var directorio: URL
    let limiteBytes: Int
    /// Mueve el temporal al destino. Inyectable para simular fallos del reemplazo en pruebas.
    let reemplazar: @Sendable (_ temporal: URL, _ destino: URL) throws -> Void
    /// Conserva el archivo dañado: mueve (`mover`) o copia `origen` en `destino`. Inyectable para simular fallos.
    let preservar: @Sendable (_ origen: URL, _ destino: URL, _ mover: Bool) throws -> Void
    let ahora: @Sendable () -> Date

    init(
        directorio: URL = RepositorioColaEstudio.directorioPorDefecto(),
        limiteBytes: Int = RepositorioColaEstudio.limiteBytesPorDefecto,
        reemplazar: @escaping @Sendable (URL, URL) throws -> Void = RepositorioColaEstudio.reemplazarConRename,
        preservar: @escaping @Sendable (URL, URL, Bool) throws -> Void = RepositorioColaEstudio.preservarEnDisco,
        ahora: @escaping @Sendable () -> Date = { Date() }
    ) {
        _directorio = RutaDeBrida(directorio.standardizedFileURL)
        self.limiteBytes = limiteBytes
        self.reemplazar = reemplazar
        self.preservar = preservar
        self.ahora = ahora
    }

    static func directorioPorDefecto() -> URL {
        AlmacenBrida.base().appendingPathComponent("estudio", isDirectory: true).standardizedFileURL
    }

    var archivo: URL { directorio.appendingPathComponent(Self.nombreArchivo, isDirectory: false) }

    /// `rename(2)`: atómico dentro del mismo volumen; reemplaza el destino sin seguir enlaces.
    static let reemplazarConRename: @Sendable (URL, URL) throws -> Void = { temporal, destino in
        guard rename(temporal.path, destino.path) == 0 else { throw ErrorRepositorioCola.reemplazoFallido }
    }

    static let preservarEnDisco: @Sendable (URL, URL, Bool) throws -> Void = { origen, destino, mover in
        if mover { try FileManager.default.moveItem(at: origen, to: destino) } else { try FileManager.default.copyItem(at: origen, to: destino) }
    }

    // MARK: Cargar

    func cargar() -> ResultadoCargaCola {
        let vacia = ColaEstudio.vacia(suspendida: true)
        switch tipo(de: directorio) {
        case nil: return ResultadoCargaCola(cola: ColaEstudio.vacia(), aviso: nil)
        case .typeDirectory: break
        default: return ResultadoCargaCola(cola: vacia, aviso: .directorioInseguro)
        }
        guard let tipoArchivo = tipo(de: archivo) else { return ResultadoCargaCola(cola: ColaEstudio.vacia(), aviso: nil) }
        switch tipoArchivo {
        case .typeSymbolicLink: return apartar(motivo: .enlaceSimbolico)
        case .typeRegular: break
        default: return apartar(motivo: .noEsArchivoRegular)
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: archivo.path))?[.size] as? NSNumber
        guard let tamano = bytes?.intValue else { return apartar(motivo: .jsonInvalido) }
        guard tamano <= limiteBytes else { return apartar(motivo: .demasiadoGrande) }
        guard tamano > 0, let datos = try? Data(contentsOf: archivo, options: [.uncached]), datos.count <= limiteBytes else {
            return apartar(motivo: .jsonInvalido)
        }
        let registro = RegistroAisladosCola()
        let decodificador = Self.decodificador(registro: registro)
        guard let cabecera = try? decodificador.decode(CabeceraCola.self, from: datos) else { return apartar(motivo: .jsonInvalido) }
        if let version = cabecera.version, version > ColaEstudio.versionActual { return apartar(motivo: .versionFutura) }
        do {
            var cola = try decodificador.decode(ColaEstudio.self, from: datos)
            cola.alReabrir()
            guard registro.total > 0 else { return ResultadoCargaCola(cola: cola, aviso: nil) }
            // Se aísla solo lo inválido; el original se copia (no se mueve) para no perder esas entradas
            // cuando el próximo guardado reemplace el archivo.
            cola.suspender()
            let copia = try? preservarArchivo(fecha: ahora(), mover: false)
            return ResultadoCargaCola(
                cola: cola, aviso: .entradasAisladas(elementos: registro.elementos, borradores: registro.borradores, copia: copia))
        } catch {
            return apartar(motivo: .camposInvalidos)
        }
    }

    private func apartar(motivo: MotivoDanoCola) -> ResultadoCargaCola {
        let copia = try? apartarArchivoDanado(fecha: ahora())
        return ResultadoCargaCola(cola: ColaEstudio.vacia(suspendida: true), aviso: .danado(motivo: motivo, copia: copia))
    }

    // MARK: Guardar

    func guardar(_ cola: ColaEstudio) throws {
        // Los mismos límites que al leer, antes de tocar nada: lo guardado siempre se puede reabrir.
        try cola.validarDocumento()
        let datos = try Self.codificador().encode(cola)
        guard datos.count <= limiteBytes else { throw ErrorRepositorioCola.demasiadoGrande }
        try prepararDirectorio()
        // No se reemplaza nada que no sea un archivo normal (ni un enlace, que apuntaría fuera).
        switch tipo(de: archivo) {
        case nil: break
        case .typeRegular: try conservarSiNoSeLeeEntero()
        default: throw ErrorRepositorioCola.archivoNoSeguro
        }
        let temporal = directorio.appendingPathComponent(".\(Self.nombreArchivo).\(UUID().uuidString).tmp", isDirectory: false)
        do {
            try escribirTemporal(datos, en: temporal)
            try reemplazar(temporal, archivo)
        } catch {
            unlink(temporal.path)
            throw error
        }
    }

    /// Crea el archivo temporal con 0600 desde el primer instante (O_EXCL, sin seguir enlaces) y lo sincroniza.
    private func escribirTemporal(_ datos: Data, en url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw ErrorRepositorioCola.escrituraFallida }
        var correcto = false
        defer {
            close(descriptor)
            if !correcto { unlink(url.path) }
        }
        try datos.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var escrito = 0
            while escrito < buffer.count {
                let n = write(descriptor, buffer.baseAddress!.advanced(by: escrito), buffer.count - escrito)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ErrorRepositorioCola.escrituraFallida
                }
                escrito += n
            }
        }
        guard fsync(descriptor) == 0 else { throw ErrorRepositorioCola.escrituraFallida }
        correcto = true
    }

    private func prepararDirectorio() throws {
        let fm = FileManager.default
        switch tipo(de: directorio) {
        case nil:
            try fm.createDirectory(at: directorio, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        case .typeDirectory: break
        default: throw ErrorRepositorioCola.directorioInseguro
        }
        // Falla cerrado: la cola guarda medios y trazas de la persona; si el
        // directorio no se puede dejar en 0700, no se escribe en él.
        do {
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directorio.path)
        } catch {
            throw ErrorRepositorioCola.directorioInseguro
        }
    }

    // MARK: Apartar lo dañado

    /// Si el archivo actual no se lee entero (dañado, versión futura, demasiado grande o con entradas
    /// aisladas), lo conserva antes de que `guardar` lo reemplace; si no puede conservarlo, `guardar` falla
    /// y el original queda intacto. Una copia idéntica ya existente basta.
    private func conservarSiNoSeLeeEntero() throws {
        let tamano = ((try? FileManager.default.attributesOfItem(atPath: archivo.path))?[.size] as? NSNumber)?.intValue
        var aislados = false
        if let tamano, tamano > 0, tamano <= limiteBytes, let datos = try? Data(contentsOf: archivo, options: [.uncached]) {
            let registro = RegistroAisladosCola()
            if (try? Self.decodificador(registro: registro).decode(ColaEstudio.self, from: datos)) != nil, registro.total == 0 { return }
            aislados = registro.total > 0
            if copiaIdenticaExiste(datos) { return }
        }
        do { _ = try preservarArchivo(fecha: ahora(), mover: !aislados) } catch { throw ErrorRepositorioCola.copiaDanadaNoPreservada }
    }

    private func copiaIdenticaExiste(_ datos: Data) -> Bool {
        let nombres = (try? FileManager.default.contentsOfDirectory(atPath: directorio.path)) ?? []
        return nombres.contains { nombre in
            guard nombre.hasPrefix("cola-generaciones.danado-") else { return false }
            let url = directorio.appendingPathComponent(nombre)
            guard tipo(de: url) == .typeRegular,
                  ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue == datos.count else { return false }
            return (try? Data(contentsOf: url, options: [.uncached])) == datos
        }
    }

    /// Mueve el archivo actual a `cola-generaciones.danado-<fecha>[-n].json` (0600 si es un archivo normal)
    /// sin sobrescribir nunca una copia previa. Devuelve `nil` si no hay archivo.
    @discardableResult
    func apartarArchivoDanado(fecha: Date) throws -> URL? {
        try preservarArchivo(fecha: fecha, mover: true)
    }

    /// Como `apartarArchivoDanado`, pero con `mover == false` deja el original donde está (copia).
    @discardableResult
    func preservarArchivo(fecha: Date, mover: Bool) throws -> URL? {
        guard tipo(de: archivo) != nil else { return nil }
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.timeZone = TimeZone(secondsFromGMT: 0)
        formato.dateFormat = "yyyyMMdd-HHmmss"
        let base = "cola-generaciones.danado-\(formato.string(from: fecha))"
        for n in 0..<1000 {
            let nombre = n == 0 ? "\(base).json" : "\(base)-\(n).json"
            let destino = directorio.appendingPathComponent(nombre, isDirectory: false)
            guard tipo(de: destino) == nil else { continue }
            // No sobrescribe: se comprobó que el destino no existe.
            try preservar(archivo, destino, mover)
            if tipo(de: destino) == .typeRegular {
                PermisosBrida.restringir(destino, a: 0o600, motivo: "copia del archivo dañado de la cola del Estudio")
            }
            return destino
        }
        throw ErrorRepositorioCola.reemplazoFallido
    }

    // MARK: Utilidades

    /// Tipo sin seguir enlaces simbólicos; `nil` si no existe.
    private func tipo(de url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    static func codificador() -> JSONEncoder {
        let c = JSONEncoder()
        c.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        c.dateEncodingStrategy = .iso8601
        return c
    }

    /// Con `registro`, la lectura aparta solo las entradas que superan los límites y las cuenta.
    static func decodificador(registro: RegistroAisladosCola? = nil) -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        if let registro { d.userInfo[ColaEstudio.claveRegistroAislados] = registro }
        return d
    }
}
