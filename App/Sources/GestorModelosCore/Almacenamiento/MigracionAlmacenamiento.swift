//
//  MigracionAlmacenamiento.swift — plan previo y copia verificada por hash, reanudable
//
//  Mover el disco principal copia los datos a otro volumen sin borrar el origen.
//  Cada archivo: copia a un temporal junto a su destino, fsync, renombrado SIN reemplazar, y
//  relectura del destino comparada con el hash del origen. El diario de progreso
//  vive en el destino (no en el Mac), así que una interrupción se reanuda desde el
//  último archivo verificado. Borrar el origen es otra operación, con confirmación, y solo
//  elimina elemento a elemento lo que se copió y se comprobó (`borrarVerificados`).
//
//  Política explícita:
//    · El plan incluye archivos ocultos, carpetas (también vacías) y enlaces simbólicos (se copian
//      como enlaces, sin seguirlos). Lo que no se puede copiar (sockets, dispositivos…) figura en
//      `omitidos` y nunca se borra.
//    · Nada se lee ni se escribe siguiendo un enlace: cada componente de ruta bajo las raíces se
//      comprueba con `lstat` y los archivos se abren con `O_NOFOLLOW`.
//    · Un destino que ya existe y no es la copia verificada de este mismo cambio es una colisión:
//      se detiene, no se reemplaza.
//    · Lo que nombra por ruta absoluta una carpeta que se mueve (un enlace, el Python de un entorno) se escribe
//      en la copia con su ruta nueva (`Mudanza`), y se comprueba contra ese valor.
//

import CryptoKit
import Darwin
import Foundation

/// Un archivo a copiar, relativo a la raíz de origen.
public struct ArchivoMigracion: Codable, Equatable, Sendable {
    public let ruta: String
    public let bytes: Int64
    /// Última modificación, en nanosegundos: con el tamaño, dice si el origen cambió desde que se copió.
    public let modificado: Int64
    /// Hash de lo que quedó en el destino, cuando ya se ha copiado.
    public let copiado: String?

    public init(ruta: String, bytes: Int64, modificado: Int64 = 0, copiado: String? = nil) {
        self.ruta = ruta
        self.bytes = bytes
        self.modificado = modificado
        self.copiado = copiado
    }

    func con(copiado: String?) -> ArchivoMigracion {
        ArchivoMigracion(ruta: ruta, bytes: bytes, modificado: modificado, copiado: copiado)
    }

    func esElMismo(que otro: ArchivoMigracion?) -> Bool { bytes == otro?.bytes && modificado == otro?.modificado }
}

/// Un enlace simbólico del origen, que se recrea en el destino.
public struct EnlaceMigracion: Codable, Equatable, Sendable {
    public let ruta: String
    public let apunta: String
    /// Lo que dice en la copia, si apuntaba a algo que también se mueve.
    public let enLaCopia: String

    public init(ruta: String, apunta: String, enLaCopia: String? = nil) {
        self.ruta = ruta
        self.apunta = apunta
        self.enLaCopia = enLaCopia ?? apunta
    }
}

/// Plan previo que la persona revisa antes de empezar.
public struct PlanMigracion: Codable, Equatable, Sendable {
    public let archivos: [ArchivoMigracion]
    public let totalBytes: Int64
    public let espacioLibreDestino: Int64
    /// Enlaces simbólicos que se recrean (no se siguen).
    public let enlaces: [EnlaceMigracion]
    /// Carpetas, de las más cercanas a la raíz a las más profundas. Incluye las vacías.
    public let carpetas: [String]
    /// Elementos que no se pueden copiar. Se conservan en el origen: nunca se borran.
    public let omitidos: [String]
    /// Rutas que el plan dejó fuera a propósito (siguen en uso por otra configuración).
    public let excluidos: [String]
    /// Todo lo que se mueve en el mismo cambio, para rehacer lo que lo nombra por su ruta.
    public let mudanzas: [Mudanza]
    /// Lo que una copia anterior a medias ya dejó en el destino.
    public let bytesCopiados: Int64
    /// Velocidad supuesta para la estimación. Es una cifra prudente, no una medida.
    public static let velocidadSupuestaBytesPorSegundo: Int64 = 100_000_000

    public init(archivos: [ArchivoMigracion], totalBytes: Int64, espacioLibreDestino: Int64,
                enlaces: [EnlaceMigracion] = [], carpetas: [String] = [],
                omitidos: [String] = [], excluidos: [String] = [], mudanzas: [Mudanza] = [], bytesCopiados: Int64 = 0) {
        self.archivos = archivos
        self.totalBytes = totalBytes
        self.espacioLibreDestino = espacioLibreDestino
        self.enlaces = enlaces
        self.carpetas = carpetas
        self.omitidos = omitidos
        self.excluidos = excluidos
        self.mudanzas = mudanzas
        self.bytesCopiados = bytesCopiados
    }

    func con(archivos: [ArchivoMigracion], enlaces: [EnlaceMigracion]? = nil) -> PlanMigracion {
        PlanMigracion(archivos: archivos, totalBytes: archivos.reduce(0) { $0 + $1.bytes }, espacioLibreDestino: espacioLibreDestino,
                      enlaces: enlaces ?? self.enlaces, carpetas: carpetas, omitidos: omitidos, excluidos: excluidos,
                      mudanzas: mudanzas, bytesCopiados: bytesCopiados)
    }

    public var bytesPendientes: Int64 { max(0, totalBytes - bytesCopiados) }
    public var espacioSuficiente: Bool { espacioLibreDestino >= bytesPendientes }
    public var tiempoEstimadoSegundos: Double {
        Double(bytesPendientes) / Double(Self.velocidadSupuestaBytesPorSegundo)
    }
    /// Elementos que el plan copiará (archivos y enlaces).
    public var totalElementos: Int { archivos.count + enlaces.count }
}

/// Qué quedó tras borrar un origen: lo que no estaba verificado sigue ahí.
public struct ResultadoBorrado: Equatable, Sendable {
    public let borrados: Int
    /// Rutas relativas que siguen en el origen (omitidos, archivos nuevos desde el plan, excluidos).
    public let restantes: [String]
}

public enum MigracionAlmacenamiento {
    public enum Error: Swift.Error, Equatable {
        case origenNoLegible(String)
        case destinoNoMontado
        case verificacionFallida(String)
        case diarioIlegible
        /// Un componente de la ruta es un enlace simbólico (o cambió de tipo tras el plan).
        case enlaceEnRuta(String)
        /// El destino ya tiene algo distinto de lo que se iba a copiar.
        case colision(String)
        case copiaNoCoincide(String)
    }

    /// Diario de progreso: qué archivos están copiados y verificados.
    struct Progreso: Codable, Equatable {
        /// De dónde sale la copia: descartarla solo borra lo que sigue ahí.
        var origen: String?
        var completados: [String: Copiado] = [:]
        /// La carpeta llegó a estar en su sitio definitivo: puede tener descargas de la persona, no solo lo copiado.
        var estuvoEnSuSitio: Bool?
    }

    struct Copiado: Codable, Equatable {
        /// Hash de lo que quedó en el destino.
        let sha256: String
        /// Tamaño y fecha que tenía el origen al copiarlo.
        let bytes: Int64?
        let modificado: Int64?

        init(sha256: String, bytes: Int64?, modificado: Int64?) {
            self.sha256 = sha256
            self.bytes = bytes
            self.modificado = modificado
        }

        /// Los diarios de versiones anteriores guardan solo el hash.
        init(from decoder: any Decoder) throws {
            if let sha256 = try? decoder.singleValueContainer().decode(String.self) {
                self.init(sha256: sha256, bytes: nil, modificado: nil)
                return
            }
            let datos = try decoder.container(keyedBy: CodingKeys.self)
            self.init(sha256: try datos.decode(String.self, forKey: .sha256),
                      bytes: try datos.decodeIfPresent(Int64.self, forKey: .bytes),
                      modificado: try datos.decodeIfPresent(Int64.self, forKey: .modificado))
        }

        func esDe(_ archivo: ArchivoMigracion) -> Bool { bytes == archivo.bytes && modificado == archivo.modificado }
    }

    /// Nombre del diario dentro del destino.
    public static let nombreDiario = ".brida-progreso.json"

    // MARK: Plan

    /// Recorre el origen sin leer su contenido: solo tamaños. Hashes durante la copia.
    /// `excluir` son rutas relativas (o prefijos de carpeta) que no entran en el plan. `mudanzas`, todo lo que se
    /// mueve en el mismo cambio (por omisión, solo esta carpeta). `copiaPrevia` es la carpeta donde pudo quedar una
    /// copia a medias.
    public static func planificar(origen: URL, destino: URL, espacioLibreDestino: Int64, excluir: [String] = [],
                                  mudanzas: [Mudanza]? = nil, copiaPrevia: URL? = nil) throws -> PlanMigracion {
        guard tipo(de: origen) == .carpeta else { throw Error.origenNoLegible(origen.path) }
        var archivos: [ArchivoMigracion] = []
        var enlaces: [EnlaceMigracion] = []
        var carpetas: [String] = []
        var omitidos: [String] = []
        let excluidos = excluir.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        let mudanzas = mudanzas ?? [Mudanza(de: origen.path, a: destino.path, seQuedan: excluidos)]
        let rutas = Mudanzas(mudanzas)

        func recorrer(_ relativa: String) throws {
            let carpeta = relativa.isEmpty ? origen : origen.appendingPathComponent(relativa)
            let nombres: [String]
            do { nombres = try FileManager.default.contentsOfDirectory(atPath: carpeta.path).sorted() }
            catch { throw Error.origenNoLegible(carpeta.path) }
            for nombre in nombres {
                let ruta = relativa.isEmpty ? nombre : relativa + "/" + nombre
                if excluidos.contains(where: { ruta == $0 || ruta.hasPrefix($0 + "/") }) { continue }
                let url = origen.appendingPathComponent(ruta)
                if esNombreInterno(nombre, enRaiz: relativa.isEmpty) { omitidos.append(ruta); continue }
                guard let (clase, datos) = try leido(ruta, de: origen) else { continue }
                switch clase {
                case .archivo:
                    archivos.append(datos)
                case .enlace:
                    guard let apunta = apunta(url) else { throw Error.origenNoLegible(url.path) }
                    enlaces.append(EnlaceMigracion(ruta: ruta, apunta: apunta, enLaCopia: rutas.enlace(apunta, en: carpeta.path)))
                case .carpeta:
                    carpetas.append(ruta)
                    try recorrer(ruta)
                case .otro:
                    omitidos.append(ruta)
                }
            }
        }
        try recorrer("")
        guard tipo(de: origen) == .carpeta else { throw Error.origenNoLegible(origen.path) }
        archivos.sort { $0.ruta < $1.ruta }
        let previos = copiaPrevia.flatMap { try? cargarProgreso($0.appendingPathComponent(nombreDiario)) }?.completados ?? [:]
        return PlanMigracion(archivos: archivos,
                             totalBytes: archivos.reduce(0) { $0 + $1.bytes },
                             espacioLibreDestino: espacioLibreDestino,
                             enlaces: enlaces.sorted { $0.ruta < $1.ruta },
                             carpetas: carpetas, omitidos: omitidos.sorted(), excluidos: excluidos, mudanzas: mudanzas,
                             bytesCopiados: archivos.reduce(0) { $0 + (previos[$1.ruta]?.esDe($1) == true ? $1.bytes : 0) })
    }

    /// El diario y los temporales de esta migración no son datos de la persona: si el origen trae
    /// alguno (de una copia anterior interrumpida) se deja donde está.
    private static func esNombreInterno(_ nombre: String, enRaiz: Bool) -> Bool {
        if enRaiz && nombre == nombreDiario { return true }
        return esTemporalDeCopia(nombre)
    }

    private static func esTemporalDeCopia(_ nombre: String) -> Bool {
        guard nombre.hasPrefix("."), let separador = nombre.range(of: ".copia-", options: .backwards) else { return false }
        return UUID(uuidString: String(nombre[separador.upperBound...])) != nil
    }

    // MARK: Copia

    /// Ejecuta la copia. Si se interrumpe, se puede volver a llamar: retoma los archivos
    /// pendientes. `tras` se llama tras cada archivo verificado (las pruebas simulan cortes).
    /// `contencion` es la raíz del volumen validado: ningún componente entre ella y el destino puede ser un enlace.
    ///
    /// Con `provisional`, el destino es una carpeta que solo usa esta copia: el diario se conserva al terminar, lo que
    /// ya no esté en el plan se retira y lo que cambió en el origen se vuelve a copiar. Si es la copia a medias de otro
    /// origen, antes se descarta. `comprobados` son los archivos que esta misma copia acaba de verificar.
    public static func ejecutar(_ plan: PlanMigracion, origen: URL, destino: URL,
                                contencion: URL? = nil,
                                provisional: Bool = false,
                                comprobados: Set<String> = [],
                                comprobarDestino: @Sendable () throws -> Void = {},
                                tras: ((Int) throws -> Void)? = nil) throws {
        let gestor = FileManager.default
        try comprobarDestino()
        if provisional { try descartarSiEsDeOtroOrigen(destino, origen: origen) }
        if let contencion {
            try crearCarpetas(destino, bajo: contencion)
        } else {
            try gestor.createDirectory(at: destino, withIntermediateDirectories: true)
        }
        guard tipo(de: destino) == .carpeta else { throw Error.enlaceEnRuta(destino.path) }
        try limpiarCopiasTemporales(en: destino)
        let rutas = Mudanzas(plan.mudanzas)
        var diario = try DiarioCopia(en: destino, origen: origen)
        // El diario va por delante de lo copiado: sin él, una copia a medias pasaría por una biblioteca.
        try diario.guardar(comprobarDestino: comprobarDestino)
        defer { try? diario.guardar(comprobarDestino: comprobarDestino) }
        if provisional {
            if diario.progreso.estuvoEnSuSitio == true {
                try despejar(plan, en: destino, copiados: diario.progreso.completados)
            } else {
                retirarSobrantes(de: plan, en: destino, diario: &diario)
            }
        }

        for carpeta in plan.carpetas {
            try comprobarDestino()
            try crearCarpetas(destino.appendingPathComponent(carpeta), bajo: destino)
        }
        for (indice, archivo) in plan.archivos.enumerated() {
            if !comprobados.contains(archivo.ruta) {
                try copiar(archivo, origen: origen, destino: destino, provisional: provisional, rutas: rutas,
                           diario: &diario, comprobarDestino: comprobarDestino)
            }
            try tras?(indice + 1)
        }
        for enlace in plan.enlaces {
            try comprobarDestino()
            try exigirSinEnlaces(raiz: origen, relativa: enlace.ruta, incluirUltimo: false)
            try exigirSinEnlaces(raiz: destino, relativa: enlace.ruta, incluirUltimo: false)
            let destinoEnlace = destino.appendingPathComponent(enlace.ruta)
            try crearCarpetas(destinoEnlace.deletingLastPathComponent(), bajo: destino)
            if let ocupa = tipo(de: destinoEnlace) {
                if ocupa == .enlace, apunta(destinoEnlace) == enlace.enLaCopia { continue }
                // Un enlace no contiene datos: en la carpeta de esta copia se rehace con el valor que tiene ahora.
                guard provisional, ocupa == .enlace, unlink(destinoEnlace.path) == 0 else { throw Error.colision(enlace.ruta) }
            }
            guard symlink(enlace.enLaCopia, destinoEnlace.path) == 0 else { throw Error.verificacionFallida(enlace.ruta) }
        }
        if !provisional { diario.retirar() }
    }

    private static func copiar(_ archivo: ArchivoMigracion, origen: URL, destino: URL, provisional: Bool, rutas: Mudanzas,
                               diario: inout DiarioCopia, comprobarDestino: @Sendable () throws -> Void) throws {
        let origenArchivo = origen.appendingPathComponent(archivo.ruta)
        let destinoArchivo = destino.appendingPathComponent(archivo.ruta)
        try exigirSinEnlaces(raiz: origen, relativa: archivo.ruta)
        try exigirSinEnlaces(raiz: destino, relativa: archivo.ruta, incluirUltimo: false)
        let previo = diario.progreso.completados[archivo.ruta]
        let existente = tipo(de: destinoArchivo)
        let hashExistente = existente == .archivo ? try? sha256(de: destinoArchivo) : nil
        // Ya copiado y verificado en una pasada anterior, y el origen sigue igual.
        if let previo, previo.esDe(archivo), previo.sha256 == hashExistente { return }
        let adaptado = try contenidoAdaptado(origenArchivo, rutas: rutas)
        let esperado = try adaptado.map(sha256(de:)) ?? sha256(de: origenArchivo)
        try comprobarDestino()
        try crearCarpetas(destinoArchivo.deletingLastPathComponent(), bajo: destino)
        if hashExistente != esperado {
            // Algo ocupa el destino. Solo se acepta si ya es exactamente esta copia (corte entre el renombrado y el
            // diario) o si es un archivo que esta misma migración dejó y luego cambió en un lado o en el otro.
            // Cualquier otra cosa es una colisión: no se reemplaza.
            let esDeLaCopia = diario.progreso.estuvoEnSuSitio == true
                ? previo != nil && previo?.sha256 == hashExistente : provisional || previo != nil
            guard existente == nil || (existente == .archivo && esDeLaCopia) else {
                throw Error.colision(archivo.ruta)
            }
            let temporal = temporalDeCopia(de: destinoArchivo)
            try copiarConSincronizacion(origenArchivo, a: temporal, contenido: adaptado, comprobarDestino: comprobarDestino)
            try comprobarDestino()
            if existente != nil {
                guard rename(temporal.path, destinoArchivo.path) == 0 else {
                    try? FileManager.default.removeItem(at: temporal)
                    throw Error.verificacionFallida(archivo.ruta)
                }
            } else if !renombrarSinReemplazar(temporal, a: destinoArchivo) {
                try? FileManager.default.removeItem(at: temporal)
                throw Error.colision(archivo.ruta)
            }
            // Verificación por hash sobre lo que quedó en el destino, no sobre la copia en memoria.
            guard try sha256(de: destinoArchivo) == esperado else {
                unlink(destinoArchivo.path)
                throw Error.verificacionFallida(archivo.ruta)
            }
        }
        diario.progreso.completados[archivo.ruta] = Copiado(sha256: esperado, bytes: archivo.bytes, modificado: archivo.modificado)
        try diario.guardarSiToca(comprobarDestino: comprobarDestino)
    }

    /// Lo que hay en la copia y ya no está en el origen (o cambió de tipo, o es un enlace con otro valor). Una carpeta
    /// vacía de más también se retira: el backend la tomaría por un modelo.
    private static func retirarSobrantes(de plan: PlanMigracion, en destino: URL, diario: inout DiarioCopia) {
        let archivos = Set(plan.archivos.map(\.ruta)), carpetas = Set(plan.carpetas)
        let enlaces = Dictionary(plan.enlaces.map { ($0.ruta, $0.enLaCopia) }, uniquingKeysWith: { primero, _ in primero })
        func recorrer(_ relativa: String) {
            let carpeta = relativa.isEmpty ? destino : destino.appendingPathComponent(relativa)
            for nombre in (try? FileManager.default.contentsOfDirectory(atPath: carpeta.path)) ?? [] {
                let ruta = relativa.isEmpty ? nombre : relativa + "/" + nombre
                if ruta == nombreDiario { continue }
                let url = destino.appendingPathComponent(ruta)
                switch tipo(de: url) {
                case .carpeta:
                    recorrer(ruta)
                    if !carpetas.contains(ruta) { rmdir(url.path) }
                case .enlace:
                    if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != enlaces[ruta] { unlink(url.path) }
                case .archivo:
                    if !archivos.contains(ruta) { unlink(url.path) }
                case .otro, nil: continue
                }
            }
        }
        recorrer("")
        diario.progreso.completados = diario.progreso.completados.filter { archivos.contains($0.key) }
    }

    /// En una copia que estuvo a la vista puede haber descargas de la persona: no se retira lo que sobra, solo lo que
    /// ocupa un sitio con otra forma (donde el origen tiene ahora una carpeta había un enlace, o al revés). Un enlace no
    /// contiene datos; de lo demás, solo se quita lo que dejó esta copia.
    private static func despejar(_ plan: PlanMigracion, en destino: URL, copiados: [String: Copiado]) throws {
        func esDeLaCopia(_ ruta: String) throws -> Bool {
            let url = destino.appendingPathComponent(ruta)
            switch tipo(de: url) {
            case .enlace, nil: return true
            case .archivo: return try sha256(de: url) == copiados[ruta]?.sha256
            case .carpeta: return try FileManager.default.contentsOfDirectory(atPath: url.path).allSatisfy { try esDeLaCopia(ruta + "/" + $0) }
            case .otro: return false
            }
        }
        // De arriba abajo: al llegar a un archivo, las carpetas que lo contienen ya son carpetas y no enlaces.
        let esperado = plan.carpetas.map { ($0, TipoNodo.carpeta) } + plan.archivos.map { ($0.ruta, .archivo) }
            + plan.enlaces.map { ($0.ruta, .enlace) }
        for (ruta, clase) in esperado {
            let url = destino.appendingPathComponent(ruta)
            guard let hay = tipo(de: url), hay != clase else { continue }
            guard try esDeLaCopia(ruta) else { throw Error.colision(ruta) }
            try FileManager.default.removeItem(at: url)
        }
    }

    /// La copia a medias de otro origen no se mezcla con esta: se descarta, y si algo suyo ya no está en ningún otro
    /// sitio (o su disco no está conectado), no se toca y la carpeta cuenta como ocupada.
    private static func descartarSiEsDeOtroOrigen(_ copia: URL, origen: URL) throws {
        guard let otro = try cargarProgreso(copia.appendingPathComponent(nombreDiario)).origen, otro != origen.path else { return }
        guard descartar(copia, origen: origen) else { throw Error.colision(copia.lastPathComponent) }
    }

    /// Anota que la carpeta deja su sitio definitivo para volver a ser provisional.
    static func anotarQueEstuvoEnSuSitio(_ copia: URL) throws {
        let diario = copia.appendingPathComponent(nombreDiario)
        var progreso = try cargarProgreso(diario)
        progreso.estuvoEnSuSitio = true
        try JSONEncoder().encode(progreso).write(to: diario, options: .atomic)
    }

    /// Descarta una copia a medias: borra solo aquello cuyo original sigue en su sitio.
    /// Devuelve `false` si queda algo que ya no está en ningún otro sitio.
    @discardableResult
    static func descartar(_ copia: URL, origen: URL) -> Bool {
        guard tipo(de: copia) == .carpeta else { return true }
        let diario = copia.appendingPathComponent(nombreDiario)
        guard let progreso = try? cargarProgreso(diario) else { return false }
        try? limpiarCopiasTemporales(en: copia)
        let raiz = progreso.origen.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? origen
        guard tipo(de: raiz) == .carpeta else { return false }
        func recorrer(_ relativa: String) {
            let carpeta = relativa.isEmpty ? copia : copia.appendingPathComponent(relativa)
            for nombre in (try? FileManager.default.contentsOfDirectory(atPath: carpeta.path)) ?? [] {
                let ruta = relativa.isEmpty ? nombre : relativa + "/" + nombre
                let url = copia.appendingPathComponent(ruta), original = raiz.appendingPathComponent(ruta)
                switch tipo(de: url) {
                case .carpeta:
                    recorrer(ruta)
                    rmdir(url.path)
                case .enlace: if tipo(de: original) == .enlace { unlink(url.path) }
                case .archivo:
                    // Uno que no llegó al diario (corte tras el renombrado) se compara entero.
                    guard tipo(de: original) == .archivo else { continue }
                    let anotado = progreso.completados[ruta]?.sha256
                    if anotado == nil || progreso.estuvoEnSuSitio == true {
                        guard let actual = try? sha256(de: url), actual == anotado || actual == (try? sha256(de: original))
                        else { continue }
                    }
                    unlink(url.path)
                case .otro, nil: continue
                }
            }
        }
        recorrer("")
        let quedan = (try? FileManager.default.contentsOfDirectory(atPath: copia.path)) ?? []
        guard quedan.allSatisfy({ $0 == nombreDiario }) else { return false }
        unlink(diario.path)
        return rmdir(copia.path) == 0
    }

    /// Variante asíncrona para la interfaz. La copia se ejecuta fuera del hilo
    /// principal y entrega cada archivo verificado sin sondeos periódicos.
    public static func ejecutarAsync(
        _ plan: PlanMigracion,
        origen: URL,
        destino: URL,
        contencion: URL? = nil,
        provisional: Bool = false,
        comprobados: Set<String> = [],
        comprobarDestino: @Sendable @escaping () throws -> Void = {},
        tras: @MainActor @Sendable @escaping (Int) -> Void
    ) async throws {
        let (eventos, continuacion) = AsyncStream<Int>.makeStream()
        let copia = Task.detached {
            defer { continuacion.finish() }
            try ejecutar(plan, origen: origen, destino: destino, contencion: contencion, provisional: provisional,
                         comprobados: comprobados, comprobarDestino: comprobarDestino) { continuacion.yield($0) }
        }
        for await completados in eventos { await tras(completados) }
        // Si se cancela a quien espera, los avisos terminan antes que la copia: solo está hecha cuando acaba ella.
        try await copia.value
    }

    // MARK: Lo que llegó después

    /// Lleva a la copia, que ya está en uso, lo que apareció o cambió en el origen después de `plan`: lo que Brida o un
    /// motor escribían mientras se cambiaba de disco. Devuelve el plan con lo llevado, que ya se puede borrar.
    ///
    /// La copia manda: solo se reemplaza un archivo que sigue tal como se copió, y no vuelve nada que se haya borrado en
    /// ella. Lo que cambió en los dos lados, o no se pudo llevar, se queda en el origen. Tampoco se deduce que algo se
    /// borró porque falte en el origen. No usa el diario: haría pasar una biblioteca en uso por una copia a medias.
    static func llevarLoPosterior(a plan: PlanMigracion, origen: URL, destino: URL,
                                  comprobar: () throws -> Void) throws -> PlanMigracion {
        try comprobar()
        guard tipo(de: origen) != nil else { return plan }
        let ahora = try planificar(origen: origen, destino: destino, espacioLibreDestino: plan.espacioLibreDestino,
                                   excluir: plan.excluidos, mudanzas: plan.mudanzas)
        let rutas = Mudanzas(plan.mudanzas)
        let conocidas = Set(plan.carpetas)
        for carpeta in ahora.carpetas where !conocidas.contains(carpeta) {
            try comprobar()
            try? crearCarpetas(destino.appendingPathComponent(carpeta), bajo: destino)
        }
        var archivos = Dictionary(plan.archivos.map { ($0.ruta, $0) }, uniquingKeysWith: { primero, _ in primero })
        for archivo in ahora.archivos where !archivo.esElMismo(que: archivos[archivo.ruta]) {
            try comprobar()
            guard let hash = try? llevar(archivo, previo: archivos[archivo.ruta], origen: origen, destino: destino, rutas: rutas)
            else { continue }
            archivos[archivo.ruta] = archivo.con(copiado: hash)
        }
        var enlaces = Dictionary(plan.enlaces.map { ($0.ruta, $0) }, uniquingKeysWith: { primero, _ in primero })
        for enlace in ahora.enlaces where enlace != enlaces[enlace.ruta] {
            try comprobar()
            if (try? llevar(enlace, previo: enlaces[enlace.ruta], destino: destino)) == true { enlaces[enlace.ruta] = enlace }
        }
        return ahora.con(archivos: archivos.values.sorted { $0.ruta < $1.ruta }, enlaces: enlaces.values.sorted { $0.ruta < $1.ruta })
    }

    /// Devuelve el hash de lo que hay en la copia si ya es lo del origen; `nil` si no le toca.
    private static func llevar(_ archivo: ArchivoMigracion, previo: ArchivoMigracion?, origen: URL, destino: URL,
                               rutas: Mudanzas) throws -> String? {
        let original = origen.appendingPathComponent(archivo.ruta), copia = destino.appendingPathComponent(archivo.ruta)
        try exigirSinEnlaces(raiz: origen, relativa: archivo.ruta)
        try exigirSinEnlaces(raiz: destino, relativa: archivo.ruta, incluirUltimo: false)
        let adaptado = try contenidoAdaptado(original, rutas: rutas)
        let esperado = try adaptado.map(sha256(de:)) ?? sha256(de: original)
        let hay = tipo(de: copia)
        switch hay {
        case nil: guard previo == nil else { return nil }
        case .archivo:
            let actual = try sha256(de: copia)
            if actual == esperado { return esperado }
            guard let copiado = previo?.copiado, copiado == actual else { return nil }
        default: return nil
        }
        try crearCarpetas(copia.deletingLastPathComponent(), bajo: destino)
        let temporal = temporalDeCopia(de: copia)
        defer { unlink(temporal.path) }
        try copiarConSincronizacion(original, a: temporal, contenido: adaptado, comprobarDestino: {})
        // Quien escribe en el origen puede seguir haciéndolo: lo que no quede entero se lleva en otra pasada.
        guard try sha256(de: temporal) == esperado else { return nil }
        let puesto = hay == nil ? renombrarSinReemplazar(temporal, a: copia) : rename(temporal.path, copia.path) == 0
        return puesto ? esperado : nil
    }

    private static func llevar(_ enlace: EnlaceMigracion, previo: EnlaceMigracion?, destino: URL) throws -> Bool {
        let copia = destino.appendingPathComponent(enlace.ruta)
        try exigirSinEnlaces(raiz: destino, relativa: enlace.ruta, incluirUltimo: false)
        if let hay = tipo(de: copia) {
            guard hay == .enlace else { return false }
            if apunta(copia) == enlace.enLaCopia { return true }
            guard let previo, apunta(copia) == previo.enLaCopia, unlink(copia.path) == 0 else { return false }
        } else if previo != nil {
            return false
        }
        try crearCarpetas(copia.deletingLastPathComponent(), bajo: destino)
        return symlink(enlace.enLaCopia, copia.path) == 0
    }

    private static func temporalDeCopia(de url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).copia-\(UUID().uuidString)")
    }

    // MARK: Borrado verificado

    /// Lo que se puede borrar de un origen: comprobado en el destino, elemento a elemento.
    struct Borrable {
        var archivos: [String] = []
        var enlaces: [String] = []
    }

    /// Borra del origen SOLO lo que el plan copió y se comprueba otra vez: cada archivo por hash, cada enlace
    /// por su destino. Las carpetas se quitan de abajo arriba y solo si quedan vacías. Todo lo demás (omitidos,
    /// lo que apareció después del plan, lo excluido) se conserva y se devuelve en `restantes`.
    public static func borrarVerificados(_ plan: PlanMigracion, origen: URL, destino: URL) throws -> ResultadoBorrado {
        try borrar(verificarCopia(plan, origen: origen, destino: destino), de: plan, origen: origen)
    }

    /// Ventana TOCTOU residual, aceptada a propósito: el hash se comprueba una vez para todo el plan y después
    /// se borra elemento a elemento sin volver a comprobarlo. Entre la verificación y el `unlink` otro proceso
    /// podría cambiar el archivo. Lo que se borra ya está copiado y verificado en el destino, el origen es el
    /// disco anterior (Brida ya usa el nuevo) y `exigirSinEnlaces` se vuelve a comprobar en cada elemento: no se
    /// sigue ningún enlace ni se borra nada fuera del plan.
    static func borrar(_ borrable: Borrable, de plan: PlanMigracion, origen: URL) throws -> ResultadoBorrado {
        var borrados = 0
        for (rutas, clase) in [(borrable.archivos, TipoNodo.archivo), (borrable.enlaces, .enlace)] {
            for ruta in rutas {
                let url = origen.appendingPathComponent(ruta)
                try exigirSinEnlaces(raiz: origen, relativa: ruta, incluirUltimo: false)
                if tipo(de: url) == clase, unlink(url.path) == 0 { borrados += 1 }
            }
        }
        for carpeta in plan.carpetas.reversed() {
            let url = origen.appendingPathComponent(carpeta)
            if tipo(de: url) == .carpeta { rmdir(url.path) }   // falla si no está vacía: se conserva
        }
        rmdir(origen.path)
        return ResultadoBorrado(borrados: borrados, restantes: restantes(en: origen))
    }

    /// Comprueba que cada archivo del plan sigue idéntico en el destino (hash) y cada enlace dice lo que debe, y
    /// devuelve lo que aún queda en el origen. Lo que ya no está allí y sí en el destino se borró en un intento
    /// anterior. No escribe nada.
    ///
    /// Con `enUso`, Brida ya trabaja en el destino: lo que ha cambiado allí desde la copia no es un fallo, y su
    /// original se conserva.
    @discardableResult
    static func verificarCopia(_ plan: PlanMigracion, origen: URL, destino: URL, enUso: Bool = false) throws -> Borrable {
        let rutas = Mudanzas(plan.mudanzas)
        var borrable = Borrable()
        for archivo in plan.archivos {
            try exigirSinEnlaces(raiz: origen, relativa: archivo.ruta)
            try exigirSinEnlaces(raiz: destino, relativa: archivo.ruta)
            let original = origen.appendingPathComponent(archivo.ruta), copia = destino.appendingPathComponent(archivo.ruta)
            let hayCopia = tipo(de: copia) == .archivo
            if tipo(de: original) == nil {
                guard hayCopia || enUso else { throw Error.copiaNoCoincide(archivo.ruta) }
            } else if hayCopia, try contenidoAdaptado(original, rutas: rutas).map(sha256(de:)) ?? sha256(de: original) == sha256(de: copia) {
                borrable.archivos.append(archivo.ruta)
            } else if !enUso {
                throw Error.copiaNoCoincide(archivo.ruta)
            }
        }
        for enlace in plan.enlaces {
            let original = apunta(origen.appendingPathComponent(enlace.ruta)), copia = apunta(destino.appendingPathComponent(enlace.ruta))
            guard copia == enlace.enLaCopia || enUso else { throw Error.copiaNoCoincide(enlace.ruta) }
            if original == enlace.apunta, copia != nil { borrable.enlaces.append(enlace.ruta) }
        }
        return borrable
    }

    /// Enlaces de `carpeta` que llevan a una carpeta que se mueve: al borrar el origen quedarían rotos.
    static func enlacesAlOrigen(en carpeta: URL, mudanzas: [Mudanza]) -> [String] {
        let rutas = Mudanzas(mudanzas)
        var hallados: [String] = []
        func recorrer(_ actual: URL) {
            for nombre in ((try? FileManager.default.contentsOfDirectory(atPath: actual.path)) ?? []).sorted() {
                let url = actual.appendingPathComponent(nombre)
                switch tipo(de: url) {
                case .carpeta: recorrer(url)
                case .enlace:
                    guard let destino = apunta(url) else { continue }
                    if rutas.nueva(destino.hasPrefix("/") ? destino : actual.path + "/" + destino) != nil { hallados.append(url.path) }
                default: continue
                }
            }
        }
        recorrer(carpeta)
        return hallados
    }

    static func apunta(_ url: URL) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) }

    /// Lo que sigue en el origen, con rutas relativas (acotado: una lista larga no aporta).
    private static func restantes(en origen: URL, limite: Int = 50) -> [String] {
        guard tipo(de: origen) == .carpeta else { return [] }
        var lista: [String] = []
        func recorrer(_ relativa: String) {
            let carpeta = relativa.isEmpty ? origen : origen.appendingPathComponent(relativa)
            for nombre in ((try? FileManager.default.contentsOfDirectory(atPath: carpeta.path)) ?? []).sorted() {
                if lista.count >= limite { return }
                let ruta = relativa.isEmpty ? nombre : relativa + "/" + nombre
                lista.append(ruta)
                if tipo(de: origen.appendingPathComponent(ruta)) == .carpeta { recorrer(ruta) }
            }
        }
        recorrer("")
        return lista
    }

    // MARK: Primitivas sin seguir enlaces

    enum TipoNodo: Equatable { case archivo, carpeta, enlace, otro }

    /// Tipo de la entrada SIN seguir enlaces (`lstat`). `nil` si no existe.
    static func tipo(de url: URL) -> TipoNodo? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? tipo(info) : nil
    }

    private static func tipo(_ info: stat) -> TipoNodo {
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .archivo
        case S_IFDIR: return .carpeta
        case S_IFLNK: return .enlace
        default: return .otro
        }
    }

    /// Lo que hay en `ruta` del origen. `nil`: se acaba de borrar. Si no se puede leer, o el disco ya no está, falla: un
    /// plan al que le faltan archivos daría por completa una copia que no lo es.
    private static func leido(_ ruta: String, de origen: URL) throws -> (TipoNodo, ArchivoMigracion)? {
        let url = origen.appendingPathComponent(ruta)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            guard errno == ENOENT, tipo(de: origen) == .carpeta else { throw Error.origenNoLegible(url.path) }
            return nil
        }
        return (tipo(info), ArchivoMigracion(
            ruta: ruta, bytes: Int64(info.st_size),
            modificado: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)))
    }

    /// Lo que se escribe en la copia cuando no es lo mismo que en el origen: el `pyvenv.cfg` de un entorno que se mueve
    /// junto a su Python, y la receta de una generación, que nombra por su ruta la imagen que hizo (sin cambiarla, la
    /// galería la da por ajena). `nil`: se copia tal cual.
    private static func contenidoAdaptado(_ origen: URL, rutas: Mudanzas) throws -> Data? {
        let nombre = origen.lastPathComponent
        guard nombre == "pyvenv.cfg" || nombre == "receta.json", tipo(de: origen) == .archivo else { return nil }
        let datos: Data
        do { datos = try Data(contentsOf: origen) } catch { throw Error.origenNoLegible(origen.path) }
        guard let texto = String(data: datos, encoding: .utf8) else { return nil }
        let adaptado = nombre == "pyvenv.cfg" ? rutas.entornoPython(texto) : rutas.json(texto, carpetaPersonal: NSHomeDirectory())
        return adaptado.map { Data($0.utf8) }
    }

    /// Ningún componente de `relativa` bajo `raiz` puede ser un enlace simbólico. Con `incluirUltimo: false`
    /// el último puede serlo (se comprueba su tipo por separado).
    static func exigirSinEnlaces(raiz: URL, relativa: String, incluirUltimo: Bool = true) throws {
        let partes = relativa.split(separator: "/").map(String.init)
        var actual = raiz
        for (indice, parte) in partes.enumerated() {
            actual = actual.appendingPathComponent(parte)
            let esUltimo = indice == partes.count - 1
            if esUltimo && !incluirUltimo { return }
            if tipo(de: actual) == .enlace { throw Error.enlaceEnRuta(relativa) }
        }
    }

    /// Crea `carpeta` paso a paso; cada tramo que ya existe debe ser una carpeta real, no un enlace.
    /// `bajo` es la raíz validada: los tramos por encima de ella no se tocan.
    static func crearCarpetas(_ carpeta: URL, bajo raiz: URL?) throws {
        let objetivo = carpeta.standardizedFileURL.path
        let base = raiz?.standardizedFileURL.path ?? "/"
        var actual = URL(fileURLWithPath: base, isDirectory: true)
        guard objetivo == base || objetivo.hasPrefix(base == "/" ? "/" : base + "/") else {
            throw Error.enlaceEnRuta(carpeta.path)
        }
        let resto = objetivo == base ? [] : objetivo.dropFirst(base == "/" ? 1 : base.count + 1).split(separator: "/")
        for parte in resto {
            actual = actual.appendingPathComponent(String(parte), isDirectory: true)
            switch tipo(de: actual) {
            case .carpeta: continue
            case nil:
                guard mkdir(actual.path, 0o755) == 0 || errno == EEXIST else {
                    throw Error.verificacionFallida(actual.lastPathComponent)
                }
                guard tipo(de: actual) == .carpeta else { throw Error.enlaceEnRuta(actual.path) }
            default:
                throw Error.enlaceEnRuta(actual.path)
            }
        }
    }

    private static func renombrarSinReemplazar(_ origen: URL, a destino: URL) -> Bool {
        renamex_np(origen.path, destino.path, UInt32(RENAME_EXCL)) == 0
    }

    /// Hash SHA-256 en flujo, sin cargar el archivo entero en memoria. No sigue un enlace final.
    public static func sha256(de url: URL) throws -> String {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Error.origenNoLegible(url.path) }
        let lector = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var hash = SHA256()
        while let bloque = try lector.read(upToCount: 1_048_576), !bloque.isEmpty {
            hash.update(data: bloque)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256(de datos: Data) -> String {
        SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
    }

    private static func copiarConSincronizacion(_ origen: URL, a destino: URL, contenido: Data?,
                                                comprobarDestino: @Sendable () throws -> Void) throws {
        let descriptorOrigen = open(origen.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptorOrigen >= 0 else { throw Error.origenNoLegible(origen.path) }
        let lector = FileHandle(fileDescriptor: descriptorOrigen, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptorOrigen, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw Error.origenNoLegible(origen.path)
        }
        // O_EXCL + O_NOFOLLOW: nunca se escribe a través de un enlace ni sobre algo que ya exista.
        let descriptorDestino = open(destino.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptorDestino >= 0 else { throw Error.verificacionFallida(destino.lastPathComponent) }
        let escritor = FileHandle(fileDescriptor: descriptorDestino, closeOnDealloc: true)
        do {
            if let contenido {
                try escritor.write(contentsOf: contenido)
            } else {
                while let bloque = try lector.read(upToCount: 1_048_576), !bloque.isEmpty {
                    try comprobarDestino()
                    try escritor.write(contentsOf: bloque)
                }
            }
            try escritor.synchronize()
            // Conserva los permisos (los binarios siguen siendo ejecutables).
            _ = fchmod(descriptorDestino, info.st_mode & 0o7777)
        } catch {
            unlink(destino.path)
            throw error
        }
    }

    static func cargarProgreso(_ url: URL) throws -> Progreso {
        guard tipo(de: url) != nil else { return Progreso() }
        guard let datos = try? Data(contentsOf: url),
              let progreso = try? JSONDecoder().decode(Progreso.self, from: datos)
        else { throw Error.diarioIlegible }
        return progreso
    }

    /// Una terminación del proceso mientras copia puede dejar el temporal parcial.
    /// Solo elimina archivos regulares con el patrón que genera esta migración.
    private static func limpiarCopiasTemporales(en destino: URL) throws {
        func recorrer(_ carpeta: URL) throws {
            for nombre in (try? FileManager.default.contentsOfDirectory(atPath: carpeta.path)) ?? [] {
                let url = carpeta.appendingPathComponent(nombre)
                switch tipo(de: url) {
                case .carpeta: try recorrer(url)
                case .archivo where esTemporalDeCopia(nombre): try FileManager.default.removeItem(at: url)
                default: continue
                }
            }
        }
        try recorrer(destino)
    }

    /// El diario mientras dura una copia. Se escribe como mucho una vez por segundo: con decenas de miles de archivos,
    /// reescribirlo en cada uno costaría más que copiarlos. Lo que falte al cortarse se reconoce por su hash.
    private struct DiarioCopia {
        var progreso: Progreso
        private let url: URL
        private var guardado = Date.distantPast
        private var retirado = false

        init(en destino: URL, origen: URL) throws {
            url = destino.appendingPathComponent(nombreDiario)
            progreso = try cargarProgreso(url)
            progreso.origen = origen.path
        }

        mutating func guardarSiToca(comprobarDestino: @Sendable () throws -> Void) throws {
            if Date().timeIntervalSince(guardado) >= 1 { try guardar(comprobarDestino: comprobarDestino) }
        }

        mutating func guardar(comprobarDestino: @Sendable () throws -> Void) throws {
            guard !retirado else { return }
            try comprobarDestino()
            let datos = try JSONEncoder().encode(progreso)
            let temporal = temporalDeCopia(de: url)
            try datos.write(to: temporal)
            guard rename(temporal.path, url.path) == 0 else { throw Error.verificacionFallida(url.lastPathComponent) }
            guardado = Date()
        }

        mutating func retirar() {
            unlink(url.path)
            retirado = true
        }
    }
}
