//
//  Salida.swift — respuesta `modelos-control explorar --json-stdin`
//
//  `siguiente_cursor` es opaco y procede de `Link: … rel="next"`; nunca se
//  usa `page`. `cabe_ahora:null` con `metadatos_completos:false` es
//  «desconocido», no «no cabe».
//

import Foundation

public enum EstadoExplorar: String, Codable, Sendable, Equatable {
    case ok, sinResultados = "sin_resultados"
    case requiereCuenta = "requiere_cuenta"
    case rateLimit = "rate_limit"
    case noDisponible = "no_disponible"
    case error
}

public struct ParametrosPorTipo: Codable, Sendable, Equatable {
    public let tipo: String
    public let cantidad: Int
}

public struct ArchivoCatalogo: Codable, Sendable, Equatable {
    @Requerido public var id: String?
    public let nombre: String
    @Requerido public var ruta: String?
    @Requerido public var formato: String?
    @Requerido public var bytes: Int?
    @Requerido public var sha256: String?
    @Requerido public var pickleScan: String?
    @Requerido public var virusScan: String?
    @Requerido public var principal: Bool?

    public enum CodingKeys: String, CodingKey {
        case id, nombre, ruta, formato, bytes, sha256, principal
        case pickleScan = "pickle_scan"
        case virusScan = "virus_scan"
    }
}

public struct ItemCatalogo: Codable, Sendable, Equatable {
    /// Identificador estable del repo HF / modelo Civitai; la UI lo necesita para abrir ficha y plan.
    public let id: String
    @Requerido public var nombre: String?
    @Requerido public var revision: String?
    @Requerido public var tipo: String?
    @Requerido public var tarea: String?
    public let formatos: [String]
    public let cuantizaciones: [String]
    @Requerido public var libraryName: String?
    public let parametrosPorTipo: [ParametrosPorTipo]
    @Requerido public var ggufArchitecture: String?
    @Requerido public var ggufContextLength: Int?
    @Requerido public var ggufTotalFileSize: Int?
    @Requerido public var bytesTotal: Int?
    @Requerido public var cabeAhora: Bool?
    @Requerido public var compatibilidadMotivo: String?
    @Requerido public var compatibilidadFuente: String?
    public let metadatosCompletos: Bool
    public let tags: [String]
    public let baseModels: [String]
    @Requerido public var licenciaHf: String?
    @Requerido public var permisosCivitai: PermisosCivitai?
    public let gated: GatedHF
    @Requerido public var availability: String?
    @Requerido public var nsfw: Bool?
    @Requerido public var descargas: Int?
    @Requerido public var likes: Int?
    @Requerido public var actualizado: String?
    public let archivos: [ArchivoCatalogo]
    @Requerido public var modelCardMarkdown: String?
    /// Descripción publicada por la fuente; HF aporta su resumen de clasificación.
    @Tolerante public var descripcion: String? = nil
    // `explorar`, aditivos y tolerantes (Civitai.swift). HF los envía
    // vacíos.
    @ListaTolerante public var galeria: [MuestraGaleria]?
    @ListaTolerante public var versiones: [VersionCivitai]?
    @Tolerante public var estadisticas: EstadisticasCivitai?
    @Tolerante public var creador: CreadorCivitai?
    @Tolerante public var modalidad: String?
    @Tolerante public var modalidadFuente: String?
    @Tolerante public var imagenPrevia: String?
    // `explorar`, aditivos y tolerantes (HuggingFaceContratos.swift). Civitai los envía nulos o
    // ausentes.
    @Tolerante public var autorHF: String? = nil
    @Tolerante public var autorAvatarHF: String? = nil
    @Tolerante public var libreriaHF: String? = nil
    @Tolerante public var creadoHF: String? = nil
    @Tolerante public var parametrosHF: Int? = nil
    @Tolerante public var rolHF: String? = nil
    @ListaTolerante public var arbolHF: [EntradaArbolHF]? = nil
    @Tolerante public var arbolCompletoHF: Bool? = nil
    @ListaTolerante public var derivadosHF: [DerivadoHF]? = nil
    @Tolerante public var localHF: LocalHF? = nil
    /// Raíz configurada donde `planificar` deja la descarga de este repositorio
    /// (la caché de Hugging Face). La fila la enseña antes de planificar; sin
    /// dato no se inventa ninguna ruta.
    @Tolerante public var destinoHF: String? = nil
    /// El modelo ya está instalado en este equipo; `nil` si no consta.
    @Tolerante public var instaladoItem: Bool? = nil
    /// El nombre del modelo de este Mac del que este repositorio es otra versión.
    @Tolerante public var otraVersionDe: String? = nil
    // `modelos-servicios`, aditivos y tolerantes. Civitai los envía nulos o
    // ausentes.
    @Tolerante public var subtipoHF: String? = nil
    @Tolerante public var evidenciaHF: EvidenciaHF? = nil
    // Bloque 5: actualización/acceso, enlaces de descripción y encaje por cuantización.
    @Tolerante public var actualizacionDisponible: Bool? = nil
    @Tolerante public var accesoAnticipado: Bool? = nil
    @Tolerante public var accesoAnticipadoHasta: String? = nil
    @ListaTolerante public var descripcionEnlaces: [EnlaceDescripcionCivitai]? = nil
    @ListaTolerante public var cabePorCuantizacion: [CuantizacionCabeHF]? = nil
    /// Los idiomas que declara su autor; vacío si no dice ninguno y nil si no se le ha mirado o no viene al caso.
    @ListaTolerante public var idiomas: [String]? = nil
    /// Si cabe la versión que se descargaría. En la lista de Hugging Face llega después (operación `encaje`).
    @Tolerante public var encaje: EncajeCatalogo? = nil
    /// Marcas de exclusión declaradas por la fuente. Ausentes no significan
    /// apto ni adulto: no se infiere nada.
    @Tolerante public var marcas: MarcasContenido? = nil

    public enum CodingKeys: String, CodingKey {
        case id, nombre, revision, tipo, tarea, formatos, cuantizaciones, tags, archivos
        case gated, availability, nsfw, descargas, likes, actualizado
        case libraryName = "library_name"
        case parametrosPorTipo = "parametros_por_tipo"
        case ggufArchitecture = "gguf_architecture"
        case ggufContextLength = "gguf_context_length"
        case ggufTotalFileSize = "gguf_total_file_size"
        case bytesTotal = "bytes_total"
        case cabeAhora = "cabe_ahora"
        case compatibilidadMotivo = "compatibilidad_motivo"
        case compatibilidadFuente = "compatibilidad_fuente"
        case metadatosCompletos = "metadatos_completos"
        case baseModels = "base_models"
        case licenciaHf = "licencia_hf"
        case permisosCivitai = "permisos_civitai"
        case modelCardMarkdown = "model_card_markdown"
        case descripcion
        case galeria, versiones, estadisticas, creador, modalidad
        case modalidadFuente = "modalidad_fuente"
        case imagenPrevia = "imagen_previa"
        case autorHF = "autor"
        case autorAvatarHF = "autor_avatar"
        case libreriaHF = "libreria"
        case creadoHF = "creado"
        case parametrosHF = "parametros"
        case rolHF = "rol"
        case arbolHF = "arbol"
        case arbolCompletoHF = "arbol_completo"
        case derivadosHF = "derivados"
        case localHF = "local"
        case destinoHF = "destino_hf"
        case instaladoItem = "instalado"
        case otraVersionDe = "otra_version_de"
        case subtipoHF = "subtipo"
        case evidenciaHF = "evidencia"
        case actualizacionDisponible = "actualizacion_disponible"
        case accesoAnticipado = "acceso_anticipado"
        case accesoAnticipadoHasta = "acceso_anticipado_hasta"
        case descripcionEnlaces = "descripcion_enlaces"
        case cabePorCuantizacion = "cabe_por_cuantizacion"
        case marcas, idiomas, encaje
    }
}

extension ItemCatalogo {
    /// Un modelo del que solo se conocen su repositorio y su nombre; la ficha trae el resto.
    public init(repositorio: String, nombre: String, instalado: Bool? = nil) {
        self.init(id: repositorio, nombre: nombre, revision: nil, tipo: nil, tarea: nil, formatos: [],
                  cuantizaciones: [], libraryName: nil, parametrosPorTipo: [], ggufArchitecture: nil,
                  ggufContextLength: nil, ggufTotalFileSize: nil, bytesTotal: nil, cabeAhora: nil,
                  compatibilidadMotivo: nil, compatibilidadFuente: nil, metadatosCompletos: false, tags: [],
                  baseModels: [], licenciaHf: nil, permisosCivitai: nil, gated: .ausente, availability: nil,
                  nsfw: nil, descargas: nil, likes: nil, actualizado: nil, archivos: [], modelCardMarkdown: nil,
                  galeria: nil, versiones: nil, estadisticas: nil, creador: nil, modalidad: nil,
                  modalidadFuente: nil, imagenPrevia: nil, instaladoItem: instalado)
    }
}

public struct EnumsCatalogo: Codable, Sendable, Equatable {
    public let tipos: [String]
    public let baseModels: [String]

    public enum CodingKeys: String, CodingKey {
        case tipos
        case baseModels = "base_models"
    }
}

public struct RespuestaExplorar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    @Requerido public var proveedor: Proveedor?
    @Requerido public var operacion: OperacionExplorar?
    public let capturado: String
    public let red: RedDeclarada
    public let leeLlavero: Bool
    public let estado: EstadoExplorar
    public let items: [ItemCatalogo]
    @Requerido public var enums: EnumsCatalogo?
    /// Cursor opaco de `Link: rel="next"`; `null` termina la paginación.
    @Requerido public var siguienteCursor: String?
    @Requerido public var retryAfterS: Int?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case proveedor, operacion, capturado, red, estado, items, enums, error
        case versionContrato = "version_contrato"
        case leeLlavero = "lee_llavero"
        case siguienteCursor = "siguiente_cursor"
        case retryAfterS = "retry_after_s"
    }
}
