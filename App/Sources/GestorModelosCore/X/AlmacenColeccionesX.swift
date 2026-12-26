//
//  AlmacenColeccionesX.swift — almacén local y versionado de lo guardado desde X
//
//  Un único archivo JSON con versión, escrito de forma atómica y con permisos 0600 desde su
//  creación. Nunca sobrescribe lo que no entiende: un archivo ilegible o de otra versión falla con
//  su causa, y los bytes quedan intactos para recuperarlos.
//
//  Cada publicación aparece una sola vez en el almacén, como raíz o como respuesta. Capturar otra
//  vez un hilo ya guardado no duplica nada: añade solo sus respuestas nuevas.
//

import Foundation
import Darwin

/// El nombre de una colección. La de por omisión se guarda siempre igual y se enseña traducida; las Bridas
/// anteriores escribían su traducción, así que cualquiera de las tres es la misma.
public enum ColeccionX {
    public static let porOmision = "Guardados"
    public static let maximo = 60
    private static let traducciones = Set(["es", "en", "zh-Hans"].map {
        TextosZona02e.t("core.almacen-colecciones-x.guardados", locale: Locale(identifier: $0))
    })

    public static func esPorOmision(_ nombre: String) -> Bool { nombre == porOmision || traducciones.contains(nombre) }

    public static func titulo(_ nombre: String) -> String {
        esPorOmision(nombre) ? TextosZona02e.t("core.almacen-colecciones-x.guardados") : nombre
    }

    /// El nombre en una línea y sin espacios de más, o `nil` si queda vacío o no cabe.
    static func valida(_ nombre: String) -> String? {
        let limpio = TextoAjenoX.limpio(nombre)
        guard (1...maximo).contains(limpio.count) else { return nil }
        return esPorOmision(limpio) ? porOmision : limpio
    }
}

public actor AlmacenColeccionesX {
    public enum Resultado: Equatable, Sendable {
        case guardado(UUID)
        /// La raíz ya estaba guardada y la captura traía respuestas nuevas, que se añaden a ese elemento, o lo que
        /// le faltaba a lo guardado: entonces `nuevas` es 0.
        case actualizado(UUID, nuevas: Int)
        /// Todo lo capturado ya estaba guardado; no se duplica nada.
        case duplicado(UUID)
    }

    public enum Fallo: Error, Equatable, Sendable {
        case archivoIlegible
        case versionNoSoportada(Int)
        case elementoNoEncontrado
        case marcadorNoValido
        case coleccionNoValida
        /// Dos publicaciones que se están integrando de forma distinta quedarían unidas en un solo elemento.
        case marcadoresEnConflicto
        /// Otra instancia de Brida está escribiendo el archivo.
        case bloqueoNoDisponible
    }

    /// Sin marcadores se escribe la versión 1, que sigue leyendo la build anterior. Con marcadores, la 2:
    /// la build anterior la rechaza sin tocar el archivo. Con entidades en un marcador, la 3: una build
    /// anterior leería la ficha sin entidades y al reescribirlas las perdería, así que la rechaza.
    /// Con algo llegado del menú Compartir, la 4: una build anterior no conoce ese origen. Con el tema, el
    /// resumen o un LoRA, la 5.
    private static let versionBase = 1
    private static let versionConMarcadores = 2
    private static let versionConEntidades = 3
    private static let versionConHojaCompartir = 4
    private static let versionConAnalisis = 5
    private static let versionesLegibles: Set<Int> = [
        versionBase, versionConMarcadores, versionConEntidades, versionConHojaCompartir, versionConAnalisis,
    ]

    private struct Cabecera: Decodable {
        let version: Int
    }

    private struct Contenido: Codable {
        let version: Int
        let elementos: [ElementoX]
    }

    private nonisolated let ruta: RutaDeBrida
    public nonisolated var archivo: URL { ruta.wrappedValue }
    /// Lo último leído o escrito y cómo era entonces el archivo: mientras no cambie, no se vuelve a leer.
    private var elementos: [ElementoX]?
    private var huella: Huella?

    /// Punto de inyección de fallos entre la escritura del temporal y su publicación. En producción no hace nada.
    private let puntoEscritura: @Sendable () throws -> Void
    private let intentosDeBloqueo: Int

    public init(archivo: URL) {
        self.init(archivo: archivo, puntoEscritura: {})
    }

    init(archivo: URL, intentosDeBloqueo: Int = AlmacenColeccionesX.intentosDeBloqueo,
         puntoEscritura: @escaping @Sendable () throws -> Void) {
        self.intentosDeBloqueo = intentosDeBloqueo
        ruta = RutaDeBrida(archivo)
        self.puntoEscritura = puntoEscritura
    }

    public func todos() throws -> [ElementoX] { try cargado() }

    /// Guarda aparte el archivo si está dañado y devuelve dónde ha quedado. Solo al restaurar una copia o al hacerla: el
    /// resto de operaciones se niega y lo deja donde está. Uno de otra versión solo se aparta si se va a escribir encima
    /// (`deOtraVersion`); si no, o si el disco no deja leerlo, lanza.
    public func apartarSiNoSeEntiende(deOtraVersion: Bool) throws -> URL? {
        guard FileManager.default.fileExists(atPath: archivo.path) else { return nil }
        return try sincronizado {
            _ = try Data(contentsOf: archivo)
            do {
                _ = try cargado()
                return nil
            } catch let fallo as Fallo {
                if case .versionNoSoportada = fallo, !deOtraVersion { throw fallo }
                guard let copia = AlmacenBrida.apartarDanado(archivo) else { throw fallo }
                return copia
            }
        }
    }

    /// Guarda la captura sin repetir ninguna publicación. Si la raíz ya está guardada, sus
    /// respuestas nuevas se añaden a ese elemento; si no, se crea un elemento nuevo con las
    /// publicaciones que aún no existen.
    public func guardar(_ captura: CapturaX, en coleccion: String = ColeccionX.porOmision,
                        origen: OrigenCapturaX = .botonBrida, ahora: Date = .now) throws -> Resultado {
        try sincronizado { try guardarInterno(captura, en: coleccion, origen: origen, ahora: ahora) }
    }

    /// Guarda varias capturas en una sola lectura-modificación-escritura, sin repetir publicaciones.
    public func fusionarCapturas(_ capturas: [CapturaX], origen: OrigenCapturaX, ahora: Date = .now) throws {
        guard !capturas.isEmpty else { return }
        try sincronizado {
            for captura in capturas {
                try guardarInterno(captura, en: ColeccionX.porOmision, origen: origen, ahora: ahora)
            }
        }
    }

    /// Cuerpo de `guardar`: se llama siempre dentro de `sincronizado`.
    @discardableResult private func guardarInterno(_ captura: CapturaX, en coleccion: String,
                                origen: OrigenCapturaX, ahora: Date) throws -> Resultado {
        let actuales = try cargado()
        let entrantes = Self.sinRepetir([captura.raiz] + captura.respuestas)
        let idsEntrantes = Set(entrantes.map(\.identificador))
        // Todo elemento que comparta alguna publicación con la captura pasa a ser uno solo.
        let afectados = actuales.filter { !idsEntrantes.isDisjoint(with: $0.publicaciones.map(\.identificador)) }
        let guardadas = afectados.flatMap(\.publicaciones)
        let conocidas = Set(guardadas.map(\.identificador))
        let nuevas = entrantes.filter { !conocidas.contains($0.identificador) }

        guard let base = afectados.min(by: { $0.procedencia.capturadaEn < $1.procedencia.capturadaEn }) else {
            // Ninguna publicación estaba guardada: elemento nuevo, con la publicación capturada como raíz.
            let elemento = ElementoX(
                id: UUID(),
                clave: captura.raiz.urlCanonica,
                coleccion: coleccion,
                raiz: captura.raiz,
                respuestas: Array(entrantes.dropFirst()),
                procedencia: ProcedenciaX(
                    origen: origen,
                    capturadaEn: ahora,
                    paginaOrigen: captura.paginaOrigen,
                    versionSelectores: captura.versionSelectores
                )
            )
            let nuevaLista = actuales + [elemento]
            try escribir(nuevaLista)
            return .guardado(elemento.id)
        }

        let marcadores = afectados.compactMap(\.marcador)
        let unido = MarcadorBridaX.unido(marcadores)
        guard marcadores.isEmpty || unido != nil else { throw Fallo.marcadoresEnConflicto }

        // Fusión: la raíz es la publicación más antigua del conjunto (ID numérico), y el resto, en orden.
        let miembros = Self.sinRepetir(guardadas + entrantes)
            .sorted { Self.antesQue($0.identificador, $1.identificador) }
        let cambio = afectados.count > 1 || Set(guardadas) != Set(miembros)
        let fusionado = ElementoX(
            id: base.id,
            clave: miembros[0].urlCanonica,
            coleccion: afectados.map(\.coleccion).first { !ColeccionX.esPorOmision($0) } ?? base.coleccion,
            raiz: miembros[0],
            respuestas: Array(miembros.dropFirst()),
            procedencia: base.procedencia,
            marcador: cambio ? unido?.porAnalizar(ahora: ahora) : unido
        )
        let idsAfectados = Set(afectados.map(\.id))
        var resultado: [ElementoX] = []
        for elemento in actuales {
            if elemento.id == base.id {
                resultado.append(fusionado)
            } else if !idsAfectados.contains(elemento.id) {
                resultado.append(elemento)
            }
        }
        guard cambio else { return .duplicado(base.id) }
        try escribir(resultado)
        return .actualizado(base.id, nuevas: nuevas.count)
    }

    /// Conserva la primera aparición de cada publicación, con el autor que aporte otra si le falta.
    static func sinRepetir(_ publicaciones: [PublicacionX]) -> [PublicacionX] {
        var posiciones: [String: Int] = [:]
        var unicas: [PublicacionX] = []
        for publicacion in publicaciones {
            if let posicion = posiciones[publicacion.identificador] {
                unicas[posicion] = unicas[posicion].completada(con: publicacion)
            } else {
                posiciones[publicacion.identificador] = unicas.count
                unicas.append(publicacion)
            }
        }
        return unicas
    }

    /// Orden numérico de identificadores de publicación (sin ceros a la izquierda).
    private static func antesQue(_ a: String, _ b: String) -> Bool {
        (a.count, a) < (b.count, b)
    }

    public func eliminar(_ id: UUID) throws {
        try sincronizado {
            let restantes = try cargado().filter { $0.id != id }
            try escribir(restantes)
        }
    }

    /// Guarda o sustituye el marcador de un elemento de forma atómica. Un marcador mal formado o un
    /// elemento inexistente no tocan el archivo.
    public func marcar(_ id: UUID, _ marcador: MarcadorBridaX) throws {
        try sincronizado {
            guard marcador.esValido else { throw Fallo.marcadorNoValido }
            var nuevaLista = try cargado()
            guard let indice = nuevaLista.firstIndex(where: { $0.id == id }) else { throw Fallo.elementoNoEncontrado }
            nuevaLista[indice].marcador = marcador
            try escribir(nuevaLista)
        }
    }

    /// Guarda de una vez lo averiguado de varios elementos. Lo que cambió mientras se averiguaba no se toca: su
    /// análisis ya no habla de lo que hay. Devuelve los que se guardaron.
    @discardableResult
    public func guardarAnalisis(_ analizados: [ElementoX]) throws -> Set<UUID> {
        guard !analizados.isEmpty else { return [] }
        return try sincronizado {
            guard analizados.allSatisfy({ $0.marcador?.esValido == true }) else { throw Fallo.marcadorNoValido }
            var lista = try cargado()
            var guardados = Set<UUID>()
            for analizado in analizados {
                guard let indice = lista.firstIndex(where: { $0.id == analizado.id }),
                      lista[indice].publicaciones == analizado.publicaciones else { continue }
                lista[indice].marcador = analizado.marcador
                guardados.insert(analizado.id)
            }
            guard !guardados.isEmpty else { return [] }
            try escribir(lista)
            return guardados
        }
    }

    /// Cambia un elemento de colección. Un nombre que no vale o un elemento inexistente no tocan el archivo.
    public func mover(_ id: UUID, a coleccion: String) throws {
        try sincronizado {
            guard let nombre = ColeccionX.valida(coleccion) else { throw Fallo.coleccionNoValida }
            var lista = try cargado()
            guard let indice = lista.firstIndex(where: { $0.id == id }) else { throw Fallo.elementoNoEncontrado }
            lista[indice].coleccion = nombre
            try escribir(lista)
        }
    }

    /// Reemplaza el conjunto completo de publicaciones guardadas de forma atómica.
    public func reemplazarTodos(_ nuevaLista: [ElementoX]) throws {
        try sincronizado {
            guard nuevaLista.allSatisfy({ $0.marcador.map(\.esValido) ?? true }) else { throw Fallo.marcadorNoValido }
            try escribir(nuevaLista)
        }
    }

    /// Cada escritura publica un archivo nuevo, así que otra copia de Brida cambia el inodo o la fecha.
    private struct Huella: Equatable {
        let ruta: String
        let inodo: UInt64
        let tamano: Int64
        let segundos: Int
        let nanosegundos: Int

        init?(_ archivo: URL) {
            var datos = stat()
            guard stat(archivo.path, &datos) == 0 else { return nil }
            ruta = archivo.path
            inodo = UInt64(datos.st_ino)
            tamano = Int64(datos.st_size)
            segundos = datos.st_mtimespec.tv_sec
            nanosegundos = datos.st_mtimespec.tv_nsec
        }
    }

    private func cargado() throws -> [ElementoX] {
        let actual = Huella(archivo)
        if let elementos, actual == huella { return elementos }
        elementos = nil
        let leidos = try leerDisco()
        elementos = leidos
        huella = actual
        return leidos
    }

    /// La sección X, el respaldo y otra copia de Brida pueden escribir el mismo archivo. Una
    /// escritura dura milisegundos, así que se espera un poco antes de rendirse.
    private static let esperaEntreIntentosMicrosegundos: UInt32 = 50_000
    static let intentosDeBloqueo = 6

    private func bloquearEscritura() throws -> Int32 {
        let carpeta = archivo.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let ruta = carpeta.appendingPathComponent(".guardados.lock").path
        let descriptor = open(ruta, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        for intento in 0..<intentosDeBloqueo {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
            if intento < intentosDeBloqueo - 1 {
                usleep(Self.esperaEntreIntentosMicrosegundos)
            }
        }
        close(descriptor)
        throw Fallo.bloqueoNoDisponible
    }

    private func sincronizado<T>(_ accion: () throws -> T) throws -> T {
        let bloqueo = try bloquearEscritura()
        defer { desbloquear(bloqueo) }
        return try accion()
    }

    private func desbloquear(_ descriptor: Int32) {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    private func leerDisco() throws -> [ElementoX] {
        guard FileManager.default.fileExists(atPath: archivo.path) else { return [] }
        guard let datos = try? Data(contentsOf: archivo),
              let cabecera = try? JSONDecoder().decode(Cabecera.self, from: datos) else {
            throw Fallo.archivoIlegible
        }
        guard Self.versionesLegibles.contains(cabecera.version) else {
            throw Fallo.versionNoSoportada(cabecera.version)
        }
        let decodificador = JSONDecoder()
        decodificador.dateDecodingStrategy = .secondsSince1970
        guard let contenido = try? decodificador.decode(Contenido.self, from: datos) else {
            throw Fallo.archivoIlegible
        }
        // Un marcador que no cumple sus invariantes hace ilegible el archivo: no se cachea ni se reescribe.
        guard contenido.elementos.allSatisfy({ $0.marcador.map(\.esValido) ?? true }) else {
            throw Fallo.archivoIlegible
        }
        return contenido.elementos
    }

    /// El archivo nace con permisos 0600 y se publica con un cambio de nombre: nunca queda legible
    /// a medias ni con permisos más abiertos que los privados.
    private func escribir(_ lista: [ElementoX]) throws {
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .secondsSince1970
        codificador.outputFormatting = [.sortedKeys]
        let version: Int
        if lista.contains(where: { $0.marcador?.tieneAnalisis == true }) {
            version = Self.versionConAnalisis
        } else if lista.contains(where: { $0.procedencia.origen == .hojaCompartir }) {
            version = Self.versionConHojaCompartir
        } else if lista.contains(where: { $0.marcador?.entidades.isEmpty == false }) {
            version = Self.versionConEntidades
        } else if lista.contains(where: { $0.marcador != nil }) {
            version = Self.versionConMarcadores
        } else {
            version = Self.versionBase
        }
        let datos = try codificador.encode(Contenido(version: version, elementos: lista))
        try EscrituraAtomicaX.publicar(datos, en: archivo, antesDePublicar: puntoEscritura)
        elementos = lista
        huella = Huella(archivo)
    }
}
