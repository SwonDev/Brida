//
//  RepositorioRespaldoBrida.swift — lectura y restauración local de la copia
//
//  Coordina las fuentes locales de Brida (conversaciones, colecciones de X,
//  perfiles de inferencia, recetas de modelos, favoritos y ajustes) sin tocar
//  nunca pesos de modelos en disco ni credenciales del Llavero. Antes de aplicar
//  una restauración en disco guarda una copia automática previa.
//

import Foundation
import GestorModelosCore

/// Instantánea local de lo que existe actualmente en el equipo para exportar o comparar.
struct EstadoLocalRespaldoBrida: Sendable {
    var conversaciones: [ConversacionRespaldoBrida]
    var carpetasConversaciones: [CarpetaConversacionesRespaldoBrida]
    var coleccionesX: [ElementoX]
    var perfilesInferencia: [PerfilInferenciaRespaldo]
    var recetasModelos: [RecetaModeloRespaldo]
    var favoritos: EstadoFavoritos
    var manifiesto: [ModeloManifiesto]
    var sinOrigen: [ModeloSinOrigenManifiesto]
    var cuentasReferencia: [CuentaReferenciaRespaldo]
    var memoriaAsistente: [HechoAsistente] = []
    var personasAsistente: [PersonaAsistente] = []
}

extension DocumentoBrida {
    /// Las secciones que trae y que Brida guarda en archivos que lee antes de restaurar.
    var seccionesEnDisco: Set<SeccionRespaldoBrida> {
        var secciones: Set<SeccionRespaldoBrida> = []
        if conversaciones != nil { secciones.insert(.conversaciones) }
        if coleccionesX != nil { secciones.insert(.coleccionesX) }
        if recetasModelos != nil { secciones.insert(.recetasModelos) }
        if perfilesInferencia != nil { secciones.insert(.perfilesInferencia) }
        return secciones
    }
}

/// Errores de lectura o escritura del repositorio de respaldos.
enum ErrorRepositorioRespaldoBrida: LocalizedError, Equatable {
    case copiaPreviaFallida
    case lecturaFallida(String)
    case otraVersion(URL)
    case escrituraFallida(String)

    var errorDescription: String? {
        switch self {
        case .copiaPreviaFallida:
            return TextosZona02c.t("respaldo.error-copia-previa")
        case .lecturaFallida(let seccion), .escrituraFallida(let seccion):
            return TextosZona02c.t("respaldo.error-restaurar", seccion)
        case .otraVersion(let archivo):
            return TextosZona02c.t("respaldo.error-otra-version", (archivo.path as NSString).abbreviatingWithTildeInPath)
        }
    }
}

/// Persistencia local versionada y atómica (0600) para perfiles, recetas y copias previas.
struct RepositorioRespaldoBrida: Sendable {
    private struct CajaPerfiles: Codable {
        let version: Int
        let perfiles: [PerfilInferenciaRespaldo]
    }

    private struct CajaRecetas: Codable {
        let version: Int
        let recetas: [RecetaModeloRespaldo]
    }

    @RutaDeBrida var directorioBase: URL

    init(directorioBase: URL? = nil) {
        _directorioBase = RutaDeBrida(directorioBase ?? AlmacenBrida.base())
    }

    var directorioConversaciones: URL {
        directorioBase.appendingPathComponent("conversaciones", isDirectory: true)
    }

    var archivoColeccionesX: URL {
        directorioBase
            .appendingPathComponent("X", isDirectory: true)
            .appendingPathComponent("guardados.json")
    }

    var archivoCategoriasX: URL {
        archivoColeccionesX.deletingLastPathComponent().appendingPathComponent("categorias.json")
    }

    var archivoPerfiles: URL {
        directorioBase.appendingPathComponent("perfiles-inferencia.json", isDirectory: false)
    }

    var archivoRecetas: URL {
        directorioBase.appendingPathComponent("recetas-modelos.json", isDirectory: false)
    }

    var directorioRespaldosPrevios: URL {
        directorioBase.appendingPathComponent("respaldos-previos", isDirectory: true)
    }

    /// Guarda aparte lo dañado de esas secciones y devuelve dónde ha quedado, para seguir con el resto. Va antes de copiar o
    /// de restaurar nada: leído como vacío, faltaría en la copia y se escribiría encima. Lo de otra versión de Brida solo se
    /// aparta si se va a escribir encima (`deOtraVersion`); si no, lanza, igual que si el disco no deja leer.
    func apartarIlegibles(_ secciones: Set<SeccionRespaldoBrida>, deOtraVersion: Bool) async throws -> [URL] {
        var copias: [URL] = []
        func apartar(_ archivo: URL, siFalla leer: () throws -> Void) throws {
            do { try leer() } catch let error as ErrorRepositorioRespaldoBrida {
                if case .otraVersion = error, !deOtraVersion { throw error }
                guard let copia = AlmacenBrida.apartarDanado(archivo) else { throw error }
                copias.append(copia)
            }
        }
        if secciones.contains(.conversaciones) {
            let repo = DirectorioConversacionesVLM(directorio: directorioConversaciones)
            copias += try repo.apartarIlegibles(deOtraVersion: deOtraVersion)
            do { _ = (try repo.cargar(), try repo.cargarCarpetas()) } catch ErrorRepositorioConversacionesVLM.versionNoCompatible {
                throw ErrorRepositorioRespaldoBrida.otraVersion(directorioConversaciones)
            }
        }
        if secciones.contains(.coleccionesX) {
            do {
                let almacen = AlmacenColeccionesX(archivo: archivoColeccionesX)
                if let copia = try await almacen.apartarSiNoSeEntiende(deOtraVersion: deOtraVersion) { copias.append(copia) }
            } catch AlmacenColeccionesX.Fallo.versionNoSoportada {
                throw ErrorRepositorioRespaldoBrida.otraVersion(archivoColeccionesX)
            }
            do { _ = try await AlmacenCategoriasX(archivo: archivoCategoriasX).todas() } catch let fallo as AlmacenCategoriasX.Fallo {
                if fallo == .otraVersion, !deOtraVersion { throw ErrorRepositorioRespaldoBrida.otraVersion(archivoCategoriasX) }
                if let copia = AlmacenBrida.apartarDanado(archivoCategoriasX) { copias.append(copia) }
            }
        }
        if secciones.contains(.recetasModelos) { try apartar(archivoRecetas) { _ = try recetasGuardadas() } }
        if secciones.contains(.perfilesInferencia) { try apartar(archivoPerfiles) { _ = try perfilesGuardados() } }
        return copias
    }

    // MARK: - Conversaciones del Asistente (sin rutas al exportar; locales intactas al restaurar)

    func leerConversacionesOriginales() -> [ConversacionVLM] {
        let repo = DirectorioConversacionesVLM(directorio: directorioConversaciones)
        return (try? repo.cargar()) ?? []
    }

    func leerConversaciones() -> [ConversacionRespaldoBrida] {
        leerConversacionesOriginales().map(Self.paraCopia)
    }

    private var imagenesPegadasAqui: ImagenesPegadasChat {
        ImagenesPegadasChat(directorio: directorioBase.appendingPathComponent("imagenes-pegadas", isDirectory: true))
    }

    /// Las imágenes pegadas de esas conversaciones, empezando por las más recientes, hasta el tope; y cuántas se quedan fuera.
    /// Las que la persona eligió de su disco no van: el archivo es suyo y sigue donde estaba.
    func imagenesPegadas(
        de conversaciones: [ConversacionVLM], tope: Int = ImagenPegadaRespaldo.maximoEntreTodas
    ) async -> (imagenes: [ImagenPegadaRespaldo], fuera: Int) {
        let carpeta = imagenesPegadasAqui
        let referencias = conversaciones.sorted { $0.actualizada > $1.actualizada }.flatMap(\.mensajesConVersiones).flatMap(\.imagenes)
            .map { (id: $0.id, ruta: carpeta.actual($0.ruta)) }.filter { carpeta.esSuya($0.ruta) }
        return await Task.detached {
            var vistas: Set<UUID> = [], imagenes: [ImagenPegadaRespaldo] = [], llevado = 0, fuera = 0
            for referencia in referencias where vistas.insert(referencia.id).inserted {
                guard FileManager.default.fileExists(atPath: referencia.ruta) else { continue }
                do {
                    let datos = try Data(contentsOf: URL(fileURLWithPath: referencia.ruta))
                    guard datos.count <= ErrorChatVLM.maximoImagen, llevado + datos.count <= tope else { fuera += 1; continue }
                    llevado += datos.count
                    imagenes.append(ImagenPegadaRespaldo(id: referencia.id, datos: datos))
                } catch { fuera += 1 }
            }
            return (imagenes, fuera)
        }.value
    }

    func leerCarpetas() -> [CarpetaConversacionesRespaldoBrida] {
        let repo = DirectorioConversacionesVLM(directorio: directorioConversaciones)
        return ((try? repo.cargarCarpetas()) ?? []).map {
            CarpetaConversacionesRespaldoBrida(id: $0.id, nombre: $0.nombre, creada: $0.creada, actualizada: $0.actualizada)
        }
    }

    func restaurarConversaciones(
        _ importadas: [ConversacionRespaldoBrida],
        modo: ModoRestauracionBrida,
        carpetasImportadas: [CarpetaConversacionesRespaldoBrida]? = nil,
        personas: [UUID: UUID] = [:],
        imagenes: [ImagenPegadaRespaldo] = []
    ) throws {
        var pegadas = ImagenesDeUnaCopia(imagenes, en: imagenesPegadasAqui)
        let repo = DirectorioConversacionesVLM(directorio: directorioConversaciones)
        let actuales = try repo.cargar()
        let carpetasActuales = try repo.cargarCarpetas()
        let actualesPorId = Dictionary(actuales.map { ($0.id, $0) }, uniquingKeysWith: { actual, _ in actual })

        let carpetasFinales: [CarpetaConversacionesVLM]
        var carpetaDeAqui: [UUID: UUID] = [:]
        if let carpetasImportadas {
            let entrantes = carpetasImportadas.map {
                CarpetaConversacionesVLM(id: $0.id, nombre: $0.nombre, creada: $0.creada, actualizada: $0.actualizada)
            }
            if modo == .fusionar {
                (carpetasFinales, carpetaDeAqui) = Self.fusionarCarpetas(locales: carpetasActuales, importadas: entrantes)
            } else {
                carpetasFinales = entrantes
            }
        } else {
            carpetasFinales = carpetasActuales
        }
        let idsCarpetas = Set(carpetasFinales.map(\.id))

        let entrantesDeduplicadas = Dictionary(
            importadas.map { ($0.id, $0) },
            uniquingKeysWith: { actual, entrante in
                if entrante.actualizada > actual.actualizada
                    || (entrante.actualizada == actual.actualizada && entrante.mensajes.count > actual.mensajes.count) {
                    return entrante
                }
                return actual
            }
        )

        let aEscribir: [ConversacionRespaldoBrida]
        switch modo {
        case .fusionar:
            // Escribir solo las conversaciones entrantes que ganan; las locales no se tocan.
            aEscribir = entrantesDeduplicadas.values.filter { entrante in
                guard let local = actualesPorId[entrante.id] else { return true }
                return entrante.actualizada > local.actualizada
                    || (entrante.actualizada == local.actualizada && entrante.mensajes.count > local.mensajes.count)
            }
        case .sustituir:
            aEscribir = Array(entrantesDeduplicadas.values)
        }

        let idsActuales = Set(actuales.map(\.id))
        var escritas: [UUID] = []
        do {
            if carpetasImportadas != nil { try repo.guardarCarpetas(carpetasFinales) }
            // Escribir primero todas las conversaciones destino antes de borrar ninguna anterior.
            for var conv in aEscribir {
                // Una copia v2 no llevaba carpetas: el chat se queda en la que tenga aquí.
                conv.carpetaID = carpetasImportadas == nil
                    ? conv.carpetaID ?? actualesPorId[conv.id]?.carpetaID
                    : conv.carpetaID.map { carpetaDeAqui[$0] ?? $0 }
                var hidratada = try Self.hidratarConversacion(
                    conv,
                    previa: actualesPorId[conv.id],
                    carpetasPermitidas: idsCarpetas,
                    personas: personas
                )
                try pegadas.poner(en: &hidratada)
                try repo.guardar(hidratada)
                escritas.append(conv.id)
            }
            if modo == .sustituir {
                let idsFinales = Set(aEscribir.map(\.id))
                for vieja in actuales where !idsFinales.contains(vieja.id) {
                    try repo.borrar(id: vieja.id)
                }
            }
        } catch {
            // Rollback desde el estado previo original (con rutas y bookmarks intactos).
            for previa in actuales {
                try? repo.guardar(previa)
            }
            if carpetasImportadas != nil { try? repo.guardarCarpetas(carpetasActuales) }
            for idNuevo in escritas where !idsActuales.contains(idNuevo) {
                try? repo.borrar(id: idNuevo)
            }
            throw error
        }
    }

    /// Las carpetas de aquí con las de la copia. De la misma carpeta gana la más reciente. Dos no pueden llamarse igual: si el
    /// nombre ya es de otra de aquí, se queda la de aquí, y `deAqui` dice cuál es la de cada una de la copia que no entra.
    private static func fusionarCarpetas(
        locales: [CarpetaConversacionesVLM], importadas: [CarpetaConversacionesVLM]
    ) -> (carpetas: [CarpetaConversacionesVLM], deAqui: [UUID: UUID]) {
        var carpetas = locales
        var indices = Dictionary(locales.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { primero, _ in primero })
        var duenas = Dictionary(locales.map { ($0.nombre.lowercased(), $0.id) }, uniquingKeysWith: { primera, _ in primera })
        var deAqui: [UUID: UUID] = [:]
        // Primero las que ya están aquí: si una deja libre su nombre, puede ser el de una nueva.
        let nuevas = importadas.filter { indices[$0.id] == nil }.sorted { $0.creada < $1.creada }
        for carpeta in importadas.filter({ indices[$0.id] != nil }) + nuevas {
            let nombre = carpeta.nombre.lowercased()
            let otra = duenas[nombre].flatMap { $0 == carpeta.id ? nil : $0 }
            if let indice = indices[carpeta.id] {
                guard otra == nil, carpeta.actualizada > carpetas[indice].actualizada else { continue }
                duenas[carpetas[indice].nombre.lowercased()] = nil
                carpetas[indice] = carpeta
            } else if let otra {
                deAqui[carpeta.id] = otra
                continue
            } else {
                indices[carpeta.id] = carpetas.count
                carpetas.append(carpeta)
            }
            duenas[nombre] = carpeta.id
        }
        return (carpetas, deAqui)
    }

    /// Restaura directamente `ConversacionVLM` originales (por ejemplo en rollback),
    /// preservando `ruta` y `bookmark` de todas las imágenes locales.
    func restaurarConversacionesOriginales(
        _ originales: [ConversacionVLM],
        carpetasOriginales: [CarpetaConversacionesVLM]? = nil
    ) throws {
        let repo = DirectorioConversacionesVLM(directorio: directorioConversaciones)
        let actuales = (try? repo.cargar()) ?? []
        if let carpetasOriginales { try repo.guardarCarpetas(carpetasOriginales) }
        let idsOriginales = Set(originales.map(\.id))
        for previa in originales {
            try repo.guardar(previa)
        }
        for actual in actuales where !idsOriginales.contains(actual.id) {
            try repo.borrar(id: actual.id)
        }
    }

    // MARK: - Colecciones de X

    func leerColeccionesX() async -> [ElementoX] {
        let almacen = AlmacenColeccionesX(archivo: archivoColeccionesX)
        return (try? await almacen.todos()) ?? []
    }

    /// Revalida cada elemento importado con `PoliticaOrigenX` y `URLCanonicaX`,
    /// descarta los inválidos y devuelve cuántos elementos inválidos se descartaron.
    @discardableResult
    func restaurarColeccionesX(_ importadas: [ElementoX], modo: ModoRestauracionBrida) async throws -> Int {
        let filtrado = ExportadorBrida.filtrarColeccionesXValidas(importadas)
        let almacen = AlmacenColeccionesX(archivo: archivoColeccionesX)
        let finales: [ElementoX] = modo == .fusionar
            ? ExportadorBrida.fusionarColeccionesX(locales: try await almacen.todos(), importadas: filtrado.validos)
            : filtrado.validos
        try await almacen.reemplazarTodos(finales)
        return filtrado.descartados
    }

    /// `nil` si la persona no ha cambiado las de serie.
    func leerCategoriasX() async -> [CategoriaX]? {
        // Lo que no se entiende se aparta y se dice antes de copiar, en `apartarIlegibles`.
        do { return try await AlmacenCategoriasX(archivo: archivoCategoriasX).paraCopia() } catch { return nil }
    }

    func restaurarCategoriasX(_ importadas: [CategoriaX], modo: ModoRestauracionBrida) async throws {
        try await AlmacenCategoriasX(archivo: archivoCategoriasX).restaurar(importadas, fusionar: modo == .fusionar)
    }

    /// Deja las que había antes de restaurar.
    func reponerCategoriasX(_ previas: [CategoriaX]?) async throws {
        let almacen = AlmacenCategoriasX(archivo: archivoCategoriasX)
        if let previas { try await almacen.restaurar(previas, fusionar: false) } else { try await almacen.olvidar() }
    }

    // MARK: - Perfiles de inferencia

    func leerPerfiles() -> [PerfilInferenciaRespaldo] { (try? perfilesGuardados()) ?? [] }

    /// Los perfiles guardados. `lecturaFallida` es que están dañados; un error del disco, que no los da.
    func perfilesGuardados() throws -> [PerfilInferenciaRespaldo] {
        guard FileManager.default.fileExists(atPath: archivoPerfiles.path) else { return [] }
        let datos = try Data(contentsOf: archivoPerfiles)
        if let version = VersionDeArchivo.leer(datos), version != 1 { throw ErrorRepositorioRespaldoBrida.otraVersion(archivoPerfiles) }
        guard let caja = try? ExportadorBrida.decodificadorCanonico().decode(CajaPerfiles.self, from: datos) else {
            throw ErrorRepositorioRespaldoBrida.lecturaFallida("perfiles")
        }
        return caja.perfiles.filter(\.esValido)
    }

    func restaurarPerfiles(_ importados: [PerfilInferenciaRespaldo], modo: ModoRestauracionBrida) throws {
        let validos = importados.filter(\.esValido)
        let finales = modo == .fusionar
            ? ExportadorBrida.fusionarPerfiles(locales: try perfilesGuardados(), importados: validos)
            : validos
        let datos = try ExportadorBrida.codificadorCanonico().encode(CajaPerfiles(version: 1, perfiles: finales))
        try escribirAtomicoPrivado(datos, en: archivoPerfiles)
    }

    // MARK: - Recetas de modelos

    func leerRecetasGuardadas() -> [RecetaModeloRespaldo] { (try? recetasGuardadas()) ?? [] }

    /// Las recetas guardadas. `lecturaFallida` es que están dañadas; un error del disco, que no las da.
    func recetasGuardadas() throws -> [RecetaModeloRespaldo] {
        guard FileManager.default.fileExists(atPath: archivoRecetas.path) else { return [] }
        let datos = try Data(contentsOf: archivoRecetas)
        if let version = VersionDeArchivo.leer(datos), version != 1 { throw ErrorRepositorioRespaldoBrida.otraVersion(archivoRecetas) }
        guard let caja = try? ExportadorBrida.decodificadorCanonico().decode(CajaRecetas.self, from: datos) else {
            throw ErrorRepositorioRespaldoBrida.lecturaFallida("recetas")
        }
        return caja.recetas.filter(\.esValida)
    }

    /// Combina las recetas vivas del inventario/retención con las guardadas en disco.
    func recetasCombinadas(
        modelos: [ModeloSnapshot],
        retencion: [String: RetencionModelo]
    ) -> [RecetaModeloRespaldo] {
        let vivas: [RecetaModeloRespaldo] = modelos.map { m in
            let ret = retencion[m.id]
            return RecetaModeloRespaldo(
                id: m.id,
                nombre: m.nombre,
                motorElegido: m.motorElegido,
                motorEfectivo: m.motor,
                contexto: m.contexto,
                razonamiento: m.razonamiento,
                razonamientoForzar: m.razonamientoForzar,
                vision: m.vision,
                ttlS: ret?.ttlS,
                mantener: ret?.mantener,
                precarga: ret?.precarga,
                origenRetencion: ret?.origen
            )
        }
        return ExportadorBrida.fusionarRecetas(locales: vivas, importadas: leerRecetasGuardadas())
    }

    func restaurarRecetas(_ importadas: [RecetaModeloRespaldo], modo: ModoRestauracionBrida) throws {
        let validas = importadas.filter(\.esValida)
        let finales = modo == .fusionar
            ? ExportadorBrida.fusionarRecetas(locales: try recetasGuardadas(), importadas: validas)
            : validas
        let datos = try ExportadorBrida.codificadorCanonico().encode(CajaRecetas(version: 1, recetas: finales))
        try escribirAtomicoPrivado(datos, en: archivoRecetas)
    }

    // MARK: - Copia automática previa a restaurar

    private static let nombreArchivoRespaldoPrevio = "respaldo.brida.json"
    private static let nombreArchivoConversacionesPrevias = "conversaciones-locales.json"

    @discardableResult
    func guardarCopiaAutomaticaPrevia(
        _ documentoActual: DocumentoBrida,
        conversacionesOriginales: [ConversacionVLM] = []
    ) throws -> URL {
        guard let datos = documentoActual.codificada() else {
            throw ErrorRepositorioRespaldoBrida.copiaPreviaFallida
        }
        let sufijo = String(UUID().uuidString.prefix(8)).lowercased()
        let nombreBase = ExportadorBrida.nombreArchivoRespaldo()
            .replacingOccurrences(of: ".brida.json", with: "")
        let carpetaCopia = directorioRespaldosPrevios
            .appendingPathComponent("previo-\(nombreBase)-\(sufijo)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: carpetaCopia,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let destinoDoc = carpetaCopia.appendingPathComponent(Self.nombreArchivoRespaldoPrevio, isDirectory: false)
            try escribirAtomicoPrivado(datos, en: destinoDoc)
            let datosConvs = try ExportadorBrida.codificadorCanonico().encode(conversacionesOriginales)
            let destinoConvs = carpetaCopia.appendingPathComponent(Self.nombreArchivoConversacionesPrevias, isDirectory: false)
            try escribirAtomicoPrivado(datosConvs, en: destinoConvs)
            return carpetaCopia
        } catch {
            throw ErrorRepositorioRespaldoBrida.copiaPreviaFallida
        }
    }

    /// Lee las conversaciones originales (con `ruta` y `bookmark` intactos) de una copia automática previa.
    func leerConversacionesDeCopiaPrevia(en carpetaCopia: URL) -> [ConversacionVLM] {
        let archivo = carpetaCopia.appendingPathComponent(Self.nombreArchivoConversacionesPrevias, isDirectory: false)
        guard let datos = try? Data(contentsOf: archivo),
              let lista = try? ExportadorBrida.decodificadorCanonico().decode([ConversacionVLM].self, from: datos) else {
            return []
        }
        return lista
    }

    // MARK: - Vista previa de restauración

    static func construirVistaPrevia(
        documento: DocumentoBrida,
        actual: EstadoLocalRespaldoBrida,
        modo: ModoRestauracionBrida
    ) -> [ResumenSeccionRespaldo] {
        let esV2 = documento.version >= DocumentoBrida.versionCompletaAnterior
        let etiquetaIntegridad = esV2 ? TextosZona02c.t("respaldo.integridad-sha256") : TextosZona02c.t("respaldo.esquema-v1")
        let etiquetaModo = TextosZona02c.etiquetaModoRestauracion(modo)
        var medida: [SeccionRespaldoBrida: (datos: Data, elementos: Int)] = [:]
        var medidaCompleta = true
        do {
            medida = try ExportadorBrida.datosPorSeccion(de: documento)
        } catch {
            // La vista previa sigue mostrando elementos declarados por el paquete;
            // solo los bytes medidos quedan a cero, y el fallo queda registrado.
            medidaCompleta = false
            RegistroCopiaBrida.falloDeMedida(error)
        }

        // El paquete manda: lo excluido no viaja y se muestra como tal.
        let incluidas: Set<SeccionRespaldoBrida>
        let bytesPorSeccion: [SeccionRespaldoBrida: Int]
        if let paquete = documento.paquete {
            incluidas = Set(paquete.incluidas)
            bytesPorSeccion = Dictionary(
                paquete.secciones.map { ($0.seccion, $0.bytes) },
                uniquingKeysWith: { primero, _ in primero }
            )
        } else {
            incluidas = Set(SeccionRespaldoBrida.allCases)
            bytesPorSeccion = medidaCompleta ? medida.mapValues { $0.datos.count } : [:]
        }

        func fila(
            _ seccion: SeccionRespaldoBrida,
            enCopia: Int,
            actual: Int,
            integridad: String,
            accion: String,
            tieneCambios: Bool
        ) -> ResumenSeccionRespaldo {
            let incluida = incluidas.contains(seccion)
            return ResumenSeccionRespaldo(
                seccion: seccion,
                enCopia: enCopia,
                actual: actual,
                integridad: incluida ? integridad : TextosZona02c.t("respaldo.excluida"),
                accion: incluida ? accion : TextosZona02c.t("respaldo.no-se-restaura"),
                tieneCambios: incluida && tieneCambios,
                bytes: incluida ? (bytesPorSeccion[seccion] ?? 0) : 0,
                incluida: incluida
            )
        }

        let favoritosDocumento = documento.favoritos.map {
            $0.favoritos.count + $0.colecciones.count
        } ?? 0
        let favoritosActuales = actual.favoritos.favoritos.count + actual.favoritos.colecciones.count
        let cuentasDocumento = (documento.cuentasReferencia ?? []).filter(\.vinculada).count
        let cuentasActuales = actual.cuentasReferencia.filter(\.vinculada).count

        return [
            fila(.ajustes,
                 enCopia: documento.ajustesExtendidos == nil ? 8 : 15,
                 actual: 15,
                 integridad: etiquetaIntegridad,
                 accion: TextosZona02c.t("respaldo.aplicar-ajustes"),
                 tieneCambios: true),
            fila(.manifiesto,
                 enCopia: documento.manifiesto.count,
                 actual: actual.manifiesto.count,
                 integridad: etiquetaIntegridad,
                 accion: documento.manifiesto.isEmpty ? TextosZona02c.t("respaldo.sin-cambios") : TextosZona02c.t("respaldo.solo-planes-descarga"),
                 tieneCambios: !documento.manifiesto.isEmpty),
            fila(.favoritos,
                 enCopia: favoritosDocumento,
                 actual: favoritosActuales,
                 integridad: documento.favoritos == nil ? TextosZona02c.t("respaldo.ausente") : etiquetaIntegridad,
                 accion: documento.favoritos == nil ? TextosZona02c.t("respaldo.conservar-actuales") : etiquetaModo,
                 tieneCambios: documento.favoritos != nil),
            fila(.conversaciones,
                 enCopia: documento.conversaciones?.count ?? 0,
                 actual: actual.conversaciones.count,
                 integridad: documento.conversaciones == nil ? TextosZona02c.t("respaldo.ausente") : etiquetaIntegridad,
                 accion: documento.conversaciones == nil ? TextosZona02c.t("respaldo.conservar-actuales") : etiquetaModo,
                 tieneCambios: documento.conversaciones != nil),
            fila(.coleccionesX,
                 enCopia: documento.coleccionesX?.count ?? 0,
                 actual: actual.coleccionesX.count,
                 integridad: documento.coleccionesX == nil ? TextosZona02c.t("respaldo.ausente") : etiquetaIntegridad,
                 accion: documento.coleccionesX == nil ? TextosZona02c.t("respaldo.conservar-actuales") : etiquetaModo,
                 tieneCambios: documento.coleccionesX != nil),
            fila(.perfilesInferencia,
                 enCopia: documento.perfilesInferencia?.count ?? 0,
                 actual: actual.perfilesInferencia.count,
                 integridad: documento.perfilesInferencia == nil ? TextosZona02c.t("respaldo.ausente") : etiquetaIntegridad,
                 accion: documento.perfilesInferencia == nil ? TextosZona02c.t("respaldo.conservar-actuales") : etiquetaModo,
                 tieneCambios: documento.perfilesInferencia != nil),
            fila(.recetasModelos,
                 enCopia: documento.recetasModelos?.count ?? 0,
                 actual: actual.recetasModelos.count,
                 integridad: documento.recetasModelos == nil ? TextosZona02c.t("respaldo.ausente") : etiquetaIntegridad,
                 accion: documento.recetasModelos == nil ? TextosZona02c.t("respaldo.conservar-actuales") : etiquetaModo,
                 tieneCambios: documento.recetasModelos != nil),
            fila(.cuentasReferencia,
                 enCopia: cuentasDocumento,
                 actual: cuentasActuales,
                 integridad: TextosZona02c.t("respaldo.sin-claves"),
                 accion: cuentasDocumento > 0 ? TextosZona02c.t("respaldo.revincular-manualmente") : TextosZona02c.t("respaldo.ninguna"),
                 tieneCambios: false),
        ]
    }

    // MARK: - Escritura atómica privada (0600)

    private func escribirAtomicoPrivado(_ datos: Data, en destino: URL) throws {
        let fm = FileManager.default
        var esDir: ObjCBool = false
        if fm.fileExists(atPath: destino.path, isDirectory: &esDir), esDir.boolValue {
            throw CocoaError(.fileWriteNoPermission)
        }
        let carpeta = destino.deletingLastPathComponent()
        try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let temporal = carpeta.appendingPathComponent(".\(destino.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temporal.path, contents: datos, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            if fm.fileExists(atPath: destino.path) {
                _ = try fm.replaceItemAt(destino, withItemAt: temporal)
            } else {
                try fm.moveItem(at: temporal, to: destino)
            }
        } catch {
            try? fm.removeItem(at: temporal)
            throw error
        }
    }
}

/// Las imágenes pegadas que trae una copia, según van haciendo falta. La copia pudo escribirla cualquiera: solo entra lo que de
/// verdad es una imagen, y su nombre de archivo lo pone Brida.
private struct ImagenesDeUnaCopia {
    private let datos: [UUID: Data]
    private let carpeta: ImagenesPegadasChat
    private var puestas: [UUID: URL] = [:]

    init(_ imagenes: [ImagenPegadaRespaldo], en carpeta: ImagenesPegadasChat) {
        datos = Dictionary(imagenes.map { ($0.id, $0.datos) }, uniquingKeysWith: { primera, _ in primera })
        self.carpeta = carpeta
    }

    /// Las que ya están en este Mac se quedan como están.
    mutating func poner(en conversacion: inout ConversacionVLM) throws {
        guard !datos.isEmpty else { return }
        for indice in conversacion.mensajes.indices {
            var puso = try poner(en: &conversacion.mensajes[indice])
            if var versiones = conversacion.mensajes[indice].versiones {
                for otra in versiones.otras.indices {
                    for mensaje in versiones.otras[otra].indices where try poner(en: &versiones.otras[otra][mensaje]) { puso = true }
                }
                conversacion.mensajes[indice].versiones = versiones
            }
            if puso { conversacion.leyoDeFuera = true }
        }
    }

    private mutating func poner(en mensaje: inout MensajeConversacionVLM) throws -> Bool {
        var puso = false
        for (indice, imagen) in mensaje.imagenes.enumerated()
        where imagen.ruta.isEmpty || !FileManager.default.fileExists(atPath: imagen.ruta) {
            guard let suyos = datos[imagen.id] else { continue }
            let archivo: URL
            if let puesta = puestas[imagen.id] { archivo = puesta } else {
                do { archivo = try carpeta.restaurar(suyos, nombre: TextosZona02a.t("chat.pegado.imagen")) }
                catch is ErrorImagenPegada { continue }
                puestas[imagen.id] = archivo
            }
            mensaje.imagenes[indice] = ReferenciaImagenConversacionVLM(
                id: imagen.id, ruta: archivo.path, nombre: imagen.nombre, mime: archivo.pathExtension == "png" ? "image/png" : "image/jpeg")
            puso = true
        }
        return puso
    }
}
