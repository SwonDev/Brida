//
//  ContratosVoz.swift — contrato final de `generar` (voz)
//
//  DTO propios de la pestaña Voz. No se reutiliza `EntradaGenerar`: el backend
//  exige `tipo: "audio_voz"`, `modo: "clonacion"|"conversion"` y el campo
//  `consentimiento`, que el DTO compartido aún no publica. Mantener el contrato
//  aquí evita tocar los archivos compartidos con el trabajo de Vídeo.
//
//  Solo se modelan las claves que el backend publica o accepta. Los textos del
//  usuario (prompt, transcripción de la referencia e instrucciones) se envían
//  en la entrada y nunca se guardan en el estado ni en los registros.
//

import Foundation

/// Valores cerrados que el backend acepta en `consentimiento`.
public enum ConsentimientoVoz: String, Codable, Sendable, CaseIterable, Equatable {
    case propia
    case autorizada

    public var texto: String {
        switch self {
        case .propia: TextosZona02e.t("core.contratos-voz.es-mi-voz")
        case .autorizada: TextosZona02e.t("core.contratos-voz.tengo-permiso-dueno")
        }
    }
}

/// Regla de un parámetro de plantilla. `lista`/`preferidos` solo aparecen en
/// los parámetros `del_modelo` (voces e idiomas publicados por el recurso).
public struct ReglaParametroVoz: Decodable, Sendable, Equatable {
    public let tipo: String
    public let min: Double?
    public let max: Double?
    public let multiplo: Int?
    public let defecto: ValorReglaGenerar?
    public let valores: [String]
    public let lista: String?
    public let preferidos: [String]

    private enum CodingKeys: String, CodingKey {
        case tipo, min, max, multiplo, defecto, valores, lista, preferidos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tipo = (try? c.decode(String.self, forKey: .tipo)) ?? ""
        func numero(_ clave: CodingKeys) -> Double? {
            if let entero = try? c.decodeIfPresent(Int.self, forKey: clave) { return Double(entero) }
            return try? c.decodeIfPresent(Double.self, forKey: clave)
        }
        min = numero(.min)
        max = numero(.max)
        multiplo = try? c.decodeIfPresent(Int.self, forKey: .multiplo)
        defecto = try? c.decodeIfPresent(ValorReglaGenerar.self, forKey: .defecto)
        valores = (try? c.decodeIfPresent([String].self, forKey: .valores)) ?? []
        lista = try? c.decodeIfPresent(String.self, forKey: .lista)
        preferidos = (try? c.decodeIfPresent([String].self, forKey: .preferidos)) ?? []
    }

    /// Una elección cerrada entre valores conocidos.
    public init(lista valores: [String]) {
        tipo = "lista"; min = nil; max = nil; multiplo = nil; defecto = nil
        self.valores = valores; lista = nil; preferidos = []
    }

    public var esSemilla: Bool { tipo == "semilla" }
    public var esReal: Bool { tipo == "real" }
    public var esEntero: Bool { tipo == "entero" }
    public var esDelModelo: Bool { tipo == "del_modelo" }
}

/// Plantilla versionada de voz tal como la publica `generar-recursos --json`.
public struct PlantillaVoz: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let version: Int
    public let motor: String
    public let nombre: String?
    public let modeloOficial: ModeloOficialPlantilla?
    public let tipo: String
    public let modo: String
    public let familias: [String]
    public let descripcion: String?
    public let parametros: [String: ReglaParametroVoz]
    public let requiereModelo: Bool
    public let requierePrompt: Bool
    public let entradasRequeridas: [String]
    public let requiereTextoReferencia: Bool
    public let admiteInstrucciones: Bool
    public let requiereConsentimiento: Bool
    public let consentimientos: [String]

    private enum CodingKeys: String, CodingKey {
        case id, version, motor, nombre, tipo, modo, familias, descripcion, parametros
        case modeloOficial = "modelo_oficial"
        case requiereModelo = "requiere_modelo"
        case requierePrompt = "requiere_prompt"
        case entradasRequeridas = "entradas_requeridas"
        case requiereTextoReferencia = "requiere_texto_referencia"
        case admiteInstrucciones = "admite_instrucciones"
        case requiereConsentimiento = "requiere_consentimiento"
        case consentimientos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        version = (try? c.decode(Int.self, forKey: .version)) ?? 0
        motor = (try? c.decode(String.self, forKey: .motor)) ?? ""
        nombre = c.tolerante(String.self, .nombre)
        modeloOficial = c.tolerante(ModeloOficialPlantilla.self, .modeloOficial)
        tipo = (try? c.decode(String.self, forKey: .tipo)) ?? ""
        modo = (try? c.decode(String.self, forKey: .modo)) ?? ""
        familias = (try? c.decodeIfPresent([String].self, forKey: .familias)) ?? []
        descripcion = try? c.decodeIfPresent(String.self, forKey: .descripcion)
        parametros = (try? c.decodeIfPresent([String: ReglaParametroVoz].self, forKey: .parametros)) ?? [:]
        requiereModelo = (try? c.decodeIfPresent(Bool.self, forKey: .requiereModelo)) ?? true
        requierePrompt = (try? c.decodeIfPresent(Bool.self, forKey: .requierePrompt)) ?? true
        entradasRequeridas = (try? c.decodeIfPresent([String].self, forKey: .entradasRequeridas)) ?? []
        requiereTextoReferencia = (try? c.decodeIfPresent(Bool.self, forKey: .requiereTextoReferencia)) ?? false
        admiteInstrucciones = (try? c.decodeIfPresent(Bool.self, forKey: .admiteInstrucciones)) ?? false
        requiereConsentimiento = (try? c.decodeIfPresent(Bool.self, forKey: .requiereConsentimiento)) ?? false
        consentimientos = (try? c.decodeIfPresent([String].self, forKey: .consentimientos)) ?? []
    }

    public init(id: String, version: Int, motor: String, tipo: String, modo: String,
                parametros: [String: ReglaParametroVoz], requiereModelo: Bool, requierePrompt: Bool) {
        self.id = id; self.version = version; self.motor = motor; nombre = nil; modeloOficial = nil
        self.tipo = tipo; self.modo = modo; familias = []; descripcion = nil
        self.parametros = parametros
        self.requiereModelo = requiereModelo; self.requierePrompt = requierePrompt
        entradasRequeridas = []; requiereTextoReferencia = false; admiteInstrucciones = false
        requiereConsentimiento = false; consentimientos = []
    }

    public var referencia: String { "\(id)@v\(version)" }
}

/// Modelo de voz instalado. `voces` e `idiomas` llegan del propio modelo, no
/// de una lista inventada en la app.
public struct RecursoVoz: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let motor: String
    public let nombre: String?
    public let archivo: String?
    public let bytes: Int?
    public let sha256: String?
    public let revision: String?
    public let familia: String?
    public let plantillas: [String]
    public let voces: [String]
    public let idiomas: [String]
    public let verificado: Bool
    public let requisitos: RequisitosMemoriaGenerar?
    /// Marcas de exclusión declaradas por la fuente.
    public let marcas: MarcasContenido?

    private enum CodingKeys: String, CodingKey {
        case id, motor, nombre, archivo, bytes, sha256, revision, familia
        case plantillas, voces, idiomas, verificado, requisitos, marcas
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        motor = (try? c.decode(String.self, forKey: .motor)) ?? ""
        nombre = try? c.decodeIfPresent(String.self, forKey: .nombre)
        archivo = try? c.decodeIfPresent(String.self, forKey: .archivo)
        bytes = try? c.decodeIfPresent(Int.self, forKey: .bytes)
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
        revision = try? c.decodeIfPresent(String.self, forKey: .revision)
        familia = try? c.decodeIfPresent(String.self, forKey: .familia)
        plantillas = (try? c.decodeIfPresent([String].self, forKey: .plantillas)) ?? []
        voces = (try? c.decodeIfPresent([String].self, forKey: .voces)) ?? []
        idiomas = (try? c.decodeIfPresent([String].self, forKey: .idiomas)) ?? []
        verificado = (try? c.decodeIfPresent(Bool.self, forKey: .verificado)) ?? true
        requisitos = try? c.decodeIfPresent(RequisitosMemoriaGenerar.self, forKey: .requisitos)
        marcas = try? c.decodeIfPresent(MarcasContenido.self, forKey: .marcas)
    }

    public init(id: String, motor: String, nombre: String?, archivo: String?, bytes: Int?,
                sha256: String?, revision: String?, familia: String?, plantillas: [String],
                voces: [String], idiomas: [String], verificado: Bool,
                requisitos: RequisitosMemoriaGenerar? = nil,
                marcas: MarcasContenido? = nil) {
        self.id = id; self.motor = motor; self.nombre = nombre; self.archivo = archivo
        self.bytes = bytes; self.sha256 = sha256; self.revision = revision; self.familia = familia
        self.plantillas = plantillas; self.voces = voces; self.idiomas = idiomas; self.verificado = verificado
        self.requisitos = requisitos
        self.marcas = marcas
    }

    public var titulo: String { nombre ?? archivo ?? id }
}

public struct MotorVoz: Decodable, Sendable, Equatable {
    public let instalado: Bool
    public let version: String?

    private enum CodingKeys: String, CodingKey { case instalado, version }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instalado = (try? c.decodeIfPresent(Bool.self, forKey: .instalado)) ?? false
        version = try? c.decodeIfPresent(String.self, forKey: .version)
    }

    public init(instalado: Bool, version: String?) { self.instalado = instalado; self.version = version }
}

public struct LimitesVoz: Decodable, Sendable, Equatable {
    /// `entrada_bytes_max` es genérico (32 MiB en etapas anteriores); la voz
    /// limita además con `MAX_AUDIO_BYTES` del ejecutor (64 MiB).
    public let entradaBytesMax: Int64

    private enum CodingKeys: String, CodingKey { case entradaBytesMax = "entrada_bytes_max" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entradaBytesMax = (try? c.decodeIfPresent(Int64.self, forKey: .entradaBytesMax)) ?? 32 * 1024 * 1024
    }
}

/// Medida de un motor de STT sobre el corpus fijo. `wer` y `factorTiempoReal` solo existen si se midió.
public struct MedidaSTTVoz: Decodable, Sendable, Equatable {
    public let motor: String?
    public let version: String?
    public let wer: Double?
    public let factorTiempoReal: Double?

    private enum CodingKeys: String, CodingKey {
        case motor, version, wer
        case factorTiempoReal = "factor_tiempo_real"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        motor = c.tolerante(String.self, .motor)
        version = c.tolerante(String.self, .version)
        wer = c.tolerante(Double.self, .wer)
        factorTiempoReal = c.tolerante(Double.self, .factorTiempoReal)
    }
}

/// Comparación Parakeet frente a Whisper (MLX). La app no inventa cifras: si `estado` no es «medido» ni «historica»,
/// no hay medidas. «historica» es una medición guardada que ya no corresponde a lo instalado.
public struct ComparativaSTTVoz: Decodable, Sendable, Equatable {
    public let estado: String
    public let motivo: String?
    public let fecha: String?
    public let cambios: [String]
    public let motores: [String: MedidaSTTVoz]

    private enum CodingKeys: String, CodingKey { case estado, motivo, fecha, cambios, motores }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        estado = c.tolerante(String.self, .estado) ?? "pendiente"
        motivo = c.tolerante(String.self, .motivo)
        fecha = c.tolerante(String.self, .fecha)
        cambios = c.tolerante([String].self, .cambios) ?? []
        motores = c.tolerante([String: MedidaSTTVoz].self, .motores) ?? [:]
    }

    /// Medición vigente: lo instalado hoy es lo medido.
    public var medido: Bool { estado == "medido" }
    /// Medición guardada que ya no corresponde a lo instalado; sus cifras se muestran marcadas como históricas.
    public var historica: Bool { estado == "historica" }
}

public struct RespuestaRecursosVoz: Decodable, Sendable, Equatable {
    public let plantillas: [PlantillaVoz]
    public let recursos: [RecursoVoz]
    public let motores: [String: MotorVoz]
    public let limites: LimitesVoz?
    public let comparativaStt: ComparativaSTTVoz?
    /// Con qué se empieza en cada modo, por «tipo.modo».
    public let predeterminados: [String: PredeterminadoGenerar]

    private enum CodingKeys: String, CodingKey {
        case plantillas, recursos, motores, limites, predeterminados
        case comparativaStt = "comparativa_stt"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plantillas = (try? c.decodeIfPresent([PlantillaVoz].self, forKey: .plantillas)) ?? []
        recursos = (try? c.decodeIfPresent([RecursoVoz].self, forKey: .recursos)) ?? []
        motores = (try? c.decodeIfPresent([String: MotorVoz].self, forKey: .motores)) ?? [:]
        limites = try? c.decodeIfPresent(LimitesVoz.self, forKey: .limites)
        comparativaStt = c.tolerante(ComparativaSTTVoz.self, .comparativaStt)
        predeterminados = c.tolerante([String: PredeterminadoGenerar].self, .predeterminados) ?? [:]
    }

    public init(plantillas: [PlantillaVoz], recursos: [RecursoVoz],
                motores: [String: MotorVoz], limites: LimitesVoz?,
                comparativaStt: ComparativaSTTVoz? = nil,
                predeterminados: [String: PredeterminadoGenerar] = [:]) {
        self.plantillas = plantillas; self.recursos = recursos
        self.predeterminados = predeterminados
        self.motores = motores; self.limites = limites; self.comparativaStt = comparativaStt
    }

    public func plantilla(_ referencia: String) -> PlantillaVoz? {
        plantillas.first { $0.referencia == referencia }
    }
}

/// Entrada exacta de `generar --json-stdin` para voz. Solo claves que figuran
/// en `CAMPOS` del backend. `modelo` se envía siempre (con `null` cuando la
/// plantilla no lo usa) y `consentimiento` solo cuando la plantilla lo pide.
public struct EntradaVozGenerar: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let tipo = "audio_voz"
    public let modo: String
    public let motorId: String
    public let plantilla: EntradaPlantillaVoz
    public let modelo: EntradaModeloVoz?
    public let prompt: String?
    public let parametros: [String: ValorReglaGenerar]
    public let entradas: [EntradaArchivoVoz]
    public let contenidoAdultos = true
    public let textoReferencia: String?
    public let instrucciones: String?
    public let consentimiento: String?
    /// Salida temporal y purgable hasta que se guarde.
    public let efimero: Bool

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case tipo, modo
        case motorId = "motor_id"
        case plantilla, modelo, prompt, parametros, entradas
        case contenidoAdultos = "contenido_adultos"
        case textoReferencia = "texto_referencia"
        case instrucciones, consentimiento, efimero
    }

    public init(modo: String, motorId: String, plantilla: EntradaPlantillaVoz,
                modelo: EntradaModeloVoz?, prompt: String?, parametros: [String: ValorReglaGenerar],
                entradas: [EntradaArchivoVoz], textoReferencia: String? = nil,
                instrucciones: String? = nil, consentimiento: String? = nil, efimero: Bool = true) {
        self.modo = modo
        self.motorId = motorId
        self.plantilla = plantilla
        self.modelo = modelo
        self.prompt = prompt
        self.parametros = parametros
        self.entradas = entradas
        self.textoReferencia = textoReferencia
        self.instrucciones = instrucciones
        self.consentimiento = consentimiento
        self.efimero = efimero
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(versionContrato, forKey: .versionContrato)
        try c.encode(tipo, forKey: .tipo)
        try c.encode(modo, forKey: .modo)
        try c.encode(motorId, forKey: .motorId)
        try c.encode(plantilla, forKey: .plantilla)
        try c.encode(modelo, forKey: .modelo)
        try c.encodeIfPresent(prompt, forKey: .prompt)
        try c.encode(parametros, forKey: .parametros)
        try c.encode(entradas, forKey: .entradas)
        try c.encode(contenidoAdultos, forKey: .contenidoAdultos)
        try c.encodeIfPresent(textoReferencia, forKey: .textoReferencia)
        try c.encodeIfPresent(instrucciones, forKey: .instrucciones)
        try c.encodeIfPresent(consentimiento, forKey: .consentimiento)
        try c.encode(efimero, forKey: .efimero)
    }
}

public struct EntradaPlantillaVoz: Codable, Sendable, Equatable {
    public let id: String
    public let version: Int

    public init(id: String, version: Int) { self.id = id; self.version = version }
}

public struct EntradaModeloVoz: Codable, Sendable, Equatable {
    public let id: String
    public let sha256: String?
    public let revision: String?

    public init(id: String, sha256: String?, revision: String?) {
        self.id = id; self.sha256 = sha256; self.revision = revision
    }
}

public struct EntradaArchivoVoz: Codable, Sendable, Equatable {
    public let rol: String
    public let ruta: String

    public init(rol: String, ruta: String) { self.rol = rol; self.ruta = ruta }
}

/// Aceptación y estado de un trabajo de voz. Se leen directamente del JSON del
/// runner para no depender de los DTO compartidos de imagen.
public struct RespuestaGenerarVoz: Decodable, Sendable, Equatable {
    public let jobId: String?
    public let estado: String
    public let cancelable: Bool?
    public let posicion: Int?
    public let error: ErrorContrato
    public let efimero: Bool?
    public let guardada: String?
    public let efimeraHuella: String?

    private enum CodingKeys: String, CodingKey {
        case jobId = "job_id", estado, cancelable, posicion, error, efimero, guardada
        case efimeraHuella = "efimera_huella"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        cancelable = try? c.decodeIfPresent(Bool.self, forKey: .cancelable)
        posicion = try? c.decodeIfPresent(Int.self, forKey: .posicion)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
        efimero = try? c.decodeIfPresent(Bool.self, forKey: .efimero)
        guardada = try? c.decodeIfPresent(String.self, forKey: .guardada)
        efimeraHuella = try? c.decodeIfPresent(String.self, forKey: .efimeraHuella)
    }
}

/// Métricas reales del ejecutor de voz, tal como las publica `trabajo`.
public struct MetricasVoz: Decodable, Sendable, Equatable {
    public let duracionAudioS: Double?
    public let factorTiempoReal: Double?
    public let muestreoHz: Int?
    public let memoriaPicoGib: Double?
    public let duracionS: Double?

    private enum CodingKeys: String, CodingKey {
        case duracionAudioS = "duracion_audio_s"
        case factorTiempoReal = "factor_tiempo_real"
        case muestreoHz = "muestreo_hz"
        case memoriaPicoGib = "memoria_pico_gib"
        case duracionS = "duracion_s"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func numero(_ clave: CodingKeys) -> Double? {
            if let entero = try? c.decodeIfPresent(Int.self, forKey: clave) { return Double(entero) }
            return try? c.decodeIfPresent(Double.self, forKey: clave)
        }
        duracionAudioS = numero(.duracionAudioS)
        factorTiempoReal = numero(.factorTiempoReal)
        muestreoHz = (try? c.decodeIfPresent(Int.self, forKey: .muestreoHz))
            ?? numero(.muestreoHz).map(Int.init)
        memoriaPicoGib = numero(.memoriaPicoGib)
        duracionS = numero(.duracionS)
    }

    /// Inicializador para sembrar estados de captura con cifras del contrato;
    /// nunca se usa para inventar métricas de una generación real.
    public init(duracionAudioS: Double?, factorTiempoReal: Double?, muestreoHz: Int?,
                memoriaPicoGib: Double?, duracionS: Double?) {
        self.duracionAudioS = duracionAudioS
        self.factorTiempoReal = factorTiempoReal
        self.muestreoHz = muestreoHz
        self.memoriaPicoGib = memoriaPicoGib
        self.duracionS = duracionS
    }
}

public struct EstadoVoz: Decodable, Sendable, Equatable {
    public let jobId: String?
    public let estado: String
    public let paso: String?
    public let progresoHechos: Int?
    public let progresoTotal: Int?
    public let salidas: [String]
    public let aplazadoMotivo: String?
    public let cancelable: Bool?
    public let errorCodigo: String?
    public let errorMensaje: String?
    public let metricas: MetricasVoz?
    public let efimero: Bool
    public let guardada: String?
    public let descartada: String?
    public let efimeraHuella: String?
    /// Qué falta y quién lo ocupa, si espera a que haya memoria.
    public let espera: EsperaGenerar?

    private enum CodingKeys: String, CodingKey {
        case jobId = "job_id", estado, paso, salidas, cancelable, metricas
        case aplazado = "aplazado", error = "error", progreso = "progreso"
        case efimero, guardada, descartada, espera
        case efimeraHuella = "efimera_huella"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        paso = try? c.decodeIfPresent(String.self, forKey: .paso)
        let progreso = try? c.decodeIfPresent(ProgresoVoz.self, forKey: .progreso)
        progresoHechos = progreso?.hechos
        progresoTotal = progreso?.total
        salidas = (try? c.decodeIfPresent([SalidaVoz].self, forKey: .salidas))?.compactMap(\.ruta) ?? []
        aplazadoMotivo = try? c.decodeIfPresent(AplazadoVoz.self, forKey: .aplazado)?.motivo
        cancelable = try? c.decodeIfPresent(Bool.self, forKey: .cancelable)
        let err = try? c.decodeIfPresent(ErrorVoz.self, forKey: .error)
        errorCodigo = err?.codigo
        errorMensaje = err?.mensaje
        metricas = try? c.decodeIfPresent(MetricasVoz.self, forKey: .metricas)
        efimero = (try? c.decodeIfPresent(Bool.self, forKey: .efimero)) ?? false
        guardada = try? c.decodeIfPresent(String.self, forKey: .guardada)
        descartada = try? c.decodeIfPresent(String.self, forKey: .descartada)
        efimeraHuella = try? c.decodeIfPresent(String.self, forKey: .efimeraHuella)
        espera = try c.decodeIfPresent(EsperaGenerar.self, forKey: .espera)
    }

    public var terminado: Bool { ["completado", "fallido", "cancelado", "error"].contains(estado) }
}

private struct ProgresoVoz: Decodable {
    let hechos: Int?
    let total: Int?
}

private struct SalidaVoz: Decodable {
    let ruta: String?
}

private struct AplazadoVoz: Decodable {
    let motivo: String?
}

private struct ErrorVoz: Decodable {
    let codigo: String?
    let mensaje: String?
}
