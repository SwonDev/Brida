//
//  PerfilesRendimiento.swift — perfiles Económico, Equilibrado y Máximo
//
//  `modelos-control perfil-rendimiento --json` devuelve el informe de los tres perfiles;
//  `--json-stdin` aplica o revierte uno. El backend calcula reservas, presupuesto y plan.
//  Aquí solo se decodifica lo que la pantalla muestra.
//

import Foundation

/// Un modelo con los valores que propondría cada perfil y su memoria prevista.
public struct PlanModeloRendimiento: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    /// Claves fijadas en los ajustes del modelo (`contexto`, `parallel_slots`, `motor_elegido`). Nunca cambian.
    public let fijado: [String]
    /// Quién fijó cada una: `persona`, `brida` o `sin_saber`. Falta con un servicio anterior.
    public let origenFijado: [String: String]?
    /// Sin pesos ni KV en el catálogo: no hay memoria prevista que mostrar.
    public let sinDato: Bool
    public let contexto: Int
    public let contextoActual: Int
    public let slots: Int
    public let slotsActual: Int
    public let motor: String?
    public let motorActual: String?
    /// `medido`, `sin medida` o `actual`.
    public let motorFuente: String
    public let memoriaGib: Double?
    public let memoriaActualGib: Double?
    public let cabe: Bool?
    /// Tok/s del motor actual y del que propone el perfil, de las medidas de referencia. Nulos
    /// cuando no hay medida comparable: la pantalla lo dice en vez de inventar una cifra.
    public let tokSActual: Double?
    public let tokSPlan: Double?
    /// Mejora medida del plan frente al motor actual, en %. 0 si el motor no cambia; `nil` sin medida.
    public let deltaBenchPct: Double?
    public let mejoraBench: Bool?

    public enum CodingKeys: String, CodingKey {
        case id, nombre, fijado, contexto, slots, motor, cabe
        case origenFijado = "origen_fijado"
        case sinDato = "sin_dato", contextoActual = "contexto_actual", slotsActual = "slots_actual"
        case motorActual = "motor_actual", motorFuente = "motor_fuente"
        case memoriaGib = "memoria_gib", memoriaActualGib = "memoria_actual_gib"
        case tokSActual = "tok_s_actual", tokSPlan = "tok_s_plan"
        case deltaBenchPct = "delta_bench_pct", mejoraBench = "mejora_bench"
    }
}

extension PlanModeloRendimiento {
    /// Las claves que fijó `quien`, en su orden. Sin constancia de quién fue, no se le atribuyen a nadie.
    public func fijado(por quien: OrigenAjuste) -> [String] {
        fijado.filter { (origenFijado?[$0]).flatMap(OrigenAjuste.init(rawValue:)) ?? .sinSaber == quien }
    }
}

public enum OrigenAjuste: String, CaseIterable, Sendable {
    case persona, brida, sinSaber = "sin_saber"
}

/// Un perfil con lo que deja a las apps, su presupuesto de memoria y el plan de sus modelos.
public struct PerfilInformeRendimiento: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    /// Lo que deja libre para las apps; nil con un servicio anterior.
    public let paraAppsGib: Double?
    public let presupuestoGib: Double
    public let modelos: [PlanModeloRendimiento]

    public enum CodingKeys: String, CodingKey {
        case id, nombre, modelos
        case paraAppsGib = "para_apps_gib", presupuestoGib = "presupuesto_gib"
    }
}

/// Respuesta de `perfil-rendimiento --json` y de sus cambios.
public struct InformePerfilesRendimiento: Codable, Sendable, Equatable {
    public let estado: String
    public let ramGib: Double
    public let activo: String
    public let previoDisponible: Bool
    public let perfiles: [PerfilInformeRendimiento]
    /// Estas tres faltan en un backend anterior a ellas.
    public let convivencia: ConvivenciaRendimiento?
    public let autoajuste: AutoajusteRendimiento?
    /// Por id de modelo; solo los que tienen motores declarados.
    public let motores: [String: MotorModeloRendimiento]?

    public enum CodingKeys: String, CodingKey {
        case estado, activo, perfiles, convivencia, autoajuste, motores
        case ramGib = "ram_gib", previoDisponible = "previo_disponible"
    }
}

/// Lo que ocupan juntos los modelos cargados frente al presupuesto del perfil activo.
public struct ConvivenciaRendimiento: Codable, Sendable, Equatable {
    public let presupuestoGib: Double
    public let sumaGib: Double
    public let cabe: Bool
    public let modelos: [ModeloConviviente]
    public let esperas: [ModeloEnEspera]

    public enum CodingKeys: String, CodingKey {
        case cabe, modelos, esperas
        case presupuestoGib = "presupuesto_gib", sumaGib = "suma_gib"
    }
}

public struct ModeloConviviente: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let gib: Double
    /// Por qué arrancó con menos de lo que pedía; nulo si no hubo que ajustarlo.
    public let motivo: String?

    public init(id: String, gib: Double, motivo: String?) {
        self.id = id
        self.gib = gib
        self.motivo = motivo
    }
}

public struct ModeloEnEspera: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let motivo: String?
}

/// Lo que Brida cambió sola por lo aprendido del uso. Los textos llegan ya en el idioma de la app.
public struct AutoajusteRendimiento: Codable, Sendable, Equatable {
    public let modelos: [AjusteAprendido]
    /// Del más reciente al más antiguo.
    public let historial: [AjusteTerminado]
    public let excluidos: [String]

    /// Modelos con algún ajuste en marcha, sin repetir y en el orden del informe.
    public var ajustados: [String] {
        modelos.map(\.id).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    public func ajustes(de modelo: String) -> [AjusteAprendido] { modelos.filter { $0.id == modelo } }
}

public struct AjusteAprendido: Codable, Sendable, Equatable {
    public let id: String
    public let campo: String
    public let motivo: String
    public let medida: String?
}

public struct AjusteTerminado: Codable, Sendable, Equatable {
    public let id: String
    public let motivo: String
    /// `revertido`, `deshecho` o `caducado`.
    public let resultado: String
    public let hasta: Double
}

/// Qué motor sirve un modelo, por qué, y qué se ha comprobado de cada capacidad.
public struct MotorModeloRendimiento: Codable, Sendable, Equatable {
    public let motor: String
    public let nombre: String
    public let porQue: String
    public let capacidades: [CapacidadComprobada]

    public enum CodingKeys: String, CodingKey {
        case motor, nombre, capacidades
        case porQue = "por_que"
    }
}

public struct CapacidadComprobada: Codable, Sendable, Equatable {
    /// `texto` o `vision`.
    public let capacidad: String
    /// `probada`, `fallida`, `caducada` o `sin_medir`.
    public let estado: String
    public let motivo: String
}

/// Sobre de error del backend: `estado` = «error» con `error.codigo` y `error.mensaje`.
public struct SobreErrorPerfilesRendimiento: Decodable, Sendable, Equatable {
    public let estado: String
    public let error: DetalleErrorPerfilesRendimiento?
}

public struct DetalleErrorPerfilesRendimiento: Decodable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String
}

/// Acción de cambio. Viaja por stdin: `aplicar` lleva `perfil`; las que tocan un modelo, `modelo`.
public enum AccionPerfilRendimiento: Sendable, Equatable {
    case aplicar(IdPerfilRendimiento)
    case revertir
    /// Quita lo que Brida ajustó sola en un modelo.
    case deshacer(modelo: String)
    /// Permite o no que Brida ajuste sola un modelo.
    case permitirAjustes(modelo: String, Bool)

    /// Cuerpo por stdin. Lleva `version_contrato` como toda orden nueva.
    public struct Cuerpo: Encodable, Sendable, Equatable {
        public let versionContrato = 1
        public let accion: String
        public var perfil: String?
        public var modelo: String?

        public enum CodingKeys: String, CodingKey {
            case versionContrato = "version_contrato", accion, perfil, modelo
        }
    }

    public var cuerpo: Cuerpo {
        switch self {
        case let .aplicar(perfil): Cuerpo(accion: "aplicar", perfil: perfil.rawValue)
        case .revertir: Cuerpo(accion: "revertir")
        case let .deshacer(modelo): Cuerpo(accion: "deshacer", modelo: modelo)
        case let .permitirAjustes(modelo, permitido): Cuerpo(accion: permitido ? "incluir" : "excluir", modelo: modelo)
        }
    }
}

public enum IdPerfilRendimiento: String, CaseIterable, Sendable, Equatable {
    case economico, equilibrado, maximo
}
