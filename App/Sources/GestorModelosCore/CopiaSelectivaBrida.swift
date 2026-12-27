//
//  CopiaSelectivaBrida.swift — paquete selectivo, copia programada y migración
//
//  La copia v3 exportaba todas las secciones. Aquí se añade:
//  - el paquete verificable con la lista de secciones incluidas, sus elementos y bytes;
//  - la selección física por sección (lo excluido no viaja en el archivo);
//  - la programación diaria o semanal con retención;
//  - las comprobaciones de rutas y raíces que hace el asistente en el Mac de destino.
//  Las cuentas viajan solo como referencia y solo con consentimiento explícito:
//  el esquema no tiene ninguna clave para tokens, claves ni sesiones.
//

import Darwin
import Foundation

// MARK: - Paquete verificable

/// Sección dentro de un paquete: si viaja, cuántos elementos lleva y cuánto ocupa.
public struct SeccionPaqueteBrida: Codable, Sendable, Equatable, Identifiable {
    public var seccion: SeccionRespaldoBrida
    public var incluida: Bool
    public var elementos: Int
    public var bytes: Int

    public var id: String { seccion.rawValue }

    public init(seccion: SeccionRespaldoBrida, incluida: Bool, elementos: Int, bytes: Int) {
        self.seccion = seccion
        self.incluida = incluida
        self.elementos = elementos
        self.bytes = bytes
    }
}

/// Metadatos del paquete selectivo. No forma parte de la huella SHA-256 de las
/// secciones: describe el contenedor y se valida aparte contra el contenido.
public struct PaqueteCopiaBrida: Codable, Sendable, Equatable {
    public static let formato = "brida-paquete"
    public static let version = 1

    public var formato: String
    public var version: Int
    public var generado: String
    public var secciones: [SeccionPaqueteBrida]
    public var tamanoSecciones: Int
    public var consentimientoCuentas: Bool
    /// Cuántas claves de acceso se han tapado en los textos. Ausente en las copias anteriores a la v4.
    public var clavesTapadas: Int?
    /// Cuántos perfiles de inferencia guardados no se entendían y no van; ausente si van todos.
    public var perfilesIlegibles: Int?
    /// Cuántas imágenes pegadas en el chat no caben en la copia; ausente si van todas.
    public var imagenesFuera: Int?

    public init(
        formato: String = PaqueteCopiaBrida.formato,
        version: Int = PaqueteCopiaBrida.version,
        generado: String,
        secciones: [SeccionPaqueteBrida],
        tamanoSecciones: Int,
        consentimientoCuentas: Bool,
        clavesTapadas: Int? = nil,
        perfilesIlegibles: Int? = nil,
        imagenesFuera: Int? = nil
    ) {
        self.imagenesFuera = imagenesFuera
        self.perfilesIlegibles = perfilesIlegibles
        self.clavesTapadas = clavesTapadas
        self.formato = formato
        self.version = version
        self.generado = generado
        self.secciones = secciones
        self.tamanoSecciones = tamanoSecciones
        self.consentimientoCuentas = consentimientoCuentas
    }

    /// Secciones que viajan en este paquete, en el orden del esquema.
    public var incluidas: [SeccionRespaldoBrida] {
        secciones.filter(\.incluida).map(\.seccion)
    }

    public var bytesIncluidos: Int {
        secciones.filter(\.incluida).reduce(0) { $0 + $1.bytes }
    }
}

extension ExportadorBrida {
    /// Una sección que no se pudo codificar. Un respaldo o paquete nunca se
    /// presenta como completo si falta una sección: el llamante recibe el error.
    public enum ErrorExportacionBrida: Error, Sendable, Equatable, LocalizedError {
        case seccionNoCodificada(String)

        public var errorDescription: String? {
            switch self {
            case .seccionNoCodificada(let seccion):
                TextosZona02e.t("core.copia-selectiva-brida.no-pudo-preparar-seccion-copia", seccion)
            }
        }

        /// Identificador de la sección con su nombre visible, para el registro.
        public var seccion: String {
            switch self {
            case .seccionNoCodificada(let seccion): seccion
            }
        }
    }

    /// Bytes canónicos y número de elementos de cada sección del documento.
    /// Es la única fuente para la huella SHA-256, el tamaño del paquete y la vista previa.
    /// Lanza `ErrorExportacionBrida.seccionNoCodificada` si una sección no se puede
    /// codificar: nunca sustituye sus datos por `Data()` vacíos.
    public static func datosPorSeccion(
        de documento: DocumentoBrida
    ) throws -> [SeccionRespaldoBrida: (datos: Data, elementos: Int)] {
        struct BloqueAjustes: Encodable {
            let preferencias: PreferenciasExportadas
            let extendidos: AjustesExtendidosExportados?
        }
        struct BloqueManifiesto: Encodable {
            let manifiesto: [ModeloManifiesto]
            let sinOrigen: [ModeloSinOrigenManifiesto]?
        }
        struct BloqueConversaciones: Encodable {
            let conversaciones: [ConversacionRespaldoBrida]
            let carpetas: [CarpetaConversacionesRespaldoBrida]
            /// Sin ellas no se escribe: la huella de las copias que no las llevan es la de siempre.
            let imagenes: [ImagenPegadaRespaldo]?
        }
        struct BloqueX: Encodable {
            let publicaciones: [ElementoX]
            let categorias: [CategoriaX]
        }

        let codificador = codificadorCanonico()
        var salida: [SeccionRespaldoBrida: (datos: Data, elementos: Int)] = [:]

        func guardar<T: Encodable>(_ seccion: SeccionRespaldoBrida, elementos: Int, valor: T) throws {
            do {
                let datos = try codificador.encode(valor)
                salida[seccion] = (datos, elementos)
            } catch {
                throw ErrorExportacionBrida.seccionNoCodificada(seccion.titulo)
            }
        }

        let favoritos = documento.favoritos ?? EstadoFavoritos.vacio
        let conversaciones = documento.conversaciones ?? []
        let carpetas = documento.carpetasConversaciones ?? []
        let coleccionesX = documento.coleccionesX ?? []
        let perfiles = documento.perfilesInferencia ?? []
        let recetas = documento.recetasModelos ?? []
        let cuentas = documento.cuentasReferencia ?? []
        let manifiesto = documento.manifiesto
        let sinOrigen = documento.sinOrigen
        let extendidos = documento.ajustesExtendidos

        try guardar(.ajustes, elementos: extendidos == nil ? 8 : 15,
                    valor: BloqueAjustes(preferencias: documento.preferencias, extendidos: extendidos))
        try guardar(.manifiesto, elementos: manifiesto.count,
                    valor: BloqueManifiesto(manifiesto: manifiesto, sinOrigen: sinOrigen))
        try guardar(.favoritos, elementos: favoritos.favoritos.count + favoritos.colecciones.count,
                    valor: favoritos)
        if documento.version >= DocumentoBrida.versionConCarpetas {
            try guardar(.conversaciones, elementos: conversaciones.count + carpetas.count,
                        valor: BloqueConversaciones(conversaciones: conversaciones, carpetas: carpetas,
                                                       imagenes: documento.imagenesConversaciones))
        } else {
            try guardar(.conversaciones, elementos: conversaciones.count, valor: conversaciones)
        }
        if let categorias = documento.categoriasX {
            try guardar(.coleccionesX, elementos: coleccionesX.count, valor: BloqueX(publicaciones: coleccionesX, categorias: categorias))
        } else {
            try guardar(.coleccionesX, elementos: coleccionesX.count, valor: coleccionesX)
        }
        try guardar(.perfilesInferencia, elementos: perfiles.count, valor: perfiles)
        try guardar(.recetasModelos, elementos: recetas.count, valor: recetas)
        try guardar(.cuentasReferencia, elementos: cuentas.filter(\.vinculada).count, valor: cuentas)
        // Solo cuentan si el documento las trae; así las copias anteriores conservan su huella.
        if let memoria = documento.memoriaAsistente {
            try guardar(.memoriaAsistente, elementos: memoria.count, valor: memoria)
        }
        if let personas = documento.personasAsistente {
            try guardar(.personasAsistente, elementos: personas.count, valor: personas)
        }
        return salida
    }

    /// Construye el paquete selectivo: lo no elegido se elimina del archivo.
    /// Las referencias de cuentas solo entran con consentimiento explícito; sus
    /// claves no existen en el esquema y nunca pueden viajar. Las que alguien haya
    /// pegado en un texto van tapadas.
    /// Lanza si una sección no se puede medir: un paquete incompleto no se entrega.
    public static func construirPaquete(
        desde documento: DocumentoBrida,
        seleccion: Set<SeccionRespaldoBrida>,
        consentimientoCuentas: Bool
    ) throws -> DocumentoBrida {
        var paquete = documento
        paquete.paquete = nil

        if !seleccion.contains(.ajustes) {
            paquete.preferencias = PreferenciasExportadas()
            paquete.ajustesExtendidos = nil
        }
        if !seleccion.contains(.manifiesto) {
            paquete.manifiesto = []
            paquete.sinOrigen = nil
        }
        if !seleccion.contains(.favoritos) {
            paquete.favoritos = nil
        }
        if !seleccion.contains(.conversaciones) {
            paquete.conversaciones = nil
            paquete.carpetasConversaciones = nil
            paquete.imagenesConversaciones = nil
        }
        if !seleccion.contains(.coleccionesX) {
            paquete.coleccionesX = nil
            paquete.categoriasX = nil
        }
        if !seleccion.contains(.perfilesInferencia) {
            paquete.perfilesInferencia = nil
        }
        if !seleccion.contains(.recetasModelos) {
            paquete.recetasModelos = nil
        }
        if !seleccion.contains(.memoriaAsistente) {
            paquete.memoriaAsistente = nil
        }
        if !seleccion.contains(.personasAsistente) {
            paquete.personasAsistente = nil
        }
        let incluyeCuentas = seleccion.contains(.cuentasReferencia) && consentimientoCuentas
        if !incluyeCuentas {
            paquete.cuentasReferencia = nil
        }
        // Las imágenes no son texto: no se busca nada en ellas ni se tocan sus bytes.
        let imagenes = paquete.imagenesConversaciones
        paquete.imagenesConversaciones = nil
        let clavesTapadas: Int
        (paquete, clavesTapadas) = try ClavesEnRespaldo.tapadas(en: paquete)
        paquete.imagenesConversaciones = imagenes
        paquete.integridad = try calcularIntegridad(de: paquete)

        let datos = try datosPorSeccion(de: paquete)
        var secciones: [SeccionPaqueteBrida] = []
        for seccion in SeccionRespaldoBrida.allCases where !seccion.esOpcionalTardia || datos[seccion] != nil {
            let incluida = seccion == .cuentasReferencia
                ? incluyeCuentas
                : seleccion.contains(seccion)
            let medida = datos[seccion]
            secciones.append(SeccionPaqueteBrida(
                seccion: seccion,
                incluida: incluida,
                elementos: incluida ? (medida?.elementos ?? 0) : 0,
                bytes: incluida ? (medida?.datos.count ?? 0) : 0
            ))
        }
        paquete.paquete = PaqueteCopiaBrida(
            generado: documento.generado,
            secciones: secciones,
            tamanoSecciones: secciones.filter(\.incluida).reduce(0) { $0 + $1.bytes },
            consentimientoCuentas: consentimientoCuentas,
            clavesTapadas: clavesTapadas,
            perfilesIlegibles: seleccion.contains(.perfilesInferencia) && documento.perfilesIlegibles > 0
                ? documento.perfilesIlegibles : nil,
            imagenesFuera: seleccion.contains(.conversaciones) && documento.imagenesFuera > 0 ? documento.imagenesFuera : nil
        )
        return paquete
    }

    /// Valida el contenedor contra el contenido. Un paquete que declara menos de
    /// lo que lleva, o que lleva cuentas sin consentimiento, no se aplica.
    public static func verificarPaquete(_ documento: DocumentoBrida) -> Result<Void, ErrorImportacionBrida> {
        guard let paquete = documento.paquete else { return .success(()) }
        guard paquete.formato == PaqueteCopiaBrida.formato,
              paquete.version == PaqueteCopiaBrida.version,
              paquete.secciones.count <= SeccionRespaldoBrida.allCases.count,
              Set(paquete.secciones.map(\.seccion)).isSuperset(
                  of: SeccionRespaldoBrida.allCases.filter { !$0.esOpcionalTardia }),
              Set(paquete.secciones.map(\.seccion)).count == paquete.secciones.count,
              paquete.secciones.allSatisfy({ $0.elementos >= 0 && $0.bytes >= 0 }) else {
            return .failure(.esquemaInvalido)
        }
        let incluidas = Set(paquete.incluidas)
        let medida: [SeccionRespaldoBrida: (datos: Data, elementos: Int)]
        do {
            medida = try datosPorSeccion(de: documento)
        } catch {
            return .failure(.esquemaInvalido)
        }

        func estaVacia(_ seccion: SeccionRespaldoBrida) -> Bool {
            switch seccion {
            case .ajustes: return documento.ajustesExtendidos == nil
                && documento.preferencias == PreferenciasExportadas()
            case .manifiesto: return documento.manifiesto.isEmpty && (documento.sinOrigen ?? []).isEmpty
            case .favoritos: return documento.favoritos == nil
            case .conversaciones: return documento.conversaciones == nil
                && documento.carpetasConversaciones == nil && documento.imagenesConversaciones == nil
            case .coleccionesX: return documento.coleccionesX == nil && documento.categoriasX == nil
            case .perfilesInferencia: return documento.perfilesInferencia == nil
            case .recetasModelos: return documento.recetasModelos == nil
            case .cuentasReferencia: return documento.cuentasReferencia == nil
            case .memoriaAsistente: return documento.memoriaAsistente == nil
            case .personasAsistente: return documento.personasAsistente == nil
            }
        }

        for seccion in paquete.secciones {
            let real = medida[seccion.seccion]
            if incluidas.contains(seccion.seccion) {
                guard let real,
                      real.elementos == seccion.elementos,
                      real.datos.count == seccion.bytes else {
                    return .failure(.esquemaInvalido)
                }
            } else if !estaVacia(seccion.seccion) || seccion.elementos != 0 || seccion.bytes != 0 {
                return .failure(.esquemaInvalido)
            }
        }
        guard paquete.tamanoSecciones == paquete.bytesIncluidos else { return .failure(.esquemaInvalido) }
        if documento.cuentasReferencia != nil,
           !(incluidas.contains(.cuentasReferencia) && paquete.consentimientoCuentas) {
            return .failure(.esquemaInvalido)
        }
        return .success(())
    }

    /// Sello de fecha común a los nombres de archivo de la copia.
    private static func selloFecha(_ fecha: Date) -> String {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.timeZone = TimeZone(secondsFromGMT: 0)
        formato.dateFormat = "yyyyMMdd-HHmmss"
        return formato.string(from: fecha)
    }

    /// Nombre estándar del paquete selectivo que se exporta a mano.
    public static func nombreArchivoPaquete(fecha: Date = .now) -> String {
        "brida-paquete-\(selloFecha(fecha)).brida.json"
    }

    /// Nombre propio de la copia programada. El prefijo distinto es el marcador
    /// que permite podar sin confundirla con un paquete exportado a mano.
    public static func nombreArchivoProgramado(fecha: Date = .now) -> String {
        "brida-programada-\(selloFecha(fecha)).brida.json"
    }

    /// `true` solo para los archivos que escribe la copia programada.
    public static func esArchivoProgramadoBrida(_ nombre: String) -> Bool {
        nombre.hasPrefix("brida-programada-") && nombre.hasSuffix(".brida.json")
    }
}

// MARK: - Copia programada

public enum FrecuenciaCopiaBrida: String, Codable, CaseIterable, Sendable, Identifiable {
    case manual
    case diaria
    case semanal

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .manual: return "Manual"
        case .diaria: return TextosZona02e.t("core.copia-selectiva-brida.diaria")
        case .semanal: return TextosZona02e.t("core.copia-selectiva-brida.semanal")
        }
    }
}

/// Preferencias de la copia automática. `destino` es una ruta absoluta elegida
/// por la persona; nunca se escribe fuera de ella ni se guarda en la copia.
public struct AjustesCopiaProgramadaBrida: Codable, Sendable, Equatable {
    public var frecuencia: FrecuenciaCopiaBrida
    public var hora: Int
    public var minuto: Int
    public var retencion: Int
    public var destino: String?

    public init(
        frecuencia: FrecuenciaCopiaBrida = .manual,
        hora: Int = 3,
        minuto: Int = 0,
        retencion: Int = 7,
        destino: String? = nil
    ) {
        self.frecuencia = frecuencia
        self.hora = hora
        self.minuto = minuto
        self.retencion = retencion
        self.destino = destino
    }

    public static let retencionesValidas = [3, 7, 14, 30]

    public var esValido: Bool {
        (0...23).contains(hora)
            && (0...59).contains(minuto)
            && (1...60).contains(retencion)
            && (frecuencia == .manual || (destino?.hasPrefix("/") == true))
    }

    /// Próxima ejecución estrictamente posterior a `ultima`, alineada a la hora fijada.
    public func proximaEjecucion(tras ultima: Date, calendario: Calendar = .current) -> Date? {
        guard frecuencia != .manual, esValido else { return nil }
        guard var base = calendario.date(bySettingHour: hora, minute: minuto, second: 0, of: ultima) else {
            return nil
        }
        let paso = frecuencia == .diaria ? 1 : 7
        while base <= ultima {
            guard let siguiente = calendario.date(byAdding: .day, value: paso, to: base) else { return nil }
            base = siguiente
        }
        return base
    }

    /// Sin copia previa, la primera ya toca; después, solo al llegar a la próxima.
    public func debeEjecutar(ahora: Date, ultima: Date?, calendario: Calendar = .current) -> Bool {
        guard frecuencia != .manual, esValido else { return false }
        guard let ultima else { return true }
        guard let proxima = proximaEjecucion(tras: ultima, calendario: calendario) else { return false }
        return ahora >= proxima
    }

    /// Segundos que faltan para la próxima copia; `nil` si no hay programación.
    public func segundosHastaProxima(
        ahora: Date, ultima: Date?, calendario: Calendar = .current
    ) -> TimeInterval? {
        guard frecuencia != .manual, esValido else { return nil }
        guard let ultima else { return 0 }
        guard let proxima = proximaEjecucion(tras: ultima, calendario: calendario) else { return nil }
        return max(0, proxima.timeIntervalSince(ahora))
    }

    /// Conserva las `retencion` copias más recientes y devuelve las que sobran.
    public static func archivosQueSobran(
        _ archivos: [(url: URL, fecha: Date)], retencion: Int
    ) -> [URL] {
        let ordenados = archivos.sorted {
            if $0.fecha == $1.fecha { return $0.url.lastPathComponent > $1.url.lastPathComponent }
            return $0.fecha > $1.fecha
        }
        guard ordenados.count > max(0, retencion) else { return [] }
        return ordenados.dropFirst(max(0, retencion)).map(\.url)
    }

    /// Copias de la copia programada que sobran en `carpeta`. Solo mira nombres
    /// con el prefijo propio: los paquetes exportados a mano y cualquier otro
    /// archivo de la carpeta no entran en la retención ni se borran.
    public static func paquetesProgramadosQueSobran(
        en carpeta: URL,
        retencion: Int,
        gestor: FileManager = .default
    ) -> [URL] {
        guard let nombres = try? gestor.contentsOfDirectory(
            at: carpeta, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let copias = nombres.compactMap { url -> (url: URL, fecha: Date)? in
            guard ExportadorBrida.esArchivoProgramadoBrida(url.lastPathComponent) else { return nil }
            var info = Darwin.stat()
            guard Darwin.lstat(url.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            let fecha = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return (url, fecha)
        }
        return archivosQueSobran(copias, retencion: retencion)
    }

    /// Aplica la retención de la copia programada y devuelve lo que borró.
    @discardableResult
    public static func podarProgramadas(
        en carpeta: URL,
        retencion: Int,
        gestor: FileManager = .default
    ) -> [URL] {
        let sobran = paquetesProgramadosQueSobran(en: carpeta, retencion: retencion, gestor: gestor)
        for url in sobran {
            try? gestor.removeItem(at: url)
        }
        return sobran
    }
}

// MARK: - Asistente de migración

/// Una comprobación del Mac de destino con su causa y su acción.
public struct ComprobacionMigracionBrida: Identifiable, Sendable, Equatable {
    public enum Estado: String, Sendable, Equatable {
        case correcto, aviso, error
    }

    public let id: String
    public let titulo: String
    public let detalle: String
    public let estado: Estado

    public init(id: String, titulo: String, detalle: String, estado: Estado) {
        self.id = id
        self.titulo = titulo
        self.detalle = detalle
        self.estado = estado
    }
}

/// Comprueba rutas y raíces antes de restaurar en un Mac limpio. No crea nada:
/// solo lee y devuelve el estado con la acción siguiente.
public enum ValidadorMigracionBrida {
    /// `true` solo para una carpeta real que cumple las mismas reglas que el
    /// destino de exportación: ruta absoluta sin `..`, sin enlaces simbólicos en
    /// ningún componente, fuera de sistema y fuera de `~/Library`. Una carpeta
    /// que aún no existe se acepta si su padre cumple esas reglas y es escribible.
    /// `contenedorPropio` es la única excepción en `~/Library`: el contenedor de
    /// datos de esta app, que por diseño vive en Application Support.
    public static func esCarpetaUtilizable(
        _ url: URL,
        exigeEscritura: Bool,
        contenedorPropio: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let gestor = FileManager.default
        let componentes = url.path.split(separator: "/")
        guard url.isFileURL, url.path.hasPrefix("/"), url.path != "/",
              !componentes.contains(".."), !componentes.contains(".") else { return false }

        var info = Darwin.stat()
        if Darwin.lstat(url.path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else { return false }
            switch ExportadorBrida.validarDestinoExportacion(
                url, homeDirectory: homeDirectory, permitirDentroDe: contenedorPropio
            ) {
            case .failure:
                return false
            case .success(let resuelta):
                return !exigeEscritura || gestor.isWritableFile(atPath: resuelta.path)
            }
        }

        let padre = url.deletingLastPathComponent()
        // Al crear el contenedor propio o una carpeta dentro de él, el padre
        // también está en Application Support: se permite solo esa ubicación.
        let permitido: URL? = contenedorPropio.flatMap { contenedor in
            let destino = url.standardizedFileURL.path
            let raiz = contenedor.standardizedFileURL.path
            let raizResuelta = contenedor.resolvingSymlinksInPath().standardizedFileURL.path
            let dentro = destino == raiz || destino.hasPrefix(raiz + "/")
                || destino == raizResuelta || destino.hasPrefix(raizResuelta + "/")
            return dentro ? padre : nil
        }
        switch ExportadorBrida.validarDestinoExportacion(
            padre, homeDirectory: homeDirectory, permitirDentroDe: permitido
        ) {
        case .failure:
            return false
        case .success(let padreValido):
            return !exigeEscritura || gestor.isWritableFile(atPath: padreValido.path)
        }
    }

    public static func comprobar(
        raizDatos: URL,
        raizModelos: URL?,
        paquete: URL?,
        tamanoPaquete: Int,
        espacioLibre: Int?
    ) -> [ComprobacionMigracionBrida] {
        let gestor = FileManager.default
        var resultado: [ComprobacionMigracionBrida] = []

        let datosExiste = gestor.fileExists(atPath: raizDatos.path)
        if esCarpetaUtilizable(
            raizDatos, exigeEscritura: true, contenedorPropio: AlmacenBrida.base()
        ) {
            resultado.append(ComprobacionMigracionBrida(
                id: "datos",
                titulo: TextosZona02e.t("core.copia-selectiva-brida.raiz-datos"),
                detalle: datosExiste ? raizDatos.path : TextosZona02e.t("core.copia-selectiva-brida.creara-restaurar", raizDatos.path),
                estado: .correcto
            ))
        } else {
            resultado.append(ComprobacionMigracionBrida(
                id: "datos",
                titulo: TextosZona02e.t("core.copia-selectiva-brida.raiz-datos"),
                detalle: TextosZona02e.t("core.copia-selectiva-brida.sin-permiso-escritura-o-ruta-no", raizDatos.path),
                estado: .error
            ))
        }

        if let raizModelos {
            var esCarpeta = ObjCBool(false)
            let existe = gestor.fileExists(atPath: raizModelos.path, isDirectory: &esCarpeta) && esCarpeta.boolValue
            if existe {
                resultado.append(ComprobacionMigracionBrida(
                    id: "modelos",
                    titulo: TextosZona02e.t("core.copia-selectiva-brida.raiz-modelos"),
                    detalle: raizModelos.path,
                    estado: .correcto
                ))
            } else {
                resultado.append(ComprobacionMigracionBrida(
                    id: "modelos",
                    titulo: TextosZona02e.t("core.copia-selectiva-brida.raiz-modelos"),
                    detalle: TextosZona02e.t("core.copia-selectiva-brida.no-esta-montada-modelos-revincularan-despues", raizModelos.path),
                    estado: .aviso
                ))
            }
        } else {
            resultado.append(ComprobacionMigracionBrida(
                id: "modelos",
                titulo: TextosZona02e.t("core.copia-selectiva-brida.raiz-modelos"),
                detalle: TextosZona02e.t("core.copia-selectiva-brida.sin-raiz-configurada-elegira-motores-tras"),
                estado: .aviso
            ))
        }

        if let paquete {
            switch ExportadorBrida.leerSeguro(de: paquete) {
            case .failure(let error):
                resultado.append(ComprobacionMigracionBrida(
                    id: "paquete",
                    titulo: TextosZona02e.t("core.copia-selectiva-brida.paquete"),
                    detalle: TextosZona02e.t("core.copia-selectiva-brida.no-puede-leer-paquete", error.motivo),
                    estado: .error
                ))
            case .success(let datos):
                switch ExportadorBrida.importar(datos) {
                case .failure(let error):
                    resultado.append(ComprobacionMigracionBrida(
                        id: "paquete",
                        titulo: TextosZona02e.t("core.copia-selectiva-brida.paquete"),
                        detalle: TextosZona02e.t("core.copia-selectiva-brida.paquete-no-es-valido", error.motivo),
                        estado: .error
                    ))
                case .success(let documento):
                    if documento.version < DocumentoBrida.versionConCarpetas {
                        resultado.append(ComprobacionMigracionBrida(
                            id: "paquete",
                            titulo: TextosZona02e.t("core.copia-selectiva-brida.paquete"),
                            detalle: TextosZona02e.t("core.copia-selectiva-brida.paquete-anterior", documento.version),
                            estado: .error
                        ))
                    } else {
                        switch ExportadorBrida.verificarPaquete(documento) {
                        case .failure(let error):
                            resultado.append(ComprobacionMigracionBrida(
                                id: "paquete",
                                titulo: TextosZona02e.t("core.copia-selectiva-brida.paquete"),
                                detalle: TextosZona02e.t("core.copia-selectiva-brida.paquete-no-supera-verificacion", error.motivo),
                                estado: .error
                            ))
                        case .success:
                            let incluidas = documento.paquete?.incluidas.count
                                ?? SeccionRespaldoBrida.allCases.count
                            resultado.append(ComprobacionMigracionBrida(
                                id: "paquete",
                                titulo: TextosZona02e.t("core.copia-selectiva-brida.paquete"),
                                detalle: TextosZona02e.t("core.copia-selectiva-brida.esquema-secciones", paquete.lastPathComponent, FormatoNumeros.bytes(datos.count), incluidas, SeccionRespaldoBrida.allCases.count),
                                estado: .correcto
                            ))
                        }
                    }
                }
            }
        }

        if let espacioLibre {
            let necesario = max(tamanoPaquete * 3, 64 * 1024 * 1024)
            if espacioLibre >= necesario {
                resultado.append(ComprobacionMigracionBrida(
                    id: "espacio",
                    titulo: TextosZona02e.t("core.copia-selectiva-brida.espacio-libre"),
                    detalle: TextosZona02e.t("core.copia-selectiva-brida.disponibles-restauracion-guarda-copia-previa", FormatoNumeros.bytes(espacioLibre)),
                    estado: .correcto
                ))
            } else {
                resultado.append(ComprobacionMigracionBrida(
                    id: "espacio",
                    titulo: TextosZona02e.t("core.copia-selectiva-brida.espacio-libre"),
                    detalle: TextosZona02e.t("core.copia-selectiva-brida.faltan-para-restaurar-guardar-copia-previa", FormatoNumeros.bytes(necesario)),
                    estado: .aviso
                ))
            }
        }

        resultado.append(ComprobacionMigracionBrida(
            id: "secretos",
            titulo: TextosZona02e.t("core.copia-selectiva-brida.cuentas-secretos"),
            detalle: TextosZona02e.t("core.copia-selectiva-brida.claves-no-viajan-cuentas-revinculan-mano"),
            estado: .correcto
        ))
        return resultado
    }

    /// Espacio disponible para la app en la raíz de datos, si el sistema lo informa.
    public static func espacioLibre(en raiz: URL) -> Int? {
        guard let valores = try? raiz.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]) else {
            return nil
        }
        return valores.volumeAvailableCapacityForImportantUsage.map { Int(min($0, Int64(Int.max))) }
    }

    /// `true` si alguna comprobación impide continuar.
    public static func bloquea(_ comprobaciones: [ComprobacionMigracionBrida]) -> Bool {
        comprobaciones.contains { $0.estado == .error }
    }
}
