//
//  AjustesMotorContratos.swift: ficha, versiones, ajustes, autoarranque y registro por motor
//
//  Todo lo decide el backend: la app pinta la ficha, valida en el cliente (mismos límites, sin
//  duplicar la verdad) y envía la orden. Un `error` del backend es un dato válido y se decodifica.
//

import Foundation

public struct VersionMotorServidor: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let etiqueta: String
    public let activa: Bool
    public let detalle: String?

    public init(id: String, etiqueta: String, activa: Bool, detalle: String? = nil) {
        self.id = id
        self.etiqueta = etiqueta
        self.activa = activa
        self.detalle = detalle
    }
}

public struct AjustesMotorServidor: Codable, Sendable, Equatable {
    public let contexto: Int
    public let paralelismo: Int
    public let puerto: Int
    public let ttlS: Int
    /// MOTOR-RAPID: sirve Qwen4 con `--loop 3` (razonamiento profundo). OFF por defecto; solo lo consume el
    /// motor rapid-mlx. El backend valida que el modelo sea Qwen4; aquí solo viaja el flag.
    public let razonamientoProfundo: Bool
    /// MOTOR-RAPID: añade `--ssd-offload` de forma explícita. OFF por defecto; nunca se activa en silencio.
    public let ssdOffload: Bool
    /// S-Mode solo se envía al arranque MTPLX cuando el usuario elige un modo distinto de `off`.
    public let mtplxSMode: String

    public init(contexto: Int, paralelismo: Int, puerto: Int, ttlS: Int,
                razonamientoProfundo: Bool = false, ssdOffload: Bool = false,
                mtplxSMode: String = "off") {
        self.contexto = contexto
        self.paralelismo = paralelismo
        self.puerto = puerto
        self.ttlS = ttlS
        self.razonamientoProfundo = razonamientoProfundo
        self.ssdOffload = ssdOffload
        self.mtplxSMode = mtplxSMode
    }

    public enum CodingKeys: String, CodingKey {
        case contexto, paralelismo, puerto
        case ttlS = "ttl_s"
        case razonamientoProfundo = "razonamiento_profundo"
        case ssdOffload = "ssd_offload"
        case mtplxSMode = "mtplx_s_mode"
    }

    /// Un backend anterior no manda las dos banderas: decodifican como `false` (OFF por defecto).
    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: CodingKeys.self)
        contexto = try contenedor.decode(Int.self, forKey: .contexto)
        paralelismo = try contenedor.decode(Int.self, forKey: .paralelismo)
        puerto = try contenedor.decode(Int.self, forKey: .puerto)
        ttlS = try contenedor.decode(Int.self, forKey: .ttlS)
        razonamientoProfundo = try contenedor.decodeIfPresent(Bool.self, forKey: .razonamientoProfundo) ?? false
        ssdOffload = try contenedor.decodeIfPresent(Bool.self, forKey: .ssdOffload) ?? false
        mtplxSMode = try contenedor.decodeIfPresent(String.self, forKey: .mtplxSMode) ?? "off"
    }
}

public struct LimitesAjustesMotor: Codable, Sendable, Equatable {
    public let contextoMin: Int
    public let contextoMax: Int
    public let contextoFuente: String
    public let paralelismoMin: Int
    public let paralelismoMax: Int
    public let ttlMinS: Int
    public let ttlMaxS: Int
    public let puertoMin: Int
    public let puertoMax: Int
    public let puertoEditable: Bool
    public let motivoPuerto: String?

    public init(contextoMin: Int, contextoMax: Int, contextoFuente: String,
                paralelismoMin: Int, paralelismoMax: Int,
                ttlMinS: Int, ttlMaxS: Int,
                puertoMin: Int, puertoMax: Int, puertoEditable: Bool,
                motivoPuerto: String? = nil) {
        self.contextoMin = contextoMin
        self.contextoMax = contextoMax
        self.contextoFuente = contextoFuente
        self.paralelismoMin = paralelismoMin
        self.paralelismoMax = paralelismoMax
        self.ttlMinS = ttlMinS
        self.ttlMaxS = ttlMaxS
        self.puertoMin = puertoMin
        self.puertoMax = puertoMax
        self.puertoEditable = puertoEditable
        self.motivoPuerto = motivoPuerto
    }

    public enum CodingKeys: String, CodingKey {
        case contextoMin = "contexto_min"
        case contextoMax = "contexto_max"
        case contextoFuente = "contexto_fuente"
        case paralelismoMin = "paralelismo_min"
        case paralelismoMax = "paralelismo_max"
        case ttlMinS = "ttl_min_s"
        case ttlMaxS = "ttl_max_s"
        case puertoMin = "puerto_min"
        case puertoMax = "puerto_max"
        case puertoEditable = "puerto_editable"
        case motivoPuerto = "motivo_puerto"
    }
}

public struct AutoMotorServidor: Codable, Sendable, Equatable {
    public let arranque: Bool
    public let reinicio: Bool
    public let origenReinicio: String
    public let reinicioEditable: Bool
    public let motivoReinicio: String?

    public init(arranque: Bool, reinicio: Bool, origenReinicio: String,
                reinicioEditable: Bool, motivoReinicio: String? = nil) {
        self.arranque = arranque
        self.reinicio = reinicio
        self.origenReinicio = origenReinicio
        self.reinicioEditable = reinicioEditable
        self.motivoReinicio = motivoReinicio
    }

    public enum CodingKeys: String, CodingKey {
        case arranque, reinicio
        case origenReinicio = "origen_reinicio"
        case reinicioEditable = "reinicio_editable"
        case motivoReinicio = "motivo_reinicio"
    }
}

/// Lo que el proceso publica de su propia configuración (`/health`). Es la prueba de que
/// lo guardado llegó al motor; `nil` si el motor no lo publica.
public struct EfectivoMotorServidor: Codable, Sendable, Equatable {
    public let contexto: Int?
    public let paralelismo: Int?
    public let ttlS: Int?
    /// Aviso del motor cuando el modelo no declara contexto máximo y se limita al de catálogo.
    public let contextoAviso: String?

    public enum CodingKeys: String, CodingKey {
        case contexto, paralelismo
        case ttlS = "ttl_s"
        case contextoAviso = "contexto_aviso"
    }
}

/// Campos que MTPLX publica en `/health`; los ausentes quedan sin dato y los tipos mal formados rechazan la ficha.
public struct SaludMotorMTPLX: Codable, Sendable, Equatable {
    public let estado: String
    public let motivo: String?
    public let motorNativo: Bool?
    public let versionMotorNativo: String?
    public let coberturaRondasPct: Double?
    public let modoGeneracion: String?
    public let drafterActivo: Bool?
    public let motivoDrafterNoDisponible: String?
    public let motivoVueltaAtras: String?

    public enum CodingKeys: String, CodingKey {
        case estado, motivo
        case motorNativo = "motor_nativo"
        case versionMotorNativo = "version_motor_nativo"
        case coberturaRondasPct = "cobertura_rondas_pct"
        case modoGeneracion = "modo_generacion"
        case drafterActivo = "drafter_activo"
        case motivoDrafterNoDisponible = "motivo_drafter_no_disponible"
        case motivoVueltaAtras = "motivo_vuelta_atras"
    }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: CodingKeys.self)
        let estadoReportado = try contenedor.decodeIfPresent(String.self, forKey: .estado) ?? "desconocido"
        let motivoReportado = try contenedor.decodeIfPresent(String.self, forKey: .motivo)
        motorNativo = try contenedor.decodeIfPresent(Bool.self, forKey: .motorNativo)
        versionMotorNativo = try contenedor.decodeIfPresent(String.self, forKey: .versionMotorNativo)
        let cobertura = try contenedor.decodeIfPresent(Double.self, forKey: .coberturaRondasPct)
        coberturaRondasPct = cobertura.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
        modoGeneracion = try contenedor.decodeIfPresent(String.self, forKey: .modoGeneracion)
        drafterActivo = try contenedor.decodeIfPresent(Bool.self, forKey: .drafterActivo)
        let motivoDrafterReportado = try contenedor.decodeIfPresent(String.self, forKey: .motivoDrafterNoDisponible)
        let motivoVueltaAtrasReportado = try contenedor.decodeIfPresent(String.self, forKey: .motivoVueltaAtras)
        motivoDrafterNoDisponible = motivoDrafterReportado
        motivoVueltaAtras = motivoVueltaAtrasReportado

        if estadoReportado == "correcto" {
            let datosCompletos = motorNativo == true
                && !(versionMotorNativo?.isEmpty ?? true)
                && coberturaRondasPct != nil
                && !(modoGeneracion?.isEmpty ?? true)
                && drafterActivo == true
            let sinMotivos = motivoReportado?.isEmpty != false
                && motivoDrafterReportado?.isEmpty != false
                && motivoVueltaAtrasReportado?.isEmpty != false
            estado = datosCompletos && sinMotivos ? "correcto" : "desconocido"
            motivo = motivoReportado
        } else if estadoReportado == "degradado" {
            let causaVisible = motivoReportado?.isEmpty == false
                || motivoDrafterReportado?.isEmpty == false
                || motivoVueltaAtrasReportado?.isEmpty == false
                || motorNativo == false
                || drafterActivo == false
            estado = causaVisible ? "degradado" : "desconocido"
            motivo = motivoReportado ?? (causaVisible ? nil : TextosZona02e.t("core.ajustes-motor-contratos.mtplx-informa-estado-degradado-sin-explicar"))
        } else {
            estado = "desconocido"
            motivo = motivoReportado
        }
    }
}

public struct FichaServidorMotor: Codable, Sendable, Equatable {
    public let instancia: String
    public let nombre: String
    public let puerto: Int
    public let servicio: String?
    public let simulada: Bool
    public let activa: Bool
    public let motor: String?
    public let enVuelo: Int
    public let versionActiva: String?
    public let versiones: [VersionMotorServidor]
    public let conmutable: Bool
    public let ajustes: AjustesMotorServidor
    public let limites: LimitesAjustesMotor
    public let auto: AutoMotorServidor
    public let efectivo: EfectivoMotorServidor?
    public let saludMtplx: SaludMotorMTPLX?
    public let log: String?

    public enum CodingKeys: String, CodingKey {
        case instancia, nombre, puerto, servicio, simulada, activa, motor
        case enVuelo = "en_vuelo"
        case versionActiva = "version_activa"
        case versiones, conmutable, ajustes, limites, auto, efectivo, log
        case saludMtplx = "salud_mtplx"
    }
}

public struct RespuestaFichaServidor: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorServidorMotor?
    public let ficha: FichaServidorMotor?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, ficha
    }
}

public struct PreparacionConmutarVersion: Codable, Sendable, Equatable {
    public let instancia: String
    public let nombre: String
    public let activa: Bool
    public let enVuelo: Int
    public let versionActual: String?
    public let destino: String
    public let huella: String

    public enum CodingKeys: String, CodingKey {
        case instancia, nombre, activa, destino, huella
        case enVuelo = "en_vuelo"
        case versionActual = "version_actual"
    }
}

public struct RespuestaPrepararConmutar: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorServidorMotor?
    public let preparacion: PreparacionConmutarVersion?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, preparacion
    }
}

public struct EntradaConmutarVersion: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let instancia: String
    public let destino: String
    public let huella: String
    public let forzar: Bool

    public init(instancia: String, destino: String, huella: String, forzar: Bool, versionContrato: Int = 1) {
        self.versionContrato = versionContrato
        self.instancia = instancia
        self.destino = destino
        self.huella = huella
        self.forzar = forzar
    }

    public enum CodingKeys: String, CodingKey {
        case instancia, destino, huella, forzar
        case versionContrato = "version_contrato"
    }
}

public struct ResultadoConmutarVersion: Codable, Sendable, Equatable {
    public let instancia: String
    public let versionAnterior: String?
    public let versionActiva: String?
    public let cambio: Bool
    public let reiniciado: Bool

    public enum CodingKeys: String, CodingKey {
        case instancia, cambio, reiniciado
        case versionAnterior = "version_anterior"
        case versionActiva = "version_activa"
    }
}

public struct RespuestaConmutarVersion: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorServidorMotor?
    public let resultado: ResultadoConmutarVersion?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, resultado
    }
}

public struct EntradaGuardarAjustesMotor: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let instancia: String
    public let ajustes: AjustesMotorServidor
    public let auto: AutoEntradaMotor?

    public init(instancia: String, ajustes: AjustesMotorServidor, auto: AutoEntradaMotor? = nil,
                versionContrato: Int = 1) {
        self.versionContrato = versionContrato
        self.instancia = instancia
        self.ajustes = ajustes
        self.auto = auto
    }

    public enum CodingKeys: String, CodingKey {
        case instancia, ajustes, auto
        case versionContrato = "version_contrato"
    }
}

public struct AutoEntradaMotor: Codable, Sendable, Equatable {
    public let arranque: Bool
    public let reinicio: Bool?

    public init(arranque: Bool, reinicio: Bool? = nil) {
        self.arranque = arranque
        self.reinicio = reinicio
    }
}

public struct RespuestaGuardarAjustesMotor: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorServidorMotor?
    public let ajustes: AjustesMotorServidor?
    public let aplicado: String?
    public let aviso: String?
    public let ficha: FichaServidorMotor?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, ajustes, aplicado, aviso, ficha
    }
}

public struct EntradaAutoMotor: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let instancia: String
    public let auto: AutoEntradaMotor
    public let aplicar: Bool

    public init(instancia: String, auto: AutoEntradaMotor, aplicar: Bool, versionContrato: Int = 1) {
        self.versionContrato = versionContrato
        self.instancia = instancia
        self.auto = auto
        self.aplicar = aplicar
    }

    public enum CodingKeys: String, CodingKey {
        case instancia, auto, aplicar
        case versionContrato = "version_contrato"
    }
}

public struct RespuestaAutoMotor: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorServidorMotor?
    public let auto: AutoMotorServidor?
    public let aplicado: Bool?
    public let aviso: String?
    public let ficha: FichaServidorMotor?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, auto, aplicado, aviso, ficha
    }
}

public struct VigilanciaMotor: Codable, Sendable, Equatable, Identifiable {
    public let instancia: String
    public let estaba: Bool
    public let activa: Bool
    public let reiniciado: Bool
    public let motivo: String?
    public let auto: AutoMotorServidor

    public var id: String { instancia }
}

public struct RespuestaVigilarMotores: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorServidorMotor?
    public let instancias: [VigilanciaMotor]?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, instancias
    }
}
