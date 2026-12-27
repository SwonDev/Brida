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
    public static func valida(_ nombre: String) -> String? {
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
    /// resumen o un LoRA, la 5. Con algo traído de los marcadores de X o de un enlace copiado, o con el tema Rust, la 6, por lo mismo que la 4.
    /// Con notas, citas, lo que un repositorio dice de sí mismo o algo quitado que no debe volver, la 7.
    private static let versionBase = 1
    private static let versionConMarcadores = 2
    private static let versionConEntidades = 3
    private static let versionConHojaCompartir = 4
    private static let versionConAnalisis = 5
    private static let versionConMarcadorDeX = 6
    private static let versionConNotas = 7
    private static let versionesLegibles = Set(versionBase...versionConNotas)

    private struct Cabecera: Decodable {
        let version: Int
    }

    private struct Contenido: Codable {
        let version: Int
        let elementos: [ElementoX]
        /// Identificadores de publicaciones que la persona quitó: al volver a traer sus marcadores no regresan.
        var descartados: [String]?
    }

    private nonisolated let ruta: RutaDeBrida
    public nonisolated var archivo: URL { ruta.wrappedValue }
    /// Lo último leído o escrito y cómo era entonces el archivo: mientras no cambie, no se vuelve a leer.
    private var elementos: [ElementoX]?
    private var descartados: Set<String> = []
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
    /// publicaciones que aún no existen. Lo que se había quitado vuelve: se ha pedido a propósito.
    public func guardar(_ captura: CapturaX, en coleccion: String = ColeccionX.porOmision,
                        origen: OrigenCapturaX = .botonBrida, ahora: Date = .now) throws -> Resultado {
        try sincronizado {
            var libro = Libro(try cargado())
            let resultado = try libro.unir(captura, en: coleccion, origen: origen, ahora: ahora)
            try publicar(libro, sinDescartar: [captura])
            return resultado
        }
    }

    /// Añade a una publicación guardada lo que faltaba. Si entretanto se ha quitado, no vuelve: devuelve `nil`.
    public func completar(_ captura: CapturaX, ahora: Date = .now) throws -> Resultado? {
        try sincronizado {
            var libro = Libro(try cargado())
            guard let guardado = libro.elemento(captura.raiz.identificador) else { return nil }
            let resultado = try libro.unir(captura, en: guardado.coleccion, origen: guardado.procedencia.origen, ahora: ahora)
            try publicar(libro, sinDescartar: [])
            return resultado
        }
    }

    /// Tras recorrer todos los marcadores, apunta cuáles de los que se trajeron ya no están en X. X no enseña los más
    /// antiguos si hay muchos: lo anterior a lo último que se vio se queda como estaba. Devuelve cuántas faltan.
    @discardableResult
    public func contrastar(con vistos: Set<String>) throws -> Int {
        guard !vistos.isEmpty else { return 0 }
        return try sincronizado {
            var lista = try cargado()
            let esta = lista.map { $0.publicaciones.contains { vistos.contains($0.identificador) } }
            let suyas = zip(lista, esta).filter { $0.0.procedencia.origen == .marcadorX && $0.1 }.map(\.0.procedencia.capturadaEn)
            guard let desde = suyas.min() else { return 0 }
            var cambiado = false
            for indice in lista.indices where lista[indice].procedencia.origen == .marcadorX {
                let falta: Bool? = esta[indice] ? nil : lista[indice].procedencia.capturadaEn >= desde ? true : lista[indice].fueraDeX
                if lista[indice].fueraDeX != falta { (lista[indice].fueraDeX, cambiado) = (falta, true) }
            }
            if cambiado { try escribir(lista, descartados: descartados) }
            return lista.count { $0.fueraDeX == true }
        }
    }

    /// Guarda varias capturas en una sola lectura-modificación-escritura, sin repetir publicaciones.
    public func fusionarCapturas(_ capturas: [CapturaX], origen: OrigenCapturaX, ahora: Date = .now) throws {
        guard !capturas.isEmpty else { return }
        try sincronizado {
            var libro = Libro(try cargado())
            for captura in capturas { try libro.unir(captura, en: ColeccionX.porOmision, origen: origen, ahora: ahora) }
            try publicar(libro, sinDescartar: capturas)
        }
    }

    /// Lo que ha pasado con cada publicación de un lote.
    public struct ResultadoLote: Equatable, Sendable {
        public var nuevas = 0
        /// Ya estaban; alguna puede haberse completado.
        public var conocidas = 0
        /// La persona las quitó y no vuelven.
        public var quitadas = 0
        /// Unirlas mezclaría dos publicaciones que se están integrando: se quedan como estaban.
        public var enConflicto = 0
        /// La fecha que le toca a lo que venga detrás en la página de X, para que conserve su orden.
        public var siguiente: Date
    }

    /// Guarda las publicaciones de un lote en una sola escritura y dice cuántas eran nuevas. Una en conflicto no frena a
    /// las demás. X da primero lo último que se guardó, así que cada una lleva una fecha algo anterior a la de delante.
    /// `trasLoConocido`: se está rellenando el hueco de una vez que se cortó, y lo nuevo va detrás de lo que ya se trajo.
    public func guardarLote(_ capturas: [CapturaX], origen: OrigenCapturaX, ahora: Date = .now,
                            trasLoConocido: Bool = false) throws -> ResultadoLote {
        var resultado = ResultadoLote(siguiente: ahora)
        guard !capturas.isEmpty else { return resultado }
        return try sincronizado {
            var libro = Libro(try cargado())
            for captura in capturas {
                if origen == .marcadorX, descartados.contains(captura.raiz.identificador) {
                    resultado.quitadas += 1
                    continue
                }
                do {
                    let hecho = try libro.unir(captura, en: ColeccionX.porOmision, origen: origen, ahora: resultado.siguiente)
                    if origen == .marcadorX { libro.vuelveAEstar(captura.raiz.identificador) }
                    if case .guardado = hecho {
                        resultado.nuevas += 1
                    } else {
                        resultado.conocidas += 1
                        if trasLoConocido, let previa = libro.elemento(captura.raiz.identificador)?.procedencia, previa.origen == .marcadorX {
                            resultado.siguiente = min(resultado.siguiente, previa.capturadaEn)
                        }
                    }
                } catch Fallo.marcadoresEnConflicto {
                    resultado.enConflicto += 1
                }
                resultado.siguiente -= 0.001
            }
            try publicar(libro, sinDescartar: origen == .marcadorX ? [] : capturas)
            return resultado
        }
    }

    private func publicar(_ libro: Libro, sinDescartar capturas: [CapturaX]) throws {
        let vuelven = descartados.intersection(capturas.flatMap { [$0.raiz] + $0.respuestas }.map(\.identificador))
        guard libro.cambiado || !vuelven.isEmpty else { return }
        try escribir(libro.elementos, descartados: descartados.subtracting(vuelven))
    }

    /// La lista mientras se le unen capturas, con el sitio de cada publicación a mano.
    private struct Libro {
        private(set) var elementos: [ElementoX]
        private(set) var cambiado = false
        private var sitio: [String: Int] = [:]

        init(_ elementos: [ElementoX]) {
            self.elementos = elementos
            indexar()
        }

        private mutating func indexar() {
            sitio = Dictionary(elementos.enumerated().flatMap { indice, elemento in
                elemento.publicaciones.map { ($0.identificador, indice) }
            }, uniquingKeysWith: { una, _ in una })
        }

        /// Se ha visto entre los marcadores de X: ya no falta.
        mutating func vuelveAEstar(_ identificador: String) {
            guard let indice = sitio[identificador], elementos[indice].fueraDeX != nil else { return }
            (elementos[indice].fueraDeX, cambiado) = (nil, true)
        }

        func elemento(_ identificador: String) -> ElementoX? { sitio[identificador].map { elementos[$0] } }

        @discardableResult
        mutating func unir(_ captura: CapturaX, en coleccion: String, origen: OrigenCapturaX, ahora: Date) throws -> Resultado {
            let entrantes = AlmacenColeccionesX.sinRepetir([captura.raiz] + captura.respuestas)
            // Todo elemento que comparta alguna publicación con la captura pasa a ser uno solo.
            let indices = Set(entrantes.compactMap { sitio[$0.identificador] }).sorted()
            let afectados = indices.map { elementos[$0] }
            let guardadas = afectados.flatMap(\.publicaciones)
            let conocidas = Set(guardadas.map(\.identificador))
            let nuevas = entrantes.count { !conocidas.contains($0.identificador) }

            guard let base = afectados.min(by: { $0.procedencia.capturadaEn < $1.procedencia.capturadaEn }) else {
                // Ninguna publicación estaba guardada: elemento nuevo, con la publicación capturada como raíz.
                let elemento = ElementoX(
                    id: UUID(), clave: captura.raiz.urlCanonica, coleccion: coleccion, raiz: captura.raiz,
                    respuestas: Array(entrantes.dropFirst()),
                    procedencia: ProcedenciaX(origen: origen, capturadaEn: ahora, paginaOrigen: captura.paginaOrigen,
                                              versionSelectores: captura.versionSelectores))
                for publicacion in elemento.publicaciones { sitio[publicacion.identificador] = elementos.count }
                elementos.append(elemento)
                cambiado = true
                return .guardado(elemento.id)
            }

            let marcadores = afectados.compactMap(\.marcador)
            let unido = MarcadorBridaX.unido(marcadores)
            guard marcadores.isEmpty || unido != nil else { throw Fallo.marcadoresEnConflicto }

            // Fusión: la raíz es la publicación más antigua del conjunto (ID numérico), y el resto, en orden.
            let miembros = AlmacenColeccionesX.sinRepetir(guardadas + entrantes)
                .sorted { AlmacenColeccionesX.antesQue($0.identificador, $1.identificador) }
            guard afectados.count > 1 || Set(guardadas) != Set(miembros) else { return .duplicado(base.id) }
            let fusionado = ElementoX(
                id: base.id, clave: miembros[0].urlCanonica,
                coleccion: afectados.map(\.coleccion).first { !ColeccionX.esPorOmision($0) } ?? base.coleccion,
                raiz: miembros[0], respuestas: Array(miembros.dropFirst()), procedencia: base.procedencia,
                marcador: unido?.porAnalizar(ahora: ahora))
            for indice in indices where elementos[indice].id == base.id { elementos[indice] = fusionado }
            if indices.count > 1 {
                let sobran = Set(afectados.map(\.id)).subtracting([base.id])
                elementos.removeAll { sobran.contains($0.id) }
                indexar()
            } else {
                for publicacion in miembros { sitio[publicacion.identificador] = indices[0] }
            }
            cambiado = true
            return .actualizado(base.id, nuevas: nuevas)
        }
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
    fileprivate static func antesQue(_ a: String, _ b: String) -> Bool {
        (a.count, a) < (b.count, b)
    }

    /// Quita elementos y recuerda cuáles eran para que no vuelvan con los marcadores de X. Devuelve lo que ha quitado.
    @discardableResult
    public func eliminar(_ ids: Set<UUID>) throws -> [ElementoX] {
        try sincronizado {
            let actuales = try cargado()
            let quitados = actuales.filter { ids.contains($0.id) }
            guard !quitados.isEmpty else { return [] }
            try escribir(actuales.filter { !ids.contains($0.id) },
                         descartados: descartados.union(quitados.flatMap(\.publicaciones).map(\.identificador)))
            return quitados
        }
    }

    public func eliminar(_ id: UUID) throws { try eliminar([id]) }

    /// Devuelve lo que se acaba de quitar, tal como estaba. Lo que entretanto se haya vuelto a guardar se queda como esté.
    public func reponer(_ quitados: [ElementoX]) throws {
        try sincronizado {
            let actuales = try cargado()
            let presentes = Set(actuales.flatMap(\.publicaciones).map(\.identificador))
            let vuelven = quitados.filter { presentes.isDisjoint(with: $0.publicaciones.map(\.identificador)) }
            try escribir(actuales + vuelven,
                         descartados: descartados.subtracting(quitados.flatMap(\.publicaciones).map(\.identificador)))
        }
    }

    /// Cuántas publicaciones se han quitado y no vuelven solas.
    public func quitadas() throws -> Int {
        _ = try cargado()
        return descartados.count
    }

    /// Deja que lo quitado vuelva la próxima vez que se traigan los marcadores.
    public func olvidarQuitadas() throws {
        try sincronizado { try escribir(try cargado(), descartados: []) }
    }

    /// Apunta algo sobre una publicación; un texto vacío borra la nota.
    public func anotar(_ id: UUID, _ nota: String, ahora: Date = .now) throws {
        let limpia = nota.recortadaComoNota
        try cambiarMarcadores([id], ahora: ahora) { _, marcador in marcador.nota = limpia.isEmpty ? nil : limpia }
    }

    /// Cambia lo que la persona pone en varias publicaciones, en una sola escritura. Si falta alguna o el resultado no vale, no toca nada.
    public func cambiarMarcadores(_ ids: Set<UUID>, ahora: Date = .now, _ cambio: @Sendable (UUID, inout MarcadorBridaX) -> Void) throws {
        try sincronizado {
            var lista = try cargado()
            guard ids.isSubset(of: lista.map(\.id)) else { throw Fallo.elementoNoEncontrado }
            var cambiado = false
            for indice in lista.indices where ids.contains(lista[indice].id) {
                var marcador = lista[indice].marcador ?? .nuevo(ahora: ahora)
                cambio(lista[indice].id, &marcador)
                guard marcador != lista[indice].marcador else { continue }
                guard marcador.esValido else { throw Fallo.marcadorNoValido }
                lista[indice].marcador = marcador
                cambiado = true
            }
            if cambiado { try escribir(lista) }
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
    /// `colecciones`, la que eligió el modelo para cada una: solo se aplica a lo que nadie ha ordenado todavía.
    public func guardarAnalisis(_ analizados: [ElementoX], colecciones: [UUID: String] = [:]) throws -> Set<UUID> {
        guard !analizados.isEmpty else { return [] }
        return try sincronizado {
            guard analizados.allSatisfy({ $0.marcador?.esValido == true }) else { throw Fallo.marcadorNoValido }
            var lista = try cargado()
            var guardados = Set<UUID>()
            for analizado in analizados {
                guard let indice = lista.firstIndex(where: { $0.id == analizado.id }),
                      lista[indice].publicaciones == analizado.publicaciones else { continue }
                // Lo que pone la persona no lo toca el análisis, aunque lo haya puesto mientras tanto.
                let previo = lista[indice].marcador
                lista[indice].marcador = analizado.marcador
                lista[indice].marcador?.nota = previo?.nota
                lista[indice].marcador?.favorita = previo?.favorita ?? false
                lista[indice].marcador?.etiquetasDePersona = previo?.etiquetasDePersona ?? false
                if let previo, previo.etiquetasDePersona { lista[indice].marcador?.etiquetas = previo.etiquetas }
                if ColeccionX.esPorOmision(lista[indice].coleccion),
                   let elegida = colecciones[analizado.id].flatMap(ColeccionX.valida) {
                    lista[indice].coleccion = elegida
                }
                guardados.insert(analizado.id)
            }
            guard !guardados.isEmpty else { return [] }
            try escribir(lista)
            return guardados
        }
    }

    /// Cambia elementos de colección. Un nombre que no vale o un elemento inexistente no tocan el archivo.
    public func mover(_ destinos: [UUID: String]) throws {
        try sincronizado {
            let nombres = try destinos.mapValues { nombre in
                guard let valido = ColeccionX.valida(nombre) else { throw Fallo.coleccionNoValida }
                return valido
            }
            var lista = try cargado()
            guard Set(nombres.keys).isSubset(of: lista.map(\.id)) else { throw Fallo.elementoNoEncontrado }
            for indice in lista.indices { if let nombre = nombres[lista[indice].id] { lista[indice].coleccion = nombre } }
            try escribir(lista)
        }
    }

    public func mover(_ id: UUID, a coleccion: String) throws { try mover([id: coleccion]) }

    /// Reemplaza el conjunto completo de publicaciones guardadas de forma atómica.
    public func reemplazarTodos(_ nuevaLista: [ElementoX]) throws {
        try sincronizado {
            guard nuevaLista.allSatisfy({ $0.marcador.map(\.esValido) ?? true }) else { throw Fallo.marcadorNoValido }
            // Uno que no se entiende se sustituye entero: no hay nada suyo que conservar.
            do { _ = try cargado() } catch { descartados = [] }
            try escribir(nuevaLista, descartados: descartados.subtracting(nuevaLista.flatMap(\.publicaciones).map(\.identificador)))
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
        descartados = []
        let leido = try leerDisco()
        elementos = leido.elementos
        descartados = Set(leido.descartados ?? [])
        huella = actual
        return leido.elementos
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

    private func leerDisco() throws -> Contenido {
        guard FileManager.default.fileExists(atPath: archivo.path) else { return Contenido(version: Self.versionBase, elementos: []) }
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
        return contenido
    }

    /// El archivo nace con permisos 0600 y se publica con un cambio de nombre: nunca queda legible
    /// a medias ni con permisos más abiertos que los privados.
    private func escribir(_ lista: [ElementoX], descartados nuevos: Set<String>? = nil) throws {
        let quitadas = nuevos ?? descartados
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .secondsSince1970
        codificador.outputFormatting = [.sortedKeys]
        let version: Int
        if !quitadas.isEmpty || lista.contains(where: \.traeNotas) {
            version = Self.versionConNotas
        } else if lista.contains(where: { [.marcadorX, .enlaceCopiado].contains($0.procedencia.origen) || $0.marcador?.tema == .rust }) {
            version = Self.versionConMarcadorDeX
        } else if lista.contains(where: { $0.marcador?.tieneAnalisis == true }) {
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
        let datos = try codificador.encode(Contenido(version: version, elementos: lista,
                                                       descartados: quitadas.isEmpty ? nil : quitadas.sorted()))
        try EscrituraAtomicaX.publicar(datos, en: archivo, antesDePublicar: puntoEscritura)
        elementos = lista
        descartados = quitadas
        huella = Huella(archivo)
    }
}

private extension ElementoX {
    /// Algo que una Brida anterior perdería al reescribirlo.
    var traeNotas: Bool {
        marcador?.nota != nil || marcador?.favorita == true || marcador?.etiquetasDePersona == true || publicaciones.contains { $0.cita != nil } || marcador?.entidades.contains { entidad in
            entidad.investigacion.descripcion != nil || entidad.investigacion.estrellas != nil || entidad.investigacion.lenguaje != nil
        } == true
    }
}
