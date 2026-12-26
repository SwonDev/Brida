//
//  RespuestaPlan.swift — envoltura de `planificar` (el plan revalidado en
//  `plan ejecutar`)
//

import Foundation

public struct RespuestaPlan: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    @Requerido public var planId: String?
    @Requerido public var expiraEn: String?
    public let red: RedDeclarada
    public let leeLlavero: Bool
    public let estado: EstadoPlan
    public let entrada: EntradaPlan
    public let referencia: ReferenciasPlan
    @Requerido public var clasificacion: ClasificacionPlan?
    public let archivos: [ArchivoPlan]
    public let licenciaHf: LicenciaHF
    public let permisosCivitai: PermisosCivitai
    public let acceso: AccesoPlan
    public let destino: DestinoPlan
    public let motor: MotorPlan
    public let compatibilidad: CompatibilidadPlan
    /// Si lo que se va a bajar cabe: el mismo juicio que la lista y la ficha. Distinto de `clasificacion.encaje`, que
    /// dice con qué motor funciona.
    @Tolerante public var encaje: EncajeCatalogo? = nil
    /// Si `planificar` lo publica, describe el sidecar que acompañará el archivo
    /// descargado.
    @Tolerante public var sidecar: SidecarPlan? = nil
    /// ACE Music: ficha de la licencia de los pesos cuando el plan queda en `requiere_aceptacion`.
    /// Aditivo y tolerante: los planes que no la exigen no la traen.
    @Tolerante public var licenciaPesos: LicenciaPesos? = nil
    public let pasos: [PasoRequerido]
    public let requiereConfirmacion: Bool
    /// Huella que calcula el backend sobre el plan preparado; es la única que vale
    /// en la confirmación de `plan ejecutar`. Aditivo: puede faltar en respuestas
    /// antiguas.
    public let huella: String?
    public let error: ErrorContrato
    /// Correlación emitida por el backend para enlazar ejecución y actividad.
    public let operacionId: String?

    public enum CodingKeys: String, CodingKey {
        case huella
        case operacionId = "operacion_id"
        case red, estado, entrada, referencia, clasificacion, archivos, motor, sidecar
        case compatibilidad, encaje, pasos, error
        case versionContrato = "version_contrato"
        case planId = "plan_id"
        case expiraEn = "expira_en"
        case leeLlavero = "lee_llavero"
        case licenciaHf = "licencia_hf"
        case permisosCivitai = "permisos_civitai"
        case acceso, destino
        case requiereConfirmacion = "requiere_confirmacion"
        case licenciaPesos = "licencia_pesos"
    }
}

/// ACE Music: ficha de aceptación local de la licencia de los pesos de un motor.
/// La muestra la app en el idioma de la persona y enlaza el texto original; Brida nunca la
/// acepta por su cuenta. Todos los campos son opcionales para tolerar versiones del contrato.
public struct LicenciaPesos: Codable, Sendable, Equatable {
    public var nombre: String?
    public var url: String?
    public var licencia: String?
    public var motivo: String?
    public var repo: String?
    public var aceptada: Bool?
    public var politica: PoliticaLicenciaPesos?
    public var resumen: [String: String]?

    public init(nombre: String? = nil, url: String? = nil, licencia: String? = nil,
                motivo: String? = nil, repo: String? = nil, aceptada: Bool? = nil,
                politica: PoliticaLicenciaPesos? = nil, resumen: [String: String]? = nil) {
        self.nombre = nombre; self.url = url; self.licencia = licencia
        self.motivo = motivo; self.repo = repo; self.aceptada = aceptada
        self.politica = politica; self.resumen = resumen
    }

    private enum CodingKeys: String, CodingKey {
        case nombre, url, licencia, motivo, repo, aceptada, politica, resumen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(nombre: try c.decodeIfPresent(String.self, forKey: .nombre),
                  url: try c.decodeIfPresent(String.self, forKey: .url),
                  licencia: try c.decodeIfPresent(String.self, forKey: .licencia),
                  motivo: try c.decodeIfPresent(String.self, forKey: .motivo),
                  repo: try c.decodeIfPresent(String.self, forKey: .repo),
                  aceptada: try c.decodeIfPresent(Bool.self, forKey: .aceptada),
                  politica: try c.decodeIfPresent(PoliticaLicenciaPesos.self, forKey: .politica),
                  resumen: try c.decodeIfPresent([String: String].self, forKey: .resumen))
    }

    /// Texto que verá la persona antes de aceptar; usa el idioma preferido y cae a español.
    public func presentacion(idioma: String) -> PresentacionLicenciaPesos {
        func localizar(_ valores: [String: String]?) -> String? {
            guard let valores else { return nil }
            let clave = idioma.split(separator: "-").first.map(String.init) ?? idioma
            return valores[clave] ?? valores["en"] ?? valores["es"] ?? valores.keys.sorted().compactMap { valores[$0] }.first
        }
        return PresentacionLicenciaPesos(
            nombre: nombre,
            politica: politica?.nombre,
            politicaResumen: localizar(politica?.resumen),
            resumen: localizar(resumen))
    }
}

/// Política de uso aceptable de los pesos, localizada en el mismo contrato que la licencia.
public struct PoliticaLicenciaPesos: Codable, Sendable, Equatable {
    public var nombre: String?
    public var url: String?
    public var resumen: [String: String]?

    public init(nombre: String? = nil, url: String? = nil, resumen: [String: String]? = nil) {
        self.nombre = nombre; self.url = url; self.resumen = resumen
    }
}

/// Proyección para presentar política y licencia en el idioma seleccionado antes de aceptar.
public struct PresentacionLicenciaPesos: Sendable, Equatable {
    public let nombre: String?
    public let politica: String?
    public let politicaResumen: String?
    public let resumen: String?
}

/// Veredicto de encaje que `planificar` publica para voz y embeddings. Es
/// aditivo y tolerante: los planes de chat e imagen no lo traen.
public struct EncajePlan: Codable, Sendable, Equatable {
    public var motor: String?
    public var subtipo: String?
    public var instalado: Bool?
    public var instalable: Bool?
    public var motivo: String?
    /// Veredicto de memoria si el backend llega a publicarlo en el encaje. Hoy
    /// `planificar` lo emite aparte, en `compatibilidad`; aquí se acepta sin
    /// exigirlo.
    public var cabeAhora: Bool?
    public var necesitaGib: Double?

    public init(motor: String? = nil, subtipo: String? = nil, instalado: Bool? = nil,
                instalable: Bool? = nil, motivo: String? = nil, cabeAhora: Bool? = nil,
                necesitaGib: Double? = nil) {
        self.motor = motor; self.subtipo = subtipo; self.instalado = instalado
        self.instalable = instalable; self.motivo = motivo
        self.cabeAhora = cabeAhora; self.necesitaGib = necesitaGib
    }

    private enum CodingKeys: String, CodingKey {
        case motor, subtipo, instalado, instalable, motivo
        case cabeAhora = "cabe_ahora"
        case necesitaGib = "necesita_gib"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(motor: try? c.decodeIfPresent(String.self, forKey: .motor),
                  subtipo: try? c.decodeIfPresent(String.self, forKey: .subtipo),
                  instalado: try? c.decodeIfPresent(Bool.self, forKey: .instalado),
                  instalable: try? c.decodeIfPresent(Bool.self, forKey: .instalable),
                  motivo: try? c.decodeIfPresent(String.self, forKey: .motivo),
                  cabeAhora: try? c.decodeIfPresent(Bool.self, forKey: .cabeAhora),
                  necesitaGib: try? c.decodeIfPresent(Double.self, forKey: .necesitaGib))
    }
}

/// Clasificación que `planificar` calcula del artefacto. El backend la envía
/// como objeto; todos los campos son opcionales para tolerar versiones del
/// contrato.
public struct ClasificacionPlan: Codable, Sendable, Equatable {
    public var formato: String?
    public var tipo: String?
    public var vision: Bool?
    public var motivo: String?
    public var carpetaComfyui: String?
    /// Motor, subtipo e instalación de un plan de voz o de embeddings.
    public var encaje: EncajePlan?

    public init(formato: String? = nil, tipo: String? = nil, vision: Bool? = nil,
                motivo: String? = nil, carpetaComfyui: String? = nil, encaje: EncajePlan? = nil) {
        self.formato = formato; self.tipo = tipo; self.vision = vision
        self.motivo = motivo; self.carpetaComfyui = carpetaComfyui; self.encaje = encaje
    }

    private enum CodingKeys: String, CodingKey {
        case formato, tipo, vision, motivo, encaje
        case carpetaComfyui = "carpeta_comfyui"
    }

    /// Acepta también el formato antiguo (una cadena con el formato).
    public init(from decoder: Decoder) throws {
        if let texto = try? decoder.singleValueContainer().decode(String.self) {
            self.init(formato: texto)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(formato: try? c.decodeIfPresent(String.self, forKey: .formato),
                  tipo: try? c.decodeIfPresent(String.self, forKey: .tipo),
                  vision: try? c.decodeIfPresent(Bool.self, forKey: .vision),
                  motivo: try? c.decodeIfPresent(String.self, forKey: .motivo),
                  carpetaComfyui: try? c.decodeIfPresent(String.self, forKey: .carpetaComfyui),
                  encaje: try? c.decodeIfPresent(EncajePlan.self, forKey: .encaje))
    }
}
