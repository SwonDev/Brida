//
//  EntrenamientoLoRAContratos.swift — contrato de `entrenamiento-lora`
//
//  Entrenamiento LoRA de difusión con mflux 0.24.0 sobre Krea 2 Raw y ciclo entrenar→usar. El
//  backend decide receta, dataset, espacio, memoria y publicación; la app solo pinta lo que informa.
//  Un `error` es un dato válido del contrato (mismo sobre común `{version_contrato, estado, error}`).
//

import Foundation

/// Error tipado del contrato de entrenamiento: `codigo` estable y `mensaje` accionable.
public struct ErrorEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String
}

/// La base técnica de la receta: repo gated de HF con su licencia y tamaño aproximado en el hub.
/// Va anidada igual que la escribe el backend (`entrenamiento_lora.py`: `base: {repo, gated, licencia, bytes_aprox}`).
public struct BaseEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let repo: String
    public let gated: Bool
    public let licencia: String?
    public let bytesAprox: Int?

    public enum CodingKeys: String, CodingKey {
        case repo, gated, licencia
        case bytesAprox = "bytes_aprox"
    }
}

/// La receta admitida (hoy, una: Krea 2 Raw q8). La app no inventa recetas.
public struct RecetaEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let id: String
    public let nombre: String
    public let base: BaseEntrenamientoLoRA

    public enum CodingKeys: String, CodingKey { case id, nombre, base }
}

/// Runtime MFLUX: si está instalado y si tiene el entrenador (`mflux-train`).
public struct RuntimeEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let instalado: Bool
    public let version: String?
    public let entrenador: Bool
    public let motivo: String?
}

/// Aviso de espacio antes de descargar/entrenar (Krea 2 Raw ~36 GB).
public struct EspacioEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let suficiente: Bool
    public let necesarioBytes: Int?
    public let disponibleBytes: Int?
    public let motivo: String?

    public enum CodingKeys: String, CodingKey {
        case suficiente, motivo
        case necesarioBytes = "necesario_bytes"
        case disponibleBytes = "disponible_bytes"
    }
}

/// Medición de memoria: «sin_dato» hasta la primera ejecución; después, lo medido.
public struct MemoriaEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let estado: String            // "sin_dato" | "medido"
    public let medicion: MedicionEntrenamientoLoRA?
    public let nota: String?
}

/// Lo medido en la primera ejecución real (consumo y tiempos, con su configuración). Las claves son las
/// que escribe el backend (`_guardar_medicion`): `duracion_s`, `pasos` (difusión de las previews),
/// `iteraciones` (entrenamiento: lotes por época × épocas), `segundos_por_paso`, `pico_memoria_gib`,
/// `mflux_version` (la instalada en el runtime) y `medido_en`.
public struct MedicionEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let receta: String?
    public let medidoEn: String?
    public let mfluxVersion: String?
    public let duracionSegundos: Double?
    public let pasos: Int?
    public let iteraciones: Int?
    public let segundosPorPaso: Double?
    public let picoGiB: Double?

    public enum CodingKeys: String, CodingKey {
        case receta, pasos, iteraciones
        case medidoEn = "medido_en"
        case mfluxVersion = "mflux_version"
        case duracionSegundos = "duracion_s"
        case segundosPorPaso = "segundos_por_paso"
        case picoGiB = "pico_memoria_gib"
    }
}

/// Un trabajo de entrenamiento en el registro común. `pasos` son los de difusión de las previews e
/// `iteraciones` las de entrenamiento (magnitudes distintas, como las calcula el wheel); `motivo` lleva
/// el fallo cuando el trabajo terminó mal.
public struct TrabajoEntrenamientoLoRA: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let estado: String
    public let receta: String?
    public let datasetId: String?
    public let pasos: Int?
    public let iteraciones: Int?
    public let motivo: String?
    public let aviso: String?
    public let checkpointPublicado: String?

    public enum CodingKeys: String, CodingKey {
        case id, estado, receta, pasos, iteraciones, motivo, aviso
        case datasetId = "dataset_id"
        case checkpointPublicado = "checkpoint_publicado"
    }
}

/// Un adaptador publicado por Brida, con su procedencia (lista para «Probar en Estudio»).
public struct AdaptadorEntrenamientoLoRA: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let sha256: String?
    public let receta: String?
    public let base: String?
    public let licencia: String?
    public let familia: String?
    public let publicado: String?
}

/// Respuesta de `entrenamiento-lora estado --json`.
public struct RespuestaEstadoEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorEntrenamientoLoRA?
    public let recetas: [RecetaEntrenamientoLoRA]
    public let runtime: RuntimeEntrenamientoLoRA
    public let espacio: EspacioEntrenamientoLoRA
    public let memoria: MemoriaEntrenamientoLoRA
    public let trabajos: [TrabajoEntrenamientoLoRA]
    public let adaptadores: [AdaptadorEntrenamientoLoRA]

    public enum CodingKeys: String, CodingKey {
        case estado, error, recetas, runtime, espacio, memoria, trabajos, adaptadores
        case versionContrato = "version_contrato"
    }

    public var fallo: Bool { error != nil }
    public var mensajeError: String? { error?.mensaje }
}

/// Entrada de `planificar` y `lanzar`: la receta, el dataset y los pasos.
public struct EntradaEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let receta: String
    public let carpeta: String?
    public let datasetId: String?
    public let digest: String?
    public let steps: Int?
    public let epochs: Int?
    public let saveFrequency: Int?

    public enum CodingKeys: String, CodingKey {
        case receta, carpeta, digest, steps, epochs
        case datasetId = "dataset_id"
        case saveFrequency = "save_frequency"
    }

    public init(receta: String, carpeta: String? = nil, datasetId: String? = nil, digest: String? = nil,
                steps: Int? = nil, epochs: Int? = nil, saveFrequency: Int? = nil) {
        self.receta = receta
        self.carpeta = carpeta
        self.datasetId = datasetId
        self.digest = digest
        self.steps = steps
        self.epochs = epochs
        self.saveFrequency = saveFrequency
    }
}

/// Respuesta de `entrenamiento-lora planificar --json-stdin`: el ensayo sin escribir nada.
public struct RespuestaPlanEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorEntrenamientoLoRA?
    public let listo: Bool?
    public let motivos: [String]?
    public let pasos: Int?
    public let iteraciones: Int?
    public let espacio: EspacioEntrenamientoLoRA?
    public let memoria: MemoriaEntrenamientoLoRA?

    public enum CodingKeys: String, CodingKey {
        case estado, error, listo, motivos, pasos, iteraciones, espacio, memoria
        case versionContrato = "version_contrato"
    }

    public var mensajeError: String? { error?.mensaje }
}

/// Respuesta de `lanzar`, `pausar`, `reanudar` y `cancelar`: el trabajo afectado.
public struct RespuestaTrabajoEntrenamientoLoRA: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorEntrenamientoLoRA?
    public let trabajoId: String?

    public enum CodingKeys: String, CodingKey {
        case estado, error
        case versionContrato = "version_contrato"
        case trabajoId = "trabajo_id"
    }

    public var mensajeError: String? { error?.mensaje }
}
