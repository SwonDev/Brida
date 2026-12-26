//
//  LectorLocal.swift — lectura acotada de los archivos de estado permitidos
//
//  El contrato fija las rutas permitidas. Este lector abre solo dos
//  (disco.json, vigilante.json) y valida la ruta canonicalizada antes de
//  abrirla: nunca sigue symlinks fuera de la raíz ni acepta segmentos del JSON.
//

import Foundation

public struct DatosDisco: Codable, Sendable, Equatable {
    public let libreGib: Double
    public let totalGib: Double
    public let fecha: TimeInterval
    /// A qué volumen pertenecen las cifras. Sin él (backend anterior), son del principal.
    public let nombre: String?
    /// `false`: el principal configurado no está conectado y el archivo no trae cifras.
    public let conectado: Bool?

    public enum CodingKeys: String, CodingKey {
        case fecha, nombre, conectado
        case libreGib = "libre_gib"
        case totalGib = "total_gib"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conectado = try c.decodeIfPresent(Bool.self, forKey: .conectado)
        nombre = (try c.decodeIfPresent(String.self, forKey: .nombre))
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        fecha = try c.decodeIfPresent(TimeInterval.self, forKey: .fecha) ?? 0
        if conectado == false {
            // Sin cifras por contrato: nunca se inventan.
            libreGib = 0
            totalGib = 0
        } else {
            libreGib = try c.decode(Double.self, forKey: .libreGib)
            totalGib = try c.decode(Double.self, forKey: .totalGib)
        }
    }

    /// El disco de este Mac, preguntado ahora.
    init?(deEsteMac ahora: Date, carpeta: URL = FileManager.default.homeDirectoryForCurrentUser) {
        guard let cifras = try? FileManager.default.attributesOfFileSystem(forPath: carpeta.path),
              let total = (cifras[.systemSize] as? NSNumber)?.doubleValue, total > 0,
              let libre = (cifras[.systemFreeSize] as? NSNumber)?.doubleValue else { return nil }
        (libreGib, totalGib) = (libre / 1_073_741_824, total / 1_073_741_824)
        fecha = ahora.timeIntervalSince1970
        nombre = (try? carpeta.resourceValues(forKeys: [.volumeNameKey]))?.volumeName
        conectado = true
    }

    /// Cifras utilizables: solo si el volumen está conectado.
    public var vigente: Bool { conectado != false }
}

/// Aviso del vigilante. El texto ya viene redactado del productor; la app no
/// lee logs arbitrarios ni interpreta el aviso como una acción. `severidad` y
/// `accion` son el contrato vivo del aviso y se muestran tal cual.
public struct AvisoVigilante: Sendable, Equatable, Identifiable {
    public let id: String
    public let texto: String
    public let desde: TimeInterval
    public let fuente: String
    public let severidad: SeveridadEvento
    /// Acción propuesta por el productor: `reintentar:<caso>`, `recargar:<chat>` o `reparar-rutas`.
    public let accion: String?

    public init(id: String, texto: String, desde: TimeInterval, fuente: String = "vigilante.json",
                severidad: SeveridadEvento = .aviso, accion: String? = nil) {
        self.id = id
        self.texto = texto
        self.desde = desde
        self.fuente = fuente
        self.severidad = severidad
        self.accion = accion
    }

    /// El caso de una prueba pesada agotada, validado como lo hace el menú vivo.
    public var casoReintento: String? {
        guard let accion, accion.hasPrefix("reintentar:") else { return nil }
        return Self.caso(String(accion.dropFirst("reintentar:".count)))
    }

    /// El chat que no volvió a responder, validado como lo hace el menú vivo.
    public var chatRecarga: String? {
        guard let accion, accion.hasPrefix("recargar:") else { return nil }
        return Self.chat(String(accion.dropFirst("recargar:".count)))
    }

    /// Un aviso con acción real puede ofrecer «Reintentar»; el resto solo «Abrir».
    public var reintentable: Bool { casoReintento != nil || chatRecarga != nil }

    /// El aviso de rutas muertas propone «Reparar»: la reparación la ejecuta el
    /// vigilante sola; el botón es el impulso manual.
    public var repararRutas: Bool { accion == "reparar-rutas" }

    public static func caso(_ texto: String) -> String? {
        guard texto.range(of: #"^[A-Za-z0-9_.:-]{1,120}$"#, options: .regularExpression) != nil else { return nil }
        return texto
    }

    public static func chat(_ texto: String) -> String? {
        guard texto.range(of: #"^[a-z0-9][a-z0-9._-]{0,99}$"#, options: .regularExpression) != nil else { return nil }
        return texto
    }
}

public struct DatosVigilante: Sendable, Equatable {
    public let avisos: Int
    public let servicios: Int
    public let serviciosConFallos: Int
    public let ultima: TimeInterval
    /// Detalle de los avisos con fecha y origen, para la línea temporal.
    public let avisosDetallados: [AvisoVigilante]
    /// Los `info` que el vigilante guarda para la actividad reciente, como el panel.
    public let historialAvisos: [AvisoVigilante]
    public let presion: Int?
    public let swapUsadoGib: Double?
    public let swapTotalGib: Double?

    public init(
        avisos: Int, servicios: Int, serviciosConFallos: Int, ultima: TimeInterval,
        avisosDetallados: [AvisoVigilante] = [], historialAvisos: [AvisoVigilante] = [],
        presion: Int? = nil, swapUsadoGib: Double? = nil, swapTotalGib: Double? = nil
    ) {
        self.avisos = avisos
        self.servicios = servicios
        self.serviciosConFallos = serviciosConFallos
        self.ultima = ultima
        self.avisosDetallados = avisosDetallados
        self.historialAvisos = historialAvisos
        self.presion = presion
        self.swapUsadoGib = swapUsadoGib
        self.swapTotalGib = swapTotalGib
    }
}

/// Protocolo para dobles: la app no necesita saber de dónde salen los bytes.
public protocol LectorArchivosLocales: Sendable {
    func disco() throws -> DatosDisco
    func vigilante() throws -> DatosVigilante
    /// Lectura para la procedencia de tok/s.
    func pruebas() throws -> [MedicionPrueba]
    /// Auditoría de las herramientas del Asistente, escrita por el servidor de Brida (una línea por evento).
    func auditoriaAsistente() throws -> [RegistroAuditoriaAsistente]
    /// Almacenamientos conectados. `nil` si el backend todavía no escribe el archivo.
    func almacenamientos() throws -> InventarioAlmacenamientos?
}

public extension LectorArchivosLocales {
    /// Los dobles que no lo declaran se comportan como un backend que aún no escribe el archivo.
    func almacenamientos() throws -> InventarioAlmacenamientos? { nil }
}

/// Un fallo por dentro del servicio, como lo apunta `errores_internos.py`: qué orden, qué tipo de error y en qué línea del
/// programa. No lleva argumentos, rutas de la persona ni contenido.
public struct ErrorInternoServicio: Codable, Sendable, Equatable, FichaDeLista {
    public let orden, tipo, archivo: String
    public let linea, veces: Int
    public let ultima: String

    /// Una línea para el diagnóstico: «limpieza · AttributeError · gestor_modelos/limpieza_motores.py:115 · 3 × · 2026-…».
    public var resumen: String { "\(orden) · \(tipo) · \(archivo):\(linea) · \(veces) × · \(ultima)" }
}

private struct RegistroErroresInternos: Decodable {
    let errores: [ErrorInternoServicio]
}

/// Datos seguros para identificar una acción en Actividad, sin incluir consultas o identificadores privados.
public struct ResumenAuditoriaAsistente: Decodable, Sendable, Hashable {
    public let tipo: String?
    public let seccion: String?
    public let pestana: String?
    public let comando: String?
}

/// Por qué no se hizo algo, según el servidor del Asistente (`Causa` en `nucleo.py` y `nucleo.rs`).
public enum CausaAuditoriaAsistente: String, Sendable {
    /// El Asistente pidió algo mal.
    case modelo
    /// Se intentó y no salió.
    case brida
    /// Brida no lo permite.
    case veto
    /// El permiso caducó sin respuesta.
    case caducada
}

/// Una línea de `asistente-auditoria.jsonl`. Los argumentos ya llegan redactados del servidor.
public struct RegistroAuditoriaAsistente: Decodable, Sendable, Equatable {
    public let ts: String
    public let herramienta: String?
    public let nivel: String?
    public let estado: String
    /// Una `CausaAuditoriaAsistente`, como texto: una que esta versión no conozca no deja la línea fuera del registro. Falta en lo
    /// que salió y en lo anotado antes de que existiera.
    public let causa: String?
    public let detalle: String?
    public let confirmadoPor: String?
    public let confirmacionId: String?
    public let resumen: ResumenAuditoriaAsistente?

    public enum CodingKeys: String, CodingKey {
        case ts, herramienta, nivel, estado, causa, detalle
        case confirmadoPor = "confirmado_por"
        case confirmacionId = "confirmacion_id"
        case resumen
    }

    /// Lee el contenido de `asistente-auditoria.jsonl`: una línea válida por registro. Las líneas que no
    /// decodifican (p. ej. una escritura interrumpida) se omiten sin detener la lectura.
    public static func leerJSONL(_ texto: String) -> [RegistroAuditoriaAsistente] {
        let decodificador = JSONDecoder()
        return texto.split(separator: "\n").compactMap { linea in
            try? decodificador.decode(RegistroAuditoriaAsistente.self, from: Data(linea.utf8))
        }
    }
}

public enum ErrorLocal: Error, Sendable, Equatable {
    case rutaDenegada(String)
    case archivoNoLegible(String)
    case formatoInvalido(String)
    /// El archivo todavía no existe: es un estado vacío honesto, no un error.
    case ausente(String)
}

public struct LectorArchivosLocalesSistema: LectorArchivosLocales {
    private let directorioAuditoriaAsistente: URL?
    /// Carpeta del estado del backend. Inyectable solo para las pruebas.
    private let raizEstado: @Sendable () -> URL

    public init() {
        directorioAuditoriaAsistente = nil
        raizEstado = { RaizEstadoBrida.delProceso }
    }

    /// Con un HOME y un entorno concretos (las pruebas); la raíz queda fijada tras la primera lectura.
    init(home: URL, entorno: [String: String]) {
        directorioAuditoriaAsistente = nil
        raizEstado = { RaizEstadoBrida.fijada(home: home, entorno: entorno) }
    }

    init(raizEstado: @escaping @Sendable () -> URL) {
        directorioAuditoriaAsistente = nil
        self.raizEstado = raizEstado
    }

#if DEBUG
    /// Lector de auditoría acotado a una ranura E2E. La ruta normal de Actividad
    /// sigue leyendo el registro del sistema; solo los bundles de prueba pueden
    /// dirigirla a un almacén aislado bajo `builds/ranuras`.
    public static func paraE2E(rutaDirectorio: String) -> Self? {
        let prefijoRanuras = AlmacenBrida.prefijoDeRanuras
        let normalizada = URL(fileURLWithPath: rutaDirectorio).standardizedFileURL.path
        guard normalizada.hasPrefix(prefijoRanuras + "/") else { return nil }
        let partes = String(normalizada.dropFirst(prefijoRanuras.count + 1))
            .split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard partes.count == 2 || partes.count == 3,
              let ranura = Int(partes[0]), (1...12).contains(ranura),
              partes[1] == "almacen" else { return nil }
        if partes.count == 3 {
            let nombre = partes[2]
            let prefijo = ".auditoria-test-"
            guard nombre.hasPrefix(prefijo),
                  let id = UUID(uuidString: String(nombre.dropFirst(prefijo.count))),
                  id.uuidString == String(nombre.dropFirst(prefijo.count)) else { return nil }
        }

        guard rutaDirectorio == normalizada else { return nil }
        let directorio = URL(fileURLWithPath: rutaDirectorio, isDirectory: true)
        var esDirectorio: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directorio.path, isDirectory: &esDirectorio),
              esDirectorio.boolValue,
              directorio.resolvingSymlinksInPath().path == directorio.path else { return nil }
        return Self(directorioAuditoriaAsistente: directorio)
    }

    private init(directorioAuditoriaAsistente: URL) {
        self.directorioAuditoriaAsistente = directorioAuditoriaAsistente
        raizEstado = { RaizEstadoBrida.delProceso }
    }
#endif

    /// Los últimos fallos internos del servicio, el más reciente primero. Sin registro, ninguno.
    public func erroresInternos(maximo: Int = 5) -> [ErrorInternoServicio] {
        do {
            return try decodificar(RegistroErroresInternos.self, "errores-internos.json").errores.suffix(maximo).reversed()
        } catch {
            return []   // nunca ha fallado nada o el registro no se lee: el diagnóstico se copia igual
        }
    }

    public func disco() throws -> DatosDisco {
        do { return try decodificar(DatosDisco.self, "disco.json") } catch ErrorLocal.rutaDenegada {
            // En un Mac recién estrenado el servicio aún no lo ha escrito. Sin otro disco elegido, es el de este Mac.
            guard !NombreAlmacenamiento.actual.tieneTroncal, let deEsteMac = DatosDisco(deEsteMac: Date()) else {
                throw ErrorLocal.rutaDenegada("disco.json")
            }
            return deEsteMac
        }
    }

    public func almacenamientos() throws -> InventarioAlmacenamientos? {
        let datos: Data
        do { datos = try leer(InventarioAlmacenamientos.nombreArchivo) } catch ErrorLocal.rutaDenegada {
            // Ausente es «el backend aún no lo escribe»: sin error, se usa lo de antes.
            let raiz = raizEstado().resolvingSymlinksInPath()
            let archivo = raiz.appendingPathComponent(InventarioAlmacenamientos.nombreArchivo)
            if !FileManager.default.fileExists(atPath: archivo.path) { return nil }
            throw ErrorLocal.rutaDenegada(InventarioAlmacenamientos.nombreArchivo)
        }
        do { return try InventarioAlmacenamientos.decodificar(datos) } catch {
            throw ErrorLocal.formatoInvalido(InventarioAlmacenamientos.nombreArchivo)
        }
    }

    public func auditoriaAsistente() throws -> [RegistroAuditoriaAsistente] {
        let datos: Data
        if let directorioAuditoriaAsistente {
            datos = try leerAuditoriaAsistente(desde: directorioAuditoriaAsistente)
        } else {
            datos = try leer("asistente-auditoria.jsonl")
        }
        return RegistroAuditoriaAsistente.leerJSONL(String(decoding: datos, as: UTF8.self))
    }

    public func pruebas() throws -> [MedicionPrueba] {
        let texto = String(decoding: try leer("pruebas.jsonl"), as: UTF8.self)
        let decodificador = JSONDecoder()
        return texto.split(separator: "\n").compactMap { linea in
            guard !linea.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return try? decodificador.decode(MedicionPrueba.self, from: Data(linea.utf8))
        }
    }

    public func vigilante() throws -> DatosVigilante {
        let objeto = try objeto("vigilante.json")
        let avisos = (objeto["avisos"] as? [String: Any])?.count ?? 0
        let servicios = objeto["servicios"] as? [String: Any] ?? [:]
        let conFallos = servicios.values.compactMap { $0 as? [String: Any] }
            .filter { ($0["fallos"] as? Int ?? 0) > 0 }.count
        guard let ultima = objeto["ultima"] as? TimeInterval else {
            throw ErrorLocal.formatoInvalido(TextosZona02e.t("core.lector-local.estado-vigilante-no-tiene-ultima-lectura"))
        }
        let memoria = objeto["memoria"] as? [String: Any]
        let swap = memoria?["swap"] as? [String: Any]
        return DatosVigilante(
            avisos: avisos, servicios: servicios.count, serviciosConFallos: conFallos,
            ultima: ultima, avisosDetallados: Self.parsearAvisos(objeto["avisos"]),
            historialAvisos: Self.parsearHistorial(objeto["historial_avisos"]),
            presion: memoria?["presion"] as? Int,
            swapUsadoGib: swap?["usado_gib"] as? Double,
            swapTotalGib: swap?["total_gib"] as? Double
        )
    }

    static func parsearAvisos(_ valor: Any?) -> [AvisoVigilante] {
        guard let entradas = valor as? [String: Any] else { return [] }
        return entradas.compactMap { clave, entrada in
            guard let objeto = entrada as? [String: Any],
                  let texto = objeto["texto"] as? String, !texto.isEmpty,
                  let desde = objeto["desde"] as? TimeInterval else { return nil }
            return AvisoVigilante(
                id: String(clave.prefix(80)), texto: FrasesServicio.compartidas.t(String(texto.prefix(300))), desde: desde,
                fuente: (objeto["origen"] as? String) ?? "vigilante.json",
                severidad: severidad(objeto["severidad"]),
                accion: (objeto["accion"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            )
        }
        .sorted { $0.desde > $1.desde }
    }

    /// Historial acotado de avisos (`historial_avisos`): entradas informativas
    /// ya resueltas, con el mismo contrato. Se conservan las 50 más recientes.
    static func parsearHistorial(_ valor: Any?) -> [AvisoVigilante] {
        guard let lista = valor as? [Any] else { return [] }
        var vistos = Set<String>()
        return lista.enumerated().compactMap { indice, entrada -> AvisoVigilante? in
            guard let objeto = entrada as? [String: Any],
                  let texto = objeto["texto"] as? String, !texto.isEmpty else { return nil }
            let crudo = (objeto["id"] as? String) ?? "historial:\(indice)"
            let id = vistos.insert(crudo).inserted ? crudo : "\(crudo)#\(indice)"
            return AvisoVigilante(
                id: String(id.prefix(96)), texto: FrasesServicio.compartidas.t(String(texto.prefix(300))),
                desde: (objeto["desde"] as? TimeInterval) ?? 0,
                fuente: (objeto["origen"] as? String) ?? "vigilante.json",
                severidad: .info,
                accion: (objeto["accion"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            )
        }
        .sorted { $0.desde > $1.desde }
        .prefix(50)
        .map { $0 }
    }

    static func severidad(_ valor: Any?) -> SeveridadEvento {
        switch valor as? String {
        case "info": return .info
        case "error": return .error
        default: return .aviso
        }
    }

    private func objeto(_ nombre: String) throws -> [String: Any] {
        let datos = try leer(nombre)
        guard let objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
            throw ErrorLocal.formatoInvalido(nombre)
        }
        return objeto
    }

    private func decodificar<T: Decodable>(_ tipo: T.Type, _ nombre: String) throws -> T {
        try JSONDecoder().decode(tipo, from: leer(nombre))
    }

    private func leerAuditoriaAsistente(desde raiz: URL) throws -> Data {
        let archivo = raiz.appendingPathComponent("asistente-auditoria.jsonl")
        guard FileManager.default.fileExists(atPath: archivo.path) else {
            throw ErrorLocal.ausente("asistente-auditoria.jsonl")
        }
        let raizResuelta = raiz.resolvingSymlinksInPath()
        let archivoResuelto = archivo.resolvingSymlinksInPath()
        guard raizResuelta.path == raiz.path,
              archivoResuelto.path == archivo.path,
              archivo.deletingLastPathComponent().path == raiz.path else {
            throw ErrorLocal.rutaDenegada("asistente-auditoria.jsonl")
        }
        do { return try Data(contentsOf: archivo) } catch {
            throw ErrorLocal.archivoNoLegible("asistente-auditoria.jsonl")
        }
    }

    private func leer(_ nombre: String) throws -> Data {
        guard ["disco.json", "vigilante.json", "pruebas.jsonl", "asistente-auditoria.jsonl",
               "errores-internos.json", InventarioAlmacenamientos.nombreArchivo].contains(nombre) else {
            throw ErrorLocal.rutaDenegada(nombre)
        }
        // Si la carpeta de estado está en un volumen de red cuyo host no responde, no se toca. Leer el
        // estado es un uso real del almacenamiento: autoriza su destino de red (en producción; una copia
        // de prueba sin opt-in sigue bloqueada y aquí falla cerrada).
        AccesoMontajes.compartido.autorizar(ruta: raizEstado().path)
        guard AccesoMontajes.compartido.rutaAccesible(raizEstado().path) else {
            throw ErrorLocal.archivoNoLegible(nombre)
        }
        // La carpeta que usa el backend, no una ruta escrita a mano.
        let raiz = raizEstado().resolvingSymlinksInPath()
        let destino = raiz.appendingPathComponent(nombre).resolvingSymlinksInPath()
        guard destino.path.hasPrefix(raiz.path + "/"),
              FileManager.default.fileExists(atPath: destino.path) else {
            throw ErrorLocal.rutaDenegada(nombre)
        }
        do { return try Data(contentsOf: destino) } catch {
            throw ErrorLocal.archivoNoLegible(nombre)
        }
    }
}
