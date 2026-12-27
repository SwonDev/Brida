//
//  RespaldoCompletoBrida.swift — copia de seguridad completa y verificable
//
//  Extiende la copia al esquema v2, con verificación criptográfica SHA-256 por
//  sección y total. Cubre ajustes extendidos, conversaciones del Asistente (sin
//  rutas ni bookmarks locales), colecciones de X, perfiles de inferencia,
//  recetas de modelos y referencia de cuentas a volver a vincular (nunca
//  credenciales). Nunca incluye ni modifica pesos de modelos (alcance).
//

import CryptoKit
import Darwin
import Foundation

/// Ajustes adicionales de la app fuera de `PreferenciasExportadas`.
public struct AjustesExtendidosExportados: Codable, Sendable, Equatable {
    public var miraNavegacion: Bool
    public var avisosActivados: Bool
    public var sonidosInterfaz: Bool
    public var guardarSiempreGeneraciones: Bool
    public var contenidoAdultos: Bool
    public var difuminarAdultos: Bool
    public var prometheusArchivo: Bool
    /// Atajos reasignados. Opcional: una copia anterior no lo trae y sigue verificando.
    public var atajosPersonalizados: [String: AsignacionAtajo]?
    /// Tipos de aviso apagados y si los chats se publican en Spotlight. Opcionales por lo mismo.
    public var avisosApagados: [String]?
    public var indexarChatsSpotlight: Bool?
    /// Si las conversaciones nuevas empiezan con las herramientas de Brida.
    public var chatConHerramientas: Bool?
    /// Cuánto se mueve Brida. Opcional: una copia anterior no lo trae.
    public var movimiento: String?

    public init(
        miraNavegacion: Bool = true,
        avisosActivados: Bool = false,
        sonidosInterfaz: Bool = false,
        guardarSiempreGeneraciones: Bool = false,
        contenidoAdultos: Bool = true,
        difuminarAdultos: Bool = false,
        prometheusArchivo: Bool = false,
        atajosPersonalizados: [String: AsignacionAtajo]? = nil,
        avisosApagados: [String]? = nil,
        indexarChatsSpotlight: Bool? = nil,
        chatConHerramientas: Bool? = nil,
        movimiento: String? = nil
    ) {
        self.miraNavegacion = miraNavegacion
        self.avisosActivados = avisosActivados
        self.sonidosInterfaz = sonidosInterfaz
        self.guardarSiempreGeneraciones = guardarSiempreGeneraciones
        self.contenidoAdultos = contenidoAdultos
        self.difuminarAdultos = difuminarAdultos
        self.prometheusArchivo = prometheusArchivo
        self.atajosPersonalizados = atajosPersonalizados
        self.avisosApagados = avisosApagados
        self.indexarChatsSpotlight = indexarChatsSpotlight
        self.chatConHerramientas = chatConHerramientas
        self.movimiento = movimiento
    }
}

/// Referencia saneada de una imagen adjunta en una conversación.
/// Jamás incluye rutas del sistema de archivos ni security-scoped bookmarks.
public struct ImagenConversacionRespaldo: Codable, Sendable, Equatable {
    public var nombre: String
    public var mime: String

    public init(nombre: String, mime: String) {
        self.nombre = nombre
        self.mime = mime
    }
}

/// Métricas planas de una respuesta del Asistente.
public struct MetricasMensajeRespaldo: Codable, Sendable, Equatable {
    public var ttftMs: Double?
    public var tokPorSegundo: Double?
    public var tokensSalida: Int?
    public var memoriaGib: Double?

    public init(
        ttftMs: Double? = nil,
        tokPorSegundo: Double? = nil,
        tokensSalida: Int? = nil,
        memoriaGib: Double? = nil
    ) {
        self.ttftMs = ttftMs
        self.tokPorSegundo = tokPorSegundo
        self.tokensSalida = tokensSalida
        self.memoriaGib = memoriaGib
    }
}

/// Mensaje serializado de una conversación del Asistente.
public struct MensajeConversacionRespaldo: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var rol: String
    public var texto: String
    public var creado: Date
    public var imagenes: [ImagenConversacionRespaldo]
    public var razonamiento: String?
    public var truncado: Bool
    public var metricas: MetricasMensajeRespaldo?
    public var detenido: Bool
    /// Ausente en las copias anteriores a la búsqueda en Internet.
    public var busqueda: BusquedaRespuesta?
    /// Ausente en las copias anteriores a la v4.
    public var extras: ExtrasMensajeRespaldo?

    public init(
        id: UUID = UUID(),
        rol: String,
        texto: String,
        creado: Date = .now,
        imagenes: [ImagenConversacionRespaldo] = [],
        razonamiento: String? = nil,
        truncado: Bool = false,
        metricas: MetricasMensajeRespaldo? = nil,
        detenido: Bool = false,
        busqueda: BusquedaRespuesta? = nil,
        extras: ExtrasMensajeRespaldo? = nil
    ) {
        self.id = id
        self.rol = rol
        self.texto = texto
        self.creado = creado
        self.imagenes = imagenes
        self.razonamiento = razonamiento
        self.truncado = truncado
        self.metricas = metricas
        self.detenido = detenido
        self.busqueda = busqueda
        self.extras = extras
    }
}

/// Metadatos portables de una carpeta del historial. Conserva su identidad para
/// que las conversaciones restauradas mantengan una carpeta válida.
public struct CarpetaConversacionesRespaldoBrida: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var nombre: String
    public var creada: Date
    public var actualizada: Date

    public init(id: UUID, nombre: String, creada: Date, actualizada: Date) {
        self.id = id
        self.nombre = nombre
        self.creada = creada
        self.actualizada = actualizada
    }

    public var esValida: Bool {
        !nombre.isEmpty && nombre.count <= 64
            && nombre == nombre.trimmingCharacters(in: .whitespacesAndNewlines)
            && !nombre.contains("/") && !nombre.contains("\\")
            && !nombre.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}

/// Conversación completa del Asistente preparada para respaldo portable.
public struct ConversacionRespaldoBrida: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var titulo: String
    public var tituloManual: Bool
    public var creada: Date
    public var actualizada: Date
    public var modelo: String
    public var razonamiento: String
    public var mensajes: [MensajeConversacionRespaldo]
    public var fijada: Bool
    public var carpetaID: UUID?
    public var harness: String?
    /// Ausente en las copias anteriores a la v4.
    public var extras: ExtrasConversacionRespaldo?

    public init(
        id: UUID = UUID(),
        titulo: String,
        tituloManual: Bool = false,
        creada: Date = .now,
        actualizada: Date = .now,
        modelo: String,
        razonamiento: String = "off",
        mensajes: [MensajeConversacionRespaldo] = [],
        fijada: Bool = false,
        carpetaID: UUID? = nil,
        harness: String? = nil,
        extras: ExtrasConversacionRespaldo? = nil
    ) {
        self.id = id
        self.titulo = titulo
        self.tituloManual = tituloManual
        self.creada = creada
        self.actualizada = actualizada
        self.modelo = modelo
        self.razonamiento = razonamiento
        self.mensajes = mensajes
        self.fijada = fijada
        self.carpetaID = carpetaID
        self.harness = harness
        self.extras = extras
    }
}

/// Perfil de inferencia por modelo. Todos los rangos numéricos y longitudes se validan
/// antes de aceptar una importación.
public struct PerfilInferenciaRespaldo: Codable, Sendable, Equatable, Identifiable {
    public var id: String { modeloId }
    public var modeloId: String
    public var motor: String?
    public var preset: String?
    public var temperatura: Double?
    public var topP: Double?
    public var topK: Int?
    public var penalizacionRepeticion: Double?
    public var contexto: Int?
    public var maxTokens: Int?
    public var promptSistema: String?
    public var plantillaChat: String?
    /// El perfil tal como lo guarda el servicio. Ausente en las copias anteriores a la v4.
    public var completo: PerfilInferenciaBrida?
    public var activo: Bool?

    public enum CodingKeys: String, CodingKey {
        case modeloId = "modelo_id"
        case motor, preset, temperatura
        case topP = "top_p"
        case topK = "top_k"
        case penalizacionRepeticion = "penalizacion_repeticion"
        case contexto
        case maxTokens = "max_tokens"
        case promptSistema = "prompt_sistema"
        case plantillaChat = "plantilla_chat"
        case completo, activo
    }

    public init(
        modeloId: String,
        motor: String? = nil,
        preset: String? = nil,
        temperatura: Double? = nil,
        topP: Double? = nil,
        topK: Int? = nil,
        penalizacionRepeticion: Double? = nil,
        contexto: Int? = nil,
        maxTokens: Int? = nil,
        promptSistema: String? = nil,
        plantillaChat: String? = nil,
        completo: PerfilInferenciaBrida? = nil,
        activo: Bool? = nil
    ) {
        self.modeloId = modeloId
        self.motor = motor
        self.preset = preset
        self.temperatura = temperatura
        self.topP = topP
        self.topK = topK
        self.penalizacionRepeticion = penalizacionRepeticion
        self.contexto = contexto
        self.maxTokens = maxTokens
        self.promptSistema = promptSistema
        self.plantillaChat = plantillaChat
        self.completo = completo
        self.activo = activo
    }

    public var esValido: Bool {
        let idLimpio = modeloId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idLimpio.isEmpty, idLimpio.count <= 200,
              !idLimpio.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return false }
        if let motor, motor.count > 80 { return false }
        if let preset, preset.count > 64 { return false }
        if let temperatura, !(temperatura.isFinite && (0.0...2.0).contains(temperatura)) { return false }
        if let topP, !(topP.isFinite && (0.0...1.0).contains(topP)) { return false }
        if let topK, !(0...512).contains(topK) { return false }
        if let rep = penalizacionRepeticion, !(rep.isFinite && (0.5...2.5).contains(rep)) { return false }
        if let contexto, !(128...2_000_000).contains(contexto) { return false }
        if let maxTokens, !(1...2_000_000).contains(maxTokens) { return false }
        if let promptSistema, promptSistema.count > 32_768 { return false }
        if let plantillaChat, plantillaChat.count > 32_768 { return false }
        return true
    }
}

/// Receta de configuración local de un modelo (motor, contexto, razonamiento y retención).
/// Nunca contiene pesos ni rutas absolutas del disco.
public struct RecetaModeloRespaldo: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var nombre: String?
    public var motorElegido: String?
    public var motorEfectivo: String?
    public var contexto: Int?
    public var razonamiento: String?
    public var razonamientoForzar: Bool?
    public var vision: Bool?
    public var ttlS: Int?
    public var mantener: Bool?
    public var precarga: String?
    public var origenRetencion: String?

    public enum CodingKeys: String, CodingKey {
        case id, nombre, contexto, razonamiento, vision, mantener, precarga
        case motorElegido = "motor_elegido"
        case motorEfectivo = "motor_efectivo"
        case razonamientoForzar = "razonamiento_forzar"
        case ttlS = "ttl_s"
        case origenRetencion = "origen_retencion"
    }

    public init(
        id: String,
        nombre: String? = nil,
        motorElegido: String? = nil,
        motorEfectivo: String? = nil,
        contexto: Int? = nil,
        razonamiento: String? = nil,
        razonamientoForzar: Bool? = nil,
        vision: Bool? = nil,
        ttlS: Int? = nil,
        mantener: Bool? = nil,
        precarga: String? = nil,
        origenRetencion: String? = nil
    ) {
        self.id = id
        self.nombre = nombre
        self.motorElegido = motorElegido
        self.motorEfectivo = motorEfectivo
        self.contexto = contexto
        self.razonamiento = razonamiento
        self.razonamientoForzar = razonamientoForzar
        self.vision = vision
        self.ttlS = ttlS
        self.mantener = mantener
        self.precarga = precarga
        self.origenRetencion = origenRetencion
    }

    /// Sin los valores que harían ilegible la copia entera.
    var saneada: RecetaModeloRespaldo {
        var receta = self
        if let contexto, !Self.contextos.contains(contexto) { receta.contexto = nil }
        if let ttlS, !Self.ttl.contains(ttlS) { receta.ttlS = nil }
        return receta
    }

    private static let contextos = 128...2_000_000
    private static let ttl = 0...86_400 * 30

    public var esValida: Bool {
        let idLimpio = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idLimpio.isEmpty, idLimpio.count <= 200,
              !idLimpio.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return false }
        if let contexto, !Self.contextos.contains(contexto) { return false }
        if let ttlS, !Self.ttl.contains(ttlS) { return false }
        return true
    }
}

/// Referencia no sensible de una cuenta vinculada en el origen.
/// Las claves y tokens NUNCA se exportan; al importar se muestra qué cuentas hay que volver a vincular.
public struct CuentaReferenciaRespaldo: Codable, Sendable, Equatable, Identifiable {
    public var id: String { proveedor }
    public var proveedor: String
    public var etiqueta: String
    public var vinculada: Bool
    public var usuario: String?

    public init(proveedor: String, etiqueta: String, vinculada: Bool, usuario: String? = nil) {
        self.proveedor = proveedor
        self.etiqueta = etiqueta
        self.vinculada = vinculada
        self.usuario = usuario
    }
}

/// Secciones que componen una copia completa de Brida.
public enum SeccionRespaldoBrida: String, CaseIterable, Codable, Sendable, Identifiable {
    case ajustes
    case manifiesto
    case favoritos
    case conversaciones
    case coleccionesX = "colecciones_x"
    case perfilesInferencia = "perfiles_inferencia"
    case recetasModelos = "recetas_modelos"
    case cuentasReferencia = "cuentas_referencia"
    /// Solo viajan si el documento las incluye; las copias anteriores no las tienen.
    case memoriaAsistente = "memoria_asistente"
    case personasAsistente = "personas_asistente"

    public var id: String { rawValue }

    /// Secciones que se añadieron después del esquema v2: su huella solo cuenta si viajan.
    public var esOpcionalTardia: Bool {
        switch self {
        case .memoriaAsistente, .personasAsistente: return true
        default: return false
        }
    }

    public var titulo: String {
        switch self {
        case .ajustes: return TextosZona02e.t("core.respaldo-completo-brida.ajustes-preferencias")
        case .manifiesto: return TextosZona02e.t("core.respaldo-completo-brida.manifiesto-modelos")
        case .favoritos: return TextosZona02e.t("core.respaldo-completo-brida.favoritos-colecciones")
        case .conversaciones: return TextosZona02e.t("core.respaldo-completo-brida.conversaciones-asistente")
        case .coleccionesX: return TextosZona02e.t("core.respaldo-completo-brida.colecciones-x")
        case .perfilesInferencia: return TextosZona02e.t("core.respaldo-completo-brida.perfiles-inferencia")
        case .recetasModelos: return TextosZona02e.t("core.respaldo-completo-brida.recetas-modelos")
        case .cuentasReferencia: return TextosZona02e.t("core.respaldo-completo-brida.cuentas-solo-referencia")
        case .memoriaAsistente: return TextosZona02e.t("core.respaldo-completo-brida.memoria-asistente")
        case .personasAsistente: return TextosZona02e.t("core.respaldo-completo-brida.personas-asistente")
        }
    }

    public var alcance: String {
        switch self {
        case .ajustes: return TextosZona02e.t("core.respaldo-completo-brida.tema-fondo-texto-filtros-avisos-prometheus")
        case .manifiesto: return TextosZona02e.t("core.respaldo-completo-brida.identidad-hash-modelos-nunca-pesos")
        case .favoritos: return TextosZona02e.t("core.respaldo-completo-brida.modelos-guardados-colecciones-locales")
        case .conversaciones: return TextosZona02e.t("core.respaldo-completo-brida.historial-texto-sin-rutas-ni-copias")
        case .coleccionesX: return TextosZona02e.t("core.respaldo-completo-brida.publicaciones-e-hilos-guardados-sin-sesion")
        case .perfilesInferencia: return TextosZona02e.t("core.respaldo-completo-brida.parametros-muestreo-prompts-por-modelo")
        case .recetasModelos: return TextosZona02e.t("core.respaldo-completo-brida.motor-contexto-razonamiento-retencion")
        case .cuentasReferencia: return TextosZona02e.t("core.respaldo-completo-brida.solo-aviso-cuentas-revincular-sin-claves")
        case .memoriaAsistente: return TextosZona02e.t("core.respaldo-completo-brida.datos-has-pedido-recordar-con-origen")
        case .personasAsistente: return TextosZona02e.t("core.respaldo-completo-brida.nombre-instrucciones-modelo-cada-persona")
        }
    }
}

/// Huella SHA-256 verificable de una sección del respaldo.
public struct HuellaSeccionRespaldo: Codable, Sendable, Equatable, Identifiable {
    public var id: String { seccion }
    public var seccion: String
    public var elementos: Int
    public var sha256: String

    public init(seccion: String, elementos: Int, sha256: String) {
        self.seccion = seccion
        self.elementos = elementos
        self.sha256 = sha256
    }
}

/// Manifiesto de integridad criptográfica del archivo de copia de seguridad.
public struct IntegridadRespaldoBrida: Codable, Sendable, Equatable {
    public static let algoritmoSHA256 = "sha256"

    public var algoritmo: String
    public var esquemaVersion: Int
    public var secciones: [HuellaSeccionRespaldo]
    public var sha256Total: String

    public enum CodingKeys: String, CodingKey {
        case algoritmo, secciones
        case esquemaVersion = "esquema_version"
        case sha256Total = "sha256_total"
    }

    public init(
        algoritmo: String = Self.algoritmoSHA256,
        esquemaVersion: Int = DocumentoBrida.versionCompleta,
        secciones: [HuellaSeccionRespaldo],
        sha256Total: String
    ) {
        self.algoritmo = algoritmo
        self.esquemaVersion = esquemaVersion
        self.secciones = secciones
        self.sha256Total = sha256Total
    }
}

/// Estrategia al restaurar secciones con datos existentes.
public enum ModoRestauracionBrida: String, CaseIterable, Sendable {
    case fusionar
    case sustituir

    public var titulo: String {
        switch self {
        case .fusionar: return "Fusionar"
        case .sustituir: return TextosZona02e.t("core.respaldo-completo-brida.sustituir")
        }
    }
}

/// Fila del resumen de vista previa antes de confirmar una importación.
public struct ResumenSeccionRespaldo: Identifiable, Sendable, Equatable {
    public let seccion: SeccionRespaldoBrida
    public let enCopia: Int
    public let actual: Int
    public let integridad: String
    public let accion: String
    public let tieneCambios: Bool
    /// Bytes que ocupa la sección dentro del paquete; 0 si no viaja.
    public let bytes: Int
    /// Si la sección está incluida en el paquete leído (siempre true sin metadatos).
    public let incluida: Bool

    public var id: SeccionRespaldoBrida { seccion }

    /// Diferencia de elementos entre lo que trae la copia y lo que hay aquí.
    public var delta: Int { enCopia - actual }

    public init(
        seccion: SeccionRespaldoBrida,
        enCopia: Int,
        actual: Int,
        integridad: String,
        accion: String,
        tieneCambios: Bool,
        bytes: Int = 0,
        incluida: Bool = true
    ) {
        self.seccion = seccion
        self.enCopia = enCopia
        self.actual = actual
        self.integridad = integridad
        self.accion = accion
        self.tieneCambios = tieneCambios
        self.bytes = bytes
        self.incluida = incluida
    }
}

// MARK: - Integridad, fusión y escritura segura

extension ExportadorBrida {
    /// Codificador canónico (claves ordenadas, fechas en segundos desde 1970 para
    /// determinismo bit a bit entre ejecuciones y plataformas).
    public static func codificadorCanonico() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    /// Decodificador compatible con el formato canónico.
    public static func decodificadorCanonico() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    /// SHA-256 hexadecimal en minúsculas de unos bytes.
    public static func sha256Hex(_ datos: Data) -> String {
        SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
    }

    /// Construye un `DocumentoBrida` completo con su manifiesto de integridad SHA-256 calculado. Lo que haría que la copia no
    /// se pudiera volver a leer se arregla aquí: una conversación cuya carpeta ya no existe queda sin carpeta.
    public static func construirDocumentoCompleto(
        generado: String,
        preferencias: PreferenciasExportadas,
        ajustesExtendidos: AjustesExtendidosExportados,
        manifiesto: [ModeloManifiesto],
        sinOrigen: [ModeloSinOrigenManifiesto]? = nil,
        favoritos: EstadoFavoritos,
        conversaciones: [ConversacionRespaldoBrida],
        carpetasConversaciones: [CarpetaConversacionesRespaldoBrida] = [],
        imagenesConversaciones: [ImagenPegadaRespaldo] = [],
        coleccionesX: [ElementoX],
        categoriasX: [CategoriaX]? = nil,
        perfilesInferencia: [PerfilInferenciaRespaldo],
        recetasModelos: [RecetaModeloRespaldo],
        cuentasReferencia: [CuentaReferenciaRespaldo],
        memoriaAsistente: [HechoAsistente]? = nil,
        personasAsistente: [PersonaAsistente]? = nil
    ) throws -> DocumentoBrida {
        let carpetas = Set(carpetasConversaciones.map(\.id))
        let conversaciones = conversaciones.map { original in
            var conversacion = original
            conversacion.carpetaID = original.carpetaID.flatMap { carpetas.contains($0) ? $0 : nil }
            return conversacion
        }
        var doc = DocumentoBrida(
            tipo: DocumentoBrida.tipo,
            version: !imagenesConversaciones.isEmpty ? DocumentoBrida.versionConImagenes
                : categoriasX == nil ? DocumentoBrida.versionCompleta : DocumentoBrida.versionConCategoriasX,
            generado: generado,
            preferencias: preferencias,
            manifiesto: manifiesto,
            favoritos: favoritos,
            sinOrigen: sinOrigen,
            ajustesExtendidos: ajustesExtendidos,
            conversaciones: conversaciones,
            carpetasConversaciones: carpetasConversaciones,
            coleccionesX: coleccionesX,
            categoriasX: categoriasX,
            perfilesInferencia: perfilesInferencia,
            recetasModelos: recetasModelos.map(\.saneada).filter(\.esValida),
            cuentasReferencia: cuentasReferencia,
            memoriaAsistente: memoriaAsistente,
            personasAsistente: personasAsistente,
            integridad: nil
        )
        doc.imagenesConversaciones = imagenesConversaciones.isEmpty ? nil : imagenesConversaciones
        doc.integridad = try calcularIntegridad(de: doc)
        return doc
    }

    /// Calcula las huellas SHA-256 por sección y la huella global del documento.
    /// Las secciones y su orden salen de `datosPorSeccion`, la misma fuente que
    /// usa el paquete selectivo para medir bytes y elementos.
    /// Lanza si una sección o el manifiesto de huellas no se pueden codificar:
    /// una copia sin huellas no se presenta como completa.
    public static func calcularIntegridad(de documento: DocumentoBrida) throws -> IntegridadRespaldoBrida {
        let codificador = codificadorCanonico()
        let medida = try datosPorSeccion(de: documento)
        let huellas: [HuellaSeccionRespaldo] = SeccionRespaldoBrida.allCases.filter { seccion in
            !seccion.esOpcionalTardia || medida[seccion] != nil
        }.map { seccion in
            let bloque = medida[seccion]
            return HuellaSeccionRespaldo(
                seccion: seccion.rawValue,
                elementos: bloque?.elementos ?? 0,
                sha256: sha256Hex(bloque?.datos ?? Data())
            )
        }
        let datosHuellas: Data
        do {
            datosHuellas = try codificador.encode(huellas)
        } catch {
            throw ErrorExportacionBrida.seccionNoCodificada(TextosZona02e.t("core.respaldo-completo-brida.manifiesto-integridad"))
        }
        return IntegridadRespaldoBrida(
            algoritmo: IntegridadRespaldoBrida.algoritmoSHA256,
            esquemaVersion: documento.version,
            secciones: huellas,
            sha256Total: sha256Hex(datosHuellas)
        )
    }

    /// Verifica el manifiesto SHA-256 y conserva la lectura de copias completas v2.
    public static func verificarIntegridad(_ documento: DocumentoBrida) -> Result<Void, ErrorImportacionBrida> {
        if documento.version < DocumentoBrida.versionCompletaAnterior {
            if documento.version == DocumentoBrida.version && !documento.tieneSeccionesG6 {
                return .success(())
            }
            return .failure(.integridadInvalida(TextosZona02e.t("core.respaldo-completo-brida.esquema-v-con-secciones-v2-sin", documento.version)))
        }
        guard let declarada = documento.integridad else {
            return .failure(.integridadInvalida(TextosZona02e.t("core.respaldo-completo-brida.falta-manifiesto-integridad")))
        }
        guard declarada.algoritmo == IntegridadRespaldoBrida.algoritmoSHA256,
              declarada.esquemaVersion == documento.version else {
            return .failure(.integridadInvalida(TextosZona02e.t("core.respaldo-completo-brida.algoritmo-o-version-integridad-no-validos")))
        }
        let calculada: IntegridadRespaldoBrida
        do {
            calculada = try calcularIntegridad(de: documento)
        } catch {
            return .failure(.integridadInvalida(TextosZona02e.t("core.respaldo-completo-brida.no-pudo-recalcular-manifiesto")))
        }
        guard declarada.secciones.count == calculada.secciones.count else {
            return .failure(.integridadInvalida(TextosZona02e.t("core.respaldo-completo-brida.faltan-secciones-manifiesto")))
        }
        for (esperada, real) in zip(calculada.secciones, declarada.secciones) {
            if esperada.seccion != real.seccion || esperada.sha256 != real.sha256 || esperada.elementos != real.elementos {
                return .failure(.integridadInvalida(esperada.seccion))
            }
        }
        guard declarada.sha256Total == calculada.sha256Total else {
            return .failure(.integridadInvalida(TextosZona02e.t("core.respaldo-completo-brida.huella-total")))
        }
        return .success(())
    }

    /// Los bytes de una copia que se ha comprobado que se puede volver a leer. Se llama antes de escribirla y, sobre todo,
    /// antes de podar las anteriores.
    public static func codificarComprobada(_ documento: DocumentoBrida) -> Result<Data, ErrorImportacionBrida> {
        guard let datos = documento.codificada() else {
            return .failure(.integridadInvalida(TextosZona02e.t("core.respaldo-completo-brida.manifiesto-integridad")))
        }
        return importar(datos).map { _ in datos }
    }

    // MARK: - Fusión pura por sección

    /// Fusiona conversaciones por `id`: conserva todas las locales y añade las importadas;
    /// si coinciden en `id`, gana la que tenga más mensajes o fecha `actualizada` más reciente.
    public static func fusionarConversaciones(
        locales: [ConversacionRespaldoBrida],
        importadas: [ConversacionRespaldoBrida]
    ) -> [ConversacionRespaldoBrida] {
        var mapa = Dictionary(
            locales.map { ($0.id, $0) },
            uniquingKeysWith: { actual, entrante in
                if entrante.actualizada > actual.actualizada
                    || (entrante.actualizada == actual.actualizada && entrante.mensajes.count > actual.mensajes.count) {
                    return entrante
                }
                return actual
            }
        )
        for entrante in importadas {
            if let existente = mapa[entrante.id] {
                if entrante.actualizada > existente.actualizada
                    || (entrante.actualizada == existente.actualizada && entrante.mensajes.count > existente.mensajes.count) {
                    mapa[entrante.id] = entrante
                }
            } else {
                mapa[entrante.id] = entrante
            }
        }
        return mapa.values.sorted {
            if $0.fijada != $1.fijada { return $0.fijada }
            return $0.actualizada > $1.actualizada
        }
    }

    /// Fusiona colecciones de X deduplicando por publicación y combinando respuestas nuevas.
    public static func fusionarColeccionesX(
        locales: [ElementoX],
        importadas: [ElementoX]
    ) -> [ElementoX] {
        var resultado = locales
        var indicePorRaiz: [String: Int] = [:]
        for (i, item) in resultado.enumerated() {
            indicePorRaiz[item.raiz.identificador] = i
        }
        for entrante in importadas {
            if let idx = indicePorRaiz[entrante.raiz.identificador] {
                let actual = resultado[idx]
                let publicaciones = AlmacenColeccionesX.sinRepetir(actual.publicaciones + entrante.publicaciones)
                // Gana lo local, salvo que solo la copia tenga el resumen o la colección que eligió la persona.
                let soloLaCopiaLeida = actual.marcador?.resumen == nil && entrante.marcador?.resumen != nil
                var marcador = soloLaCopiaLeida ? entrante.marcador : actual.marcador ?? entrante.marcador
                marcador?.nota = actual.marcador?.nota ?? entrante.marcador?.nota
                let coleccion = ColeccionX.esPorOmision(actual.coleccion) ? entrante.coleccion : actual.coleccion
                if publicaciones != actual.publicaciones || marcador != actual.marcador || coleccion != actual.coleccion {
                    resultado[idx] = ElementoX(
                        id: actual.id,
                        clave: publicaciones[0].urlCanonica,
                        coleccion: coleccion,
                        raiz: publicaciones[0],
                        respuestas: Array(publicaciones.dropFirst()),
                        procedencia: actual.procedencia,
                        marcador: marcador
                    )
                }
            } else {
                indicePorRaiz[entrante.raiz.identificador] = resultado.count
                resultado.append(entrante)
            }
        }
        return resultado
    }

    /// Fusiona perfiles de inferencia por `modeloId`: conserva los locales y agrega los ausentes.
    public static func fusionarPerfiles(
        locales: [PerfilInferenciaRespaldo],
        importados: [PerfilInferenciaRespaldo]
    ) -> [PerfilInferenciaRespaldo] {
        var mapa = Dictionary(locales.map { ($0.modeloId, $0) }, uniquingKeysWith: { actual, _ in actual })
        for perfil in importados where mapa[perfil.modeloId] == nil {
            mapa[perfil.modeloId] = perfil
        }
        return mapa.values.sorted { $0.modeloId < $1.modeloId }
    }

    /// Fusiona recetas de modelos por `id`: conserva las locales y agrega las ausentes.
    public static func fusionarRecetas(
        locales: [RecetaModeloRespaldo],
        importadas: [RecetaModeloRespaldo]
    ) -> [RecetaModeloRespaldo] {
        var mapa = Dictionary(locales.map { ($0.id, $0) }, uniquingKeysWith: { actual, _ in actual })
        for receta in importadas where mapa[receta.id] == nil {
            mapa[receta.id] = receta
        }
        return mapa.values.sorted { $0.id < $1.id }
    }

    // MARK: - Validación de colecciones de X (política de origen)

    /// Revalida una publicación de X importada contra `PoliticaOrigenX` y `URLCanonicaX`.
    public static func esPublicacionXValida(_ pub: PublicacionX) -> Bool {
        guard let url = URL(string: pub.urlCanonica),
              let esquema = url.scheme?.lowercased(),
              let host = url.host,
              PoliticaOrigenX.aceptaMensaje(host: host, esquema: esquema, marcoPrincipal: true, permiteMuestraLocal: false),
              let tweet = URLCanonicaX.tweet(de: pub.urlCanonica),
              URLCanonicaX.clave(tweet) == pub.urlCanonica,
              pub.usuario.lowercased() == tweet.usuario.lowercased(),
              pub.identificador == tweet.identificador else {
            return false
        }
        guard pub.texto.count <= ValidadorCapturaX.maximoTexto,
              pub.medios.count <= ValidadorCapturaX.maximoMedios,
              pub.enlaces.count <= ValidadorCapturaX.maximoEnlaces else {
            return false
        }
        guard pub.cita?.esValida ?? true else { return false }
        guard pub.medios.allSatisfy({ $0.scheme?.lowercased() == "https" }) else { return false }
        guard pub.enlaces.allSatisfy({ enlace in
            guard let s = enlace.url.scheme?.lowercased(), s == "https" || s == "http",
                  let h = enlace.url.host, !h.isEmpty else { return false }
            return true
        }) else { return false }
        return true
    }

    /// Revalida un `ElementoX` importado: clave canónica coherente con la raíz, política de origen HTTPS de X
    /// en raíz, respuestas y página de procedencia.
    public static func esElementoXValido(_ elemento: ElementoX) -> Bool {
        guard esPublicacionXValida(elemento.raiz),
              elemento.clave == elemento.raiz.urlCanonica else {
            return false
        }
        let col = elemento.coleccion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !col.isEmpty, col.count <= 100,
              !col.unicodeScalars.contains(where: { $0.value < 0x20 }) else {
            return false
        }
        // Un marcador importado llega de una copia de seguridad: se revalida como cualquier dato externo.
        guard elemento.marcador.map(\.esValido) ?? true else { return false }
        guard elemento.respuestas.count <= ValidadorCapturaX.maximoRespuestas,
              elemento.respuestas.allSatisfy(esPublicacionXValida) else {
            return false
        }
        guard let origenURL = URL(string: elemento.procedencia.paginaOrigen),
              let esquema = origenURL.scheme?.lowercased(),
              let host = origenURL.host,
              PoliticaOrigenX.aceptaMensaje(host: host, esquema: esquema, marcoPrincipal: true, permiteMuestraLocal: false) else {
            return false
        }
        return true
    }

    /// Revalida una lista de colecciones de X, descartando y contando las entradas inválidas.
    public static func filtrarColeccionesXValidas(_ elementos: [ElementoX]) -> (validos: [ElementoX], descartados: Int) {
        let validos = elementos.filter(esElementoXValido)
        return (validos, elementos.count - validos.count)
    }

    // MARK: - Destino de exportación seguro (NSOpenPanel)

    /// Normaliza los alias estándar de raíz en macOS (`/var` → `/private/var`, `/tmp` → `/private/tmp`)
    /// para detectar enlaces simbólicos reales en cualquier componente padre de la ruta.
    private static func rutaCanonizadaSinAliasSistema(_ ruta: String) -> String {
        if ruta == "/var" || ruta.hasPrefix("/var/") {
            return "/private" + ruta
        }
        if ruta == "/tmp" || ruta.hasPrefix("/tmp/") {
            return "/private" + ruta
        }
        return ruta
    }

    /// Valida que la carpeta elegida por el usuario sea un directorio real, sin enlaces simbólicos
    /// ni en el destino ni en toda su ruta padre, y fuera de ubicaciones de sistema y `~/Library`.
    /// `permitirDentroDe` abre una sola excepción para el contenedor propio de la app
    /// (Application Support), que es una ubicación legítima de datos y no de exportación.
    public static func validarDestinoExportacion(
        _ carpeta: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        permitirDentroDe: URL? = nil
    ) -> Result<URL, ErrorImportacionBrida> {
        guard carpeta.isFileURL else {
            return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.destino-no-es-carpeta-local")))
        }
        let estandar = carpeta.standardizedFileURL
        let resuelta = estandar.resolvingSymlinksInPath().standardizedFileURL
        let rutaEstandar = estandar.path
        let rutaResuelta = resuelta.path

        var statElegido = Darwin.stat()
        guard Darwin.lstat(rutaEstandar, &statElegido) == 0 else {
            return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.carpeta-elegida-no-existe-o-no")))
        }
        guard (statElegido.st_mode & S_IFMT) == S_IFDIR else {
            return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.destino-debe-ser-carpeta-real-no")))
        }

        // Comprueba que toda la ruta padre resuelta coincide con el destino elegido (sin symlinks intermedios).
        guard rutaCanonizadaSinAliasSistema(rutaEstandar) == rutaCanonizadaSinAliasSistema(rutaResuelta) else {
            return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.ruta-elegida-atraviesa-enlace-simbolico-no")))
        }

        var statResuelto = Darwin.stat()
        guard Darwin.lstat(rutaResuelta, &statResuelto) == 0,
              (statResuelto.st_mode & S_IFMT) == S_IFDIR else {
            return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.destino-resuelto-no-es-carpeta-real")))
        }

        let prohibidos = ["/System", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/Library"]
        for rutaAComprobar in [rutaEstandar, rutaResuelta] {
            for prefijo in prohibidos where rutaAComprobar == prefijo || rutaAComprobar.hasPrefix(prefijo + "/") {
                return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.no-puede-exportar-dentro-carpetas-sistema")))
            }
        }
        let libraryEstandar = homeDirectory.appendingPathComponent("Library").standardizedFileURL.path
        let libraryResuelta = homeDirectory.appendingPathComponent("Library").resolvingSymlinksInPath().standardizedFileURL.path
        let permitidaEstandar = permitirDentroDe?.standardizedFileURL.path
        let permitidaResuelta = permitirDentroDe?.resolvingSymlinksInPath().standardizedFileURL.path
        func permitida(_ ruta: String) -> Bool {
            [permitidaEstandar, permitidaResuelta].compactMap { $0 }.contains {
                ruta == $0 || ruta.hasPrefix($0 + "/")
            }
        }
        for rutaAComprobar in [rutaEstandar, rutaResuelta] {
            for lib in [libraryEstandar, libraryResuelta]
            where (rutaAComprobar == lib || rutaAComprobar.hasPrefix(lib + "/")) && !permitida(rutaAComprobar) {
                return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.elige-carpeta-fuera-library")))
            }
        }
        return .success(resuelta)
    }

    /// Escribe el archivo único verificable en la carpeta validada con escritura atómica y permisos 0600.
    public static func escribirArchivoSeguro(
        _ datos: Data,
        en carpeta: URL,
        nombreArchivo: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Result<URL, ErrorImportacionBrida> {
        switch validarDestinoExportacion(carpeta, homeDirectory: homeDirectory) {
        case .failure(let error):
            return .failure(error)
        case .success(let carpetaValida):
            let limpio = nombreArchivo.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !limpio.isEmpty, !limpio.contains("/"), !limpio.contains("..") else {
                return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.nombre-archivo-no-valido")))
            }
            let destino = carpetaValida.appendingPathComponent(limpio, isDirectory: false)
            var statDestino = Darwin.stat()
            if Darwin.lstat(destino.path, &statDestino) == 0 {
                guard (statDestino.st_mode & S_IFMT) == S_IFREG else {
                    return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.archivo-destino-es-enlace-simbolico-o")))
                }
            }
            let temporal = carpetaValida.appendingPathComponent(".\(limpio).\(UUID().uuidString).tmp")
            let fm = FileManager.default
            guard fm.createFile(atPath: temporal.path, contents: datos, attributes: [.posixPermissions: 0o600]) else {
                return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.no-pudo-escribir-archivo-carpeta-elegida")))
            }
            do {
                if fm.fileExists(atPath: destino.path) {
                    _ = try fm.replaceItemAt(destino, withItemAt: temporal)
                } else {
                    try fm.moveItem(at: temporal, to: destino)
                }
                return .success(destino)
            } catch {
                try? fm.removeItem(at: temporal)
                return .failure(.destinoInvalido(TextosZona02e.t("core.respaldo-completo-brida.no-pudo-guardar-archivo-final-destino")))
            }
        }
    }

    /// Nombre estándar del archivo único verificable para la fecha dada.
    public static func nombreArchivoRespaldo(fecha: Date = .now) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return "brida-copia-\(fmt.string(from: fecha)).brida.json"
    }
}
