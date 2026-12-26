//
//  Recomendaciones.swift — caché recomendaciones.json (solo lectura)
//
//  El caché lo escribe `recomendaciones.calcular()` del backend y esta app lo
//  solo lee: los candidatos son los que la guardia determinista juzgó como
//  «cabe ahora»; los descartes conservan el motivo. Aquí no se recalcula
//  nada, no se llama a Hugging Face y no se inventa `cabe_ahora`: si el caché
//  no lo declara, se dice «sin dato» en vez de dar por bueno un candidato.
//

import Foundation

/// Señal de una fuente para un candidato: peso 0–1 y frescura tal como los
/// decodifica el backend en `recomendaciones --json`. La caché local no las lleva;
/// las claves opcionales ausentes no significan «0»: significan sin dato.
public struct SenalRecomendacion: Codable, Sendable, Equatable {
    public let fuente: String
    public let peso: Double?
    public let modalidad: String?
    public let fecha: String?
    public let edadDias: Double?
    public let frescura: String?
    public let procedencia: String?
    public let enlace: String?
    public let resumen: String?
    /// Cuántas publicaciones de X lo nombran; solo en la señal `x`.
    public let menciones: Int?

    public enum CodingKeys: String, CodingKey {
        case fuente, peso, modalidad, fecha, frescura, procedencia, enlace, resumen, menciones
        case edadDias = "edad_dias"
    }
}

/// Frescura por fuente del refresco: captura y antigüedad.
public struct FrescuraFuente: Codable, Sendable, Equatable {
    public let capturado: String?
    public let edadH: Double?

    public enum CodingKeys: String, CodingKey {
        case capturado
        case edadH = "edad_h"
    }
}

/// Estimación específica de 32K que llega del backend. No se deriva de la
/// memoria del candidato porque el cálculo tiene su propio margen.
public struct CapacidadRecomendacion32K: Codable, Sendable, Equatable {
    public let contexto: Int?
    public let memoriaGib: Double?
    public let margenGib: Double?
    public let cabe: Bool?

    public enum CodingKeys: String, CodingKey {
        case contexto, cabe
        case memoriaGib = "memoria_gib"
        case margenGib = "margen_gib"
    }
}

/// Resultado autodeclarado por el repositorio. No implica verificación de
/// Brida ni del backend; se conserva el distintivo del productor.
public struct ResultadoEvaluacionRecomendacion: Codable, Sendable, Equatable, Identifiable {
    public let dataset: String?
    public let tarea: String?
    public let valor: Double?
    public let verificado: Bool?
    public let fecha: String?
    public let fuenteURL: String?
    public let fuenteNombre: String?
    public let notas: String?

    public var id: String { "\(dataset ?? "")|\(tarea ?? "")|\(fecha ?? "")" }

    public enum CodingKeys: String, CodingKey {
        case dataset, tarea, valor, verificado, fecha, notas
        case fuenteURL = "fuente_url"
        case fuenteNombre = "fuente_nombre"
    }
}

public struct EvaluacionesRecomendacion: Codable, Sendable, Equatable {
    public let repo: String?
    public let propio: Bool?
    public let resultados: [ResultadoEvaluacionRecomendacion]?
    public let verificados: Int?

    public var cantidadResultados: Int { resultados?.count ?? 0 }
    public var cantidadVerificada: Int {
        verificados ?? resultados?.filter { $0.verificado == true }.count ?? 0
    }
}

/// Objetivo de velocidad a la profundidad de referencia. Ausente en cachés antiguas.
public struct ObjetivoRecomendacion: Codable, Sendable, Equatable {
    public let tokS: Double?
    public let profundidad: Int?

    public enum CodingKeys: String, CodingKey {
        case profundidad
        case tokS = "tok_s"
    }
}

/// Medida real del volumen de modelos usada para estimar la carga. Ausente si no se ha medido.
public struct DiscoRecomendacion: Codable, Sendable, Equatable {
    public let volumen: String?
    public let lecturaGbs: Double?
    public let medido: String?
    public let metodo: String?
    public let bytes: Int?

    public enum CodingKeys: String, CodingKey {
        case volumen, medido, metodo, bytes
        case lecturaGbs = "lectura_gbs"
    }
}

/// Cuantización GGUF más pequeña que cabe cuando la elegida no es la mínima. Todos
/// los campos son opcionales: el backend la omite cuando no existe.
public struct AlternativaMenorRecomendacion: Codable, Sendable, Equatable {
    public let cuantizacion: String?
    public let bytes: Int?
    public let tokSRef: Double?
    public let nivel: String?
    public let cargaS: Double?

    public enum CodingKeys: String, CodingKey {
        case cuantizacion, bytes, nivel
        case tokSRef = "tok_s_ref"
        case cargaS = "carga_s"
    }
}

/// Fila de recomendaciones: cita del caché tal cual, sin recalcular cifras.
public struct CandidatoRecomendacion: Codable, Sendable, Equatable, Identifiable {
    public let repo: String
    public let formato: String
    public let vision: Bool
    public let motor: String
    public let bytes: Int
    @Requerido public var cuantizacion: String?
    public let contexto: Int
    public let memoriaGib: Double
    public let tokS: Double
    /// El caché real lleva `parametros: null` cuando el repo no declara el tamaño.
    @Requerido public var parametros: Int?
    public let descargas: Int
    @Requerido public var licencia: String?
    /// Aviso cuando la licencia tiene restricción territorial y la región de este Mac no se pudo leer.
    public var avisoLicencia: String?
    public let motivo: String
    public let puntuacion: Double
    /// Señales adjuntas por el backend en `recomendaciones --json`; ausentes en la
    /// caché local, en cuyo caso la vista lo dice en vez de inventar un peso.
    public var senales: [SenalRecomendacion]?
    /// Motivo compuesto ya redactado por el backend.
    public var porQue: String?
    public var a32K: CapacidadRecomendacion32K?
    public var evaluaciones: EvaluacionesRecomendacion?
    /// Velocidad y profundidad de referencia, nivel alcanzado y política que eligió
    /// la cuantización. Aditivos: una caché anterior no los trae.
    public var tokSRef: Double?
    public var profundidadRef: Int?
    public var nivel: String?
    public var politicaCuantizacion: String?
    public var cargaS: Double?
    public var alternativaMenor: AlternativaMenorRecomendacion?
    /// Cabecera GGUF leída; no todos los candidatos la traen.
    public var ggufCabecera: CabeceraGGUFRecomendacion?
    /// Evaluación `capacidad` por cuantización; se muestran solo los datos
    /// publicados.
    public var cuantizacionesEvaluadas: [CuantizacionEvaluadaRecomendacion]?
    public var catalogoMagnitudeID: String?
    public var aceleradores: [AceleradorMagnitude]?
    public var tendenciaHF: TendenciaHFRecomendacion?
    /// Los idiomas que declara su autor; vacío si no dice ninguno. Una caché anterior no los trae.
    public var idiomas: [String]?
    /// El modelo del que este repositorio es otra versión, o él mismo. Una caché anterior no lo trae.
    public var origen: String?
    /// En una versión de lo que ya hay en este Mac, el modelo suyo: su id en el catálogo o su repositorio.
    public var instalado: String?

    public var id: String { repo }

    public enum CodingKeys: String, CodingKey {
        case repo, formato, vision, motor, bytes, cuantizacion, contexto
        case memoriaGib = "memoria_gib"
        case tokS = "tok_s"
        case parametros, descargas, licencia, motivo, puntuacion, senales, evaluaciones, idiomas, origen, instalado
        case avisoLicencia = "aviso_licencia"
        case porQue = "por_que"
        case a32K = "a_32k"
        case tokSRef = "tok_s_ref"
        case profundidadRef = "profundidad_ref"
        case nivel
        case politicaCuantizacion = "politica_cuantizacion"
        case cargaS = "carga_s"
        case alternativaMenor = "alternativa_menor"
        case ggufCabecera = "gguf_cabecera"
        case cuantizacionesEvaluadas = "cuantizaciones_evaluadas"
        case catalogoMagnitudeID = "catalogo_magnitude_id"
        case aceleradores
        case tendenciaHF = "tendencia_hf"
    }
}

extension CandidatoRecomendacion {
    /// El archivo de la versión recomendada, si el repositorio trae varias. Es el que se descarga: los GB, la memoria y
    /// la velocidad que se enseñan son los suyos.
    public var archivoElegido: String? {
        cuantizacionesEvaluadas?.first { $0.seleccionada == true }?.partes.first
    }
}

/// Ficha de descubrimiento curada o procedente de novedades guardadas.
public struct FichaCatalogoMotor: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let tipo: String
    public let nombre: String
    public let repo: String
    public let enlace: String
    public let madurez: String
    public let licencia: String
    public let licenciaFuente: String?
    public let modalidades: [String]
    public let requisitos: String
    public let adaptador: Bool?
    public let archivado: Bool
    public let alertaArchivado: Bool
    public let compatibilidadM5: String?
    public let resumen: String?
    public let actualizado: String?

    public enum CodingKeys: String, CodingKey {
        case id, tipo, nombre, repo, enlace, madurez, licencia, modalidades, requisitos, adaptador
        case licenciaFuente = "licencia_fuente"
        case archivado
        case alertaArchivado = "alerta_archivado"
        case compatibilidadM5 = "compatibilidad_m5"
        case resumen, actualizado
    }
}

/// LoRA anunciado por el radar filtrado a las bases ya instaladas.
public struct ItemRadarLoRA: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let revision: String?
    public let baseModels: [String]
    public let modalidad: String?
    public let bytesTotal: Int?
    public let descargas: Int?
    public let actualizado: String?
    public let permisosCivitai: PermisosCivitai?

    public enum CodingKeys: String, CodingKey {
        case id, nombre, revision, modalidad, descargas, actualizado
        case baseModels = "base_models"
        case bytesTotal = "bytes_total"
        case permisosCivitai = "permisos_civitai"
    }
}

public struct RadarLoRAsRecomendacion: Codable, Sendable, Equatable {
    public let estado: String
    public let basesInstaladas: [String]
    public let items: [ItemRadarLoRA]
    public let capturado: String?
    public let error: String?

    public enum CodingKeys: String, CodingKey {
        case estado, items, capturado, error
        case basesInstaladas = "bases_instaladas"
    }
}

/// Recomendación de un perfil de uso (comparación ciega): para qué sirve el perfil,
/// el modelo elegido y su estado. Solo lectura de la caché; aquí no se recalcula nada.
public struct PerfilRecomendacion: Codable, Sendable, Equatable {
    /// Descripción del perfil en los idiomas de la interfaz («es», «en», «zh»).
    public let descripcion: [String: String]
    /// «recomendado», «sin-línea-base» o «sin-dato».
    public let estado: String
    public let motivo: String?
    /// Modelo elegido; el predeterminado del perfil cuando no hay línea base.
    public let modelo: String?
    public let nombre: String?
    public let licencia: String?
    /// Aviso cuando la licencia tiene restricción territorial y la región de este Mac no se pudo leer.
    public let avisoLicencia: String?
    /// Si el perfil tiene un control medido (línea base).
    public let lineaBase: Bool?
    public let tokS: Double?
    public let calidadPp: Double?
    public let picoRamGib: Double?

    public enum CodingKeys: String, CodingKey {
        case descripcion, estado, motivo, modelo, nombre, licencia
        case avisoLicencia = "aviso_licencia"
        case lineaBase = "linea_base"
        case tokS = "tok_s"
        case calidadPp = "calidad_pp"
        case picoRamGib = "pico_ram_gib"
    }
}

/// `recomendacion_por_perfil` de la caché: la selección por perfil de la comparación
/// ciega. Si la parte ciega falló, `error` trae el motivo y `perfiles` queda vacío.
public struct RecomendacionPorPerfil: Codable, Sendable, Equatable {
    public let version: Int?
    public let perfiles: [String: PerfilRecomendacion]
    public let error: String?

    /// Orden estable de los perfiles que se muestran.
    public static let ordenPerfiles = ["texto", "codigo", "vision"]

    public enum CodingKeys: String, CodingKey {
        case version, perfiles, error
    }
}

/// Métricas de recall de una modalidad en la recomendación de embeddings.
public struct MetricasEmbeddings: Codable, Sendable, Equatable {
    public let recall10: Double?
    public let ndcg10: Double?
    public let latenciaP50Ms: Double?
    public let memoriaPicoGib: Double?
    public let revision: String?
    public let cuantizacion: String?

    public enum CodingKeys: String, CodingKey {
        case recall10, ndcg10, revision, cuantizacion
        case latenciaP50Ms = "latencia_p50_ms"
        case memoriaPicoGib = "memoria_pico_gib"
    }
}

/// Modelo recomendado por los datos medidos para una modalidad de embeddings.
public struct RecomendadoEmbeddings: Codable, Sendable, Equatable {
    public let modelo: String?
    public let motor: String?
    public let revision: String?
    public let cuantizacion: String?
}

/// Recomendación de una modalidad según el benchmark de recall.
public struct ModalidadRecomendacionEmbeddings: Codable, Sendable, Equatable {
    public let recomendado: RecomendadoEmbeddings?
    public let cambio: Bool?
    public let motivo: String?
    public let metricas: MetricasEmbeddings?
    public let baselineMetricas: MetricasEmbeddings?

    public enum CodingKeys: String, CodingKey {
        case recomendado, cambio, motivo, metricas
        case baselineMetricas = "baseline_metricas"
    }
}

/// `recomendacion_embeddings` de la caché; ausente en cachés anteriores.
public struct RecomendacionEmbeddings: Codable, Sendable, Equatable {
    public let version: Int?
    public let fixtureVersion: String?
    public let modalidades: [String: ModalidadRecomendacionEmbeddings]

    /// Orden estable de las modalidades que se muestran.
    public static let ordenModalidades = ["texto_codigo", "imagen", "audio", "video"]

    public enum CodingKeys: String, CodingKey {
        case version, modalidades
        case fixtureVersion = "fixture_version"
    }
}

/// Lo que pide un modelo que no cabe ni con el contexto mínimo.
public struct MemoriaQueFalta: Codable, Sendable, Equatable {
    public let contexto: Int
    public let necesitaGib: Double
    public let topeGib: Double

    public enum CodingKeys: String, CodingKey {
        case contexto
        case necesitaGib = "necesita_gib"
        case topeGib = "tope_gib"
    }
}

/// Contenido de `recomendaciones.json`, tal como lo escribe el backend.
public struct CacheRecomendaciones: Codable, Sendable, Equatable {
    public let fecha: String
    public let chip: String
    public let ramGib: Double
    /// El techo de la memoria fijada, con lo que ya usa el sistema dentro. Para enseñar, `topeParaModelosGib`.
    public let techoGib: Double
    /// Lo que caben los modelos entre todos en este Mac; ausente en cachés anteriores.
    public var paraModelosGib: Double?
    public let calibracion: [String: Double]
    /// `var` solo para poder adjuntar las señales leídas en local sin
    /// recalcular ninguna cifra ni sustituir la caché guardada.
    public var candidatos: [CandidatoRecomendacion]
    /// Otras versiones de los modelos que ya hay en este Mac: no se recomiendan, pero alguna puede ir mejor.
    public var versionesDeLoInstalado: [CandidatoRecomendacion]?
    public let evaluados: Int
    public let descartes: [String: String]
    /// Las cifras de los que no caben; ausente en cachés anteriores. `descartes` lleva solo el texto.
    public var descartesMemoria: [String: MemoriaQueFalta]?
    public let conToken: Bool
    /// Frescura por fuente del refresco; ausente en cachés anteriores.
    public var frescura: [String: FrescuraFuente]?
    /// Reglas del peso por fuente tal como las publica el backend.
    public var pesosRegla: [String: String]?
    /// Objetivo de velocidad a la profundidad de referencia y volumen medido del
    /// que se leen los pesos. Ausentes en las cachés anteriores.
    public var objetivo: ObjetivoRecomendacion?
    public var disco: DiscoRecomendacion?
    public var margenMemoria: MargenMemoriaDinamico?
    public var catalogoMagnitude: [ModeloCatalogoMagnitude]?
    public var catalogoMotores: [FichaCatalogoMotor]?
    /// Versión del catálogo declarativo que adjunta el backend.
    public var catalogoVersion: Int?
    public var radarLoras: RadarLoRAsRecomendacion?
    /// Recomendación por perfil (comparación ciega); ausente en cachés anteriores.
    public var recomendacionPorPerfil: RecomendacionPorPerfil?
    /// Recomendación de embeddings por modalidad; ausente en cachés anteriores.
    public var recomendacionEmbeddings: RecomendacionEmbeddings?

    /// La cifra que se enseña y con la que se dice si uno cabe.
    public var topeParaModelosGib: Double { paraModelosGib ?? techoGib }

    public var fechaParsed: Date? {
        Self.parsearFecha(fecha)
    }

    public enum CodingKeys: String, CodingKey {
        case fecha, chip, calibracion, candidatos, evaluados, descartes
        case ramGib = "ram_gib"
        case techoGib = "techo_gib"
        case paraModelosGib = "para_modelos_gib"
        case descartesMemoria = "descartes_memoria"
        case versionesDeLoInstalado = "versiones_de_lo_instalado"
        case conToken = "con_token"
        case frescura, objetivo, disco
        case margenMemoria = "margen_memoria"
        case catalogoMagnitude = "catalogo_magnitude"
        case pesosRegla = "pesos_regla"
        case catalogoMotores = "catalogo_motores"
        case catalogoVersion = "catalogo_version"
        case radarLoras = "radar_loras"
        case recomendacionPorPerfil = "recomendacion_por_perfil"
        case recomendacionEmbeddings = "recomendacion_embeddings"
    }

    /// Fechas del caché: `yyyy-MM-dd HH:mm` en hora local. `nil` nunca se inventa.
    static func parsearFecha(_ texto: String) -> Date? {
        FormatoNumeros.parsearFecha(texto)
    }
}

/// Lectura acotada del caché. Solo se abre `recomendaciones.json`; cualquier
/// otro nombre o ruta fuera de la raíz se rechaza con `ErrorLocal`.
public protocol LectorRecomendaciones: Sendable {
    func caché() throws -> CacheRecomendaciones
}

public struct LectorRecomendacionesSistema: LectorRecomendaciones {
    /// Carpeta del estado del backend. Inyectable solo para las pruebas.
    private let raizEstado: @Sendable () -> URL

    public init() {
        raizEstado = { RaizEstadoBrida.delProceso }
    }

    /// Con un HOME y un entorno concretos (las pruebas); la raíz queda fijada tras la primera lectura.
    init(home: URL, entorno: [String: String]) {
        raizEstado = { RaizEstadoBrida.fijada(home: home, entorno: entorno) }
    }

    init(raizEstado: @escaping @Sendable () -> URL) {
        self.raizEstado = raizEstado
    }

    public func caché() throws -> CacheRecomendaciones {
        let datos = try leer("recomendaciones.json")
        do {
            return try JSONDecoder().decode(CacheRecomendaciones.self, from: datos)
        } catch {
            throw ErrorLocal.formatoInvalido("recomendaciones.json")
        }
    }

    private func leer(_ nombre: String) throws -> Data {
        guard ["recomendaciones.json"].contains(nombre) else {
            throw ErrorLocal.rutaDenegada(nombre)
        }
        // La carpeta que usa el backend, no una ruta escrita a mano.
        let raiz = raizEstado().resolvingSymlinksInPath()
        let destino = raiz.appendingPathComponent(nombre).resolvingSymlinksInPath()
        guard destino.path.hasPrefix(raiz.path + "/") else {
            throw ErrorLocal.rutaDenegada(nombre)
        }
        guard FileManager.default.fileExists(atPath: destino.path) else {
            // Sin caché todavía no es un fallo de formato ni una ruta prohibida.
            throw ErrorLocal.ausente(nombre)
        }
        do { return try Data(contentsOf: destino) } catch {
            throw ErrorLocal.archivoNoLegible(nombre)
        }
    }
}
