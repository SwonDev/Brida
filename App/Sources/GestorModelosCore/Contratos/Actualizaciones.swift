//
//  Actualizaciones.swift — revisión de lo instalado, solo lectura
//
//  `actualizaciones --json` responde con la última comprobación en caché;
//  nunca se baja nada. Instalado y disponible son tolerantes y conservan el
//  origen: la app no inventa una revisión que el backend no dio.
//
import Foundation

/// Lo instalado: HF `{repo, revision}` o Civitai `{modelo_id, version_id}`.
public struct InstaladoActualizacion: Codable, Sendable, Equatable {
    public var repo: String?
    public var revision: String?
    public var modeloId: Int?
    public var versionId: Int?

    enum CodingKeys: String, CodingKey {
        case repo, revision
        case modeloId = "modelo_id"
        case versionId = "version_id"
    }
}

/// Una versión de Civitai o un commit de Hugging Face citado por el backend.
/// El texto se trata como contenido no confiable y se sanea antes de mostrarlo.
public struct EntradaNotaActualizacion: Codable, Sendable, Equatable, Identifiable {
    public let referencia: String?
    public let titulo: String?
    public let fecha: String?
    public let texto: String?
    public let mensaje: String?
    public let revision: String?
    public let enlaces: [String]?

    public var identidad: String {
        referencia ?? revision ?? "\(fecha ?? "")|\(titulo ?? "")"
    }

    public var cuerpo: String? { texto ?? mensaje }

    public var id: String { identidad }

    public enum CodingKeys: String, CodingKey {
        case referencia = "id"
        case titulo, fecha, texto, mensaje, enlaces, revision
    }

    /// El backend publica los enlaces de una nota como texto (`_texto_html`) y una caché anterior
    /// podía traerlos ya resueltos. Se aceptan las dos formas; la vista conserva `[String]`.
    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: CodingKeys.self)
        referencia = try contenedor.decodeIfPresent(String.self, forKey: .referencia)
        titulo = try contenedor.decodeIfPresent(String.self, forKey: .titulo)
        fecha = try contenedor.decodeIfPresent(String.self, forKey: .fecha)
        texto = try contenedor.decodeIfPresent(String.self, forKey: .texto)
        mensaje = try contenedor.decodeIfPresent(String.self, forKey: .mensaje)
        revision = try contenedor.decodeIfPresent(String.self, forKey: .revision)
        enlaces = try contenedor.decodeIfPresent([EnlaceToleranteActualizacion].self, forKey: .enlaces)?
            .compactMap(\.texto)
    }

    /// Un enlace puede venir como cadena suelta o como `{texto, url}`.
    private struct EnlaceToleranteActualizacion: Decodable {
        let texto: String?

        private enum Claves: String, CodingKey { case texto, url }

        init(from decoder: Decoder) throws {
            if let cadena = try? decoder.singleValueContainer().decode(String.self) {
                texto = cadena
                return
            }
            let contenedor = try decoder.container(keyedBy: Claves.self)
            texto = try contenedor.decodeIfPresent(String.self, forKey: .texto)
                ?? contenedor.decodeIfPresent(String.self, forKey: .url)
        }
    }
}

/// Notas de la release o commits desde la revisión instalada, tal como los
/// limita y ordena el backend.
public struct NotasActualizacion: Codable, Sendable, Equatable {
    public let fuente: String?
    public let entradas: [EntradaNotaActualizacion]?
    public let commits: [EntradaNotaActualizacion]?
    public let completas: Bool?

    public var elementos: [EntradaNotaActualizacion] { entradas ?? commits ?? [] }
}

/// Lo disponible: HF `{revision, fecha, cambia_pesos, archivos_cambiados}`
/// o Civitai `{version_id, nombre, publicada, base_model, mismo_base}`.
public struct DisponibleActualizacion: Codable, Sendable, Equatable {
    public var revision: String?
    public var fecha: String?
    public var cambiaPesos: Bool?
    public var archivosCambiados: [String]?
    public var versionId: Int?
    public var nombre: String?
    public var publicada: String?
    public var baseModel: String?
    public var mismoBase: Bool?
    public var notas: NotasActualizacion?
    public var commits: [EntradaNotaActualizacion]?

    enum CodingKeys: String, CodingKey {
        case revision, fecha, nombre, publicada, notas, commits
        case cambiaPesos = "cambia_pesos"
        case archivosCambiados = "archivos_cambiados"
        case versionId = "version_id"
        case baseModel = "base_model"
        case mismoBase = "mismo_base"
    }

    public var entradasDeVersion: [EntradaNotaActualizacion] {
        if let entradas = notas?.elementos, !entradas.isEmpty { return entradas }
        return commits ?? []
    }
}

public struct ModeloActualizacion: Codable, Sendable, Equatable {
    public let id: String
    public let nombre: String
    public let tipo: String
    public let origen: String?
    public let instalado: InstaladoActualizacion?
    public let estado: String
    public let disponible: DisponibleActualizacion?
    public let motivo: String?
    public let comprobado: String?
    /// `actualizar-modelo` solo sustituye en el sitio modelos que dio de alta el gestor y
    /// recursos de Civitai. Un recurso de ComfyUI descargado como archivo se queda aquí: hay
    /// revisión, pero no se aplica desde la ficha. Ausente en una caché antigua = aplicable
    /// (comportamiento de antes).
    public let aplicable: Bool?
    /// Causa y ruta cuando `aplicable == false`; nunca se inventa en la vista.
    public let motivoAplicacion: String?

    public enum CodingKeys: String, CodingKey {
        case id, nombre, tipo, origen, instalado, estado, disponible, motivo, comprobado, aplicable
        case motivoAplicacion = "motivo_aplicacion"
    }
}

public struct ResumenActualizaciones: Codable, Sendable, Equatable {
    public let alDia: Int
    public let actualizacion: Int
    public let sinOrigen: Int
    public let otros: Int

    enum CodingKeys: String, CodingKey {
        case alDia = "al_dia"
        case actualizacion
        case sinOrigen = "sin_origen"
        case otros
    }
}

public struct RespuestaActualizaciones: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let desdeCache: Bool
    public let capturado: String?
    public let modelos: [ModeloActualizacion]
    public let resumen: ResumenActualizaciones?
    public let red: RedDeclarada
    public let leeLlavero: Bool
    public let aviso: String?
    public let proximoPermitido: String?
    /// No se comprobó nada porque el almacenamiento de los modelos no responde.
    public let omitida: Bool?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, modelos, red
        case desdeCache = "desde_cache"
        case capturado
        case resumen
        case leeLlavero = "lee_llavero"
        case aviso
        case proximoPermitido = "proximo_permitido"
        case omitida
    }
}
