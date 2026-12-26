//
//  ActualizacionesElemento.swift — actualizar y gestionar cada elemento
//
//  Contrato de `modelos-control actualizaciones-elemento`: inventario tipado de
//  motores, runtimes, nodos de ComfyUI y modelos con su versión instalada, la
//  disponible, el canal (Estable, Beta o Fijado) y el estado de su autorización.
//  Las mutaciones viajan por stdin y se preparan antes de aplicarse: la app
//  conserva los bytes de la preparación y los devuelve con la confirmación.
//

import Foundation

/// Categorías que publica el backend. El texto coincide con el prefijo del id.
public enum CategoriaElementoActualizable: String, Codable, Sendable, CaseIterable, Identifiable {
    case motor, runtime, nodo, modelo

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .motor: TextosZona02e.t("core.b21-servicios.motor")
        case .runtime: TextosZona02e.t("core.r4-actualizaciones-elemento.entorno")
        case .nodo: TextosZona02e.t("core.r4-actualizaciones-elemento.nodo-comfyui")
        case .modelo: TextosZona02e.t("core.civitai.tipo-modelo")
        }
    }

    public var plural: String {
        switch self {
        case .motor: TextosZona02e.t("barra.subpanel.motores")
        case .runtime: TextosZona02e.t("core.r4-actualizaciones-elemento.entornos")
        case .nodo: TextosZona02e.t("core.r4-actualizaciones-elemento.nodos-comfyui-2")
        case .modelo: TextosZona02e.t("core.configuracion-almacenamiento.modelos")
        }
    }

    /// Plural en minúscula para frases. Conserva los nombres propios (ComfyUI):
    /// `lowercased()` sobre `plural` los rompería.
    public var pluralEnMinuscula: String {
        switch self {
        case .motor: TextosZona02e.t("core.r4-actualizaciones-elemento.motores-minuscula")
        case .runtime: TextosZona02e.t("core.r4-actualizaciones-elemento.entornos-minuscula")
        case .nodo: TextosZona02e.t("core.r4-actualizaciones-elemento.nodos-comfyui")
        case .modelo: TextosZona02e.t("core.r4-actualizaciones-elemento.modelos-minuscula")
        }
    }
}

/// Canales de actualización. `fijado` exige la versión que se conserva.
public enum CanalElementoActualizable: String, Codable, Sendable, CaseIterable, Identifiable {
    case estable, beta, fijado

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .estable: TextosZona02e.t("core.r4-actualizaciones-elemento.estable")
        case .beta: "Beta"
        case .fijado: TextosZona02e.t("core.r4-actualizaciones-elemento.fijado")
        }
    }
}

/// Una acción que el backend declara para el elemento, con su motivo si no se puede.
public struct AccionElementoActualizable: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let habilitada: Bool
    public let motivo: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        habilitada = (try? c.decode(Bool.self, forKey: .habilitada)) ?? true
        motivo = try c.decodeIfPresent(String.self, forKey: .motivo)
    }

    private enum CodingKeys: String, CodingKey { case id, habilitada, motivo }

    public func accion(_ nombre: String) -> AccionElementoActualizable? {
        id == nombre ? self : nil
    }
}

/// Riesgo declarado por el backend; se muestra antes de actuar.
public struct RiesgoElementoActualizable: Decodable, Sendable, Equatable {
    public let pesos: Bool
    public let reinicio: Bool
    public let enUso: Int?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pesos = (try? c.decode(Bool.self, forKey: .pesos)) ?? false
        reinicio = (try? c.decode(Bool.self, forKey: .reinicio)) ?? false
        let procesos = try? c.decode([Int].self, forKey: .enUso)
        enUso = procesos?.count
    }

    private enum CodingKeys: String, CodingKey {
        case pesos, reinicio
        case enUso = "en_uso"
    }
}

/// Estado visible de la autorización automática del elemento.
public struct AutorizacionElementoActualizable: Decodable, Sendable, Equatable {
    public let estado: String
    public let motivo: String?
    public let fechaAlta: String?

    public var titulo: String {
        switch estado {
        case "autorizada": TextosZona02e.t("core.r4-actualizaciones-elemento.autorizada")
        case "sin_autorizacion": TextosZona02e.t("core.r4-actualizaciones-elemento.sin-autorizacion")
        case "revocada": TextosZona02e.t("core.r4-actualizaciones-elemento.revocada")
        case "caducada": TextosZona02e.t("core.r4-actualizaciones-elemento.caducada")
        case "desactivada": TextosZona02e.t("core.aceleracion-apple-silicon-contratos.desactivada")
        case "fijada": TextosZona02e.t("core.r4-actualizaciones-elemento.fijada")
        default: PalabrasServicio.texto(estado)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case estado, motivo
        case fechaAlta = "fecha_alta"
    }
}

/// Política persistida de un elemento; la autorización viaja aparte.
public struct PoliticaElementoActualizable: Decodable, Sendable, Equatable {
    public let canal: String
    public let fijada: TextoFlexible?
    public let automatico: Bool
    public let autorizacion: AutorizacionElementoActualizable?
    public let actualizado: String?
}

/// Un elemento instalable y actualizable tal como lo publica el backend.
public struct ElementoActualizable: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let categoria: CategoriaElementoActualizable
    public let nombre: String
    public let seccion: String?
    public let clase: String?
    public let gestion: String?
    public let entorno: String?
    public let habilitado: Bool?
    public let instalada: TextoFlexible?
    public let disponible: TextoFlexible?
    public let canal: String
    public let fijada: TextoFlexible?
    public let automatico: Bool
    public let estado: String
    public let detalle: String?
    public let comprobado: TextoFlexible?
    public let publicado: TextoFlexible?
    public let requisitos: Int?
    public let acciones: [AccionElementoActualizable]
    public let riesgo: RiesgoElementoActualizable?
    public let autorizacion: AutorizacionElementoActualizable?

    public var canalVisible: CanalElementoActualizable {
        CanalElementoActualizable(rawValue: canal) ?? .estable
    }

    public var versionInstalada: String? { instalada?.texto }
    public var versionDisponible: String? { disponible?.texto }
    public var versionFijada: String? { canal == "fijado" ? fijada?.texto : nil }

    public var esFijado: Bool { canal == "fijado" }

    public func accion(_ nombre: String) -> AccionElementoActualizable? {
        acciones.first { $0.id == nombre }
    }

    public var permiteActualizar: Bool { accion("actualizar")?.habilitada == true }
    public var permiteRevertir: Bool { accion("revertir")?.habilitada == true }
    public var permiteComprobar: Bool { accion("comprobar")?.habilitada == true }
    public var permiteHistorial: Bool { accion("historial")?.habilitada == true }

    /// Texto de estado en lenguaje de usuario; el motivo exacto queda en el detalle.
    public var estadoVisible: String {
        switch estado {
        case "al_dia": TextosZona02e.t("core.r4-actualizaciones-elemento.dia")
        case "actualizacion": TextosZona02e.t("core.notificacion.actualizacion.titulo")
        case "sin_datos": TextosZona02e.t("barra.perfil.sin-datos")
        case "fijado": TextosZona02e.t("core.r4-actualizaciones-elemento.fijado")
        case "reciente": TextosZona02e.t("core.r4-actualizaciones-elemento.revision-reciente")
        case "retirado": TextosZona02e.t("core.r4-actualizaciones-elemento.retirado-origen")
        case "requiere_cuenta": TextosZona02e.t("core.r4-actualizaciones-elemento.requiere-cuenta")
        case "sin_origen": TextosZona02e.t("core.r4-actualizaciones-elemento.sin-origen")
        case "bloqueado": TextosZona02e.t("core.r4-actualizaciones-elemento.bloqueado")
        case "error": TextosZona02e.t("core.r4-actualizaciones-elemento.error-comprobar")
        case "revertido": TextosZona02e.t("core.r4-actualizaciones-elemento.en-espera")
        default: PalabrasServicio.texto(estado)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, categoria, nombre, seccion, clase, gestion, entorno, habilitado, instalada, disponible,
             canal, fijada, automatico, estado, detalle, comprobado, publicado, requisitos, acciones,
             riesgo, autorizacion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        categoria = (try? c.decode(CategoriaElementoActualizable.self, forKey: .categoria))
            ?? Self.categoriaDe(id) ?? .motor
        nombre = (try? c.decode(String.self, forKey: .nombre)) ?? id
        seccion = try c.decodeIfPresent(String.self, forKey: .seccion)
        clase = try c.decodeIfPresent(String.self, forKey: .clase)
        gestion = try c.decodeIfPresent(String.self, forKey: .gestion)
        entorno = try c.decodeIfPresent(String.self, forKey: .entorno)
        habilitado = try c.decodeIfPresent(Bool.self, forKey: .habilitado)
        instalada = try c.decodeIfPresent(TextoFlexible.self, forKey: .instalada)
        disponible = try c.decodeIfPresent(TextoFlexible.self, forKey: .disponible)
        canal = (try? c.decode(String.self, forKey: .canal)) ?? "estable"
        fijada = try c.decodeIfPresent(TextoFlexible.self, forKey: .fijada)
        automatico = (try? c.decode(Bool.self, forKey: .automatico)) ?? false
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "sin_datos"
        detalle = try c.decodeIfPresent(String.self, forKey: .detalle)
        comprobado = try? c.decodeIfPresent(TextoFlexible.self, forKey: .comprobado)
        publicado = try? c.decodeIfPresent(TextoFlexible.self, forKey: .publicado)
        requisitos = try? c.decodeIfPresent(Int.self, forKey: .requisitos)
        acciones = (try? c.decode([AccionElementoActualizable].self, forKey: .acciones)) ?? []
        riesgo = try? c.decodeIfPresent(RiesgoElementoActualizable.self, forKey: .riesgo)
        autorizacion = try? c.decodeIfPresent(AutorizacionElementoActualizable.self, forKey: .autorizacion)
    }

    private static func categoriaDe(_ id: String) -> CategoriaElementoActualizable? {
        CategoriaElementoActualizable(rawValue: String(id.split(separator: ":", maxSplits: 1).first ?? ""))
    }
}

/// Inventario completo o de una categoría. `problemas` solo llega tras comprobar.
public struct RespuestaElementosActualizables: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let generado: String?
    public let elementos: [ElementoActualizable]
    public let comprobado: String?
    public let problemas: [ProblemaComprobacionElemento]
    public let error: ErrorContrato

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        generado = try c.decodeIfPresent(String.self, forKey: .generado)
        elementos = (try? c.decode([ElementoActualizable].self, forKey: .elementos)) ?? []
        comprobado = try c.decodeIfPresent(String.self, forKey: .comprobado)
        problemas = (try? c.decode([ProblemaComprobacionElemento].self, forKey: .problemas)) ?? []
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }

    private enum CodingKeys: String, CodingKey {
        case estado, generado, elementos, comprobado, problemas, error
        case versionContrato = "version_contrato"
    }
}

public struct ProblemaComprobacionElemento: Decodable, Sendable, Equatable {
    public let elemento: String
    public let mensaje: String
}

/// Impacto que la app enseña ANTES de aplicar: tamaño, servicios y pesos.
public struct ImpactoElementoActualizacion: Decodable, Sendable, Equatable {
    public let tipo: String?
    public let de: TextoFlexible?
    public let a: TextoFlexible?
    public let bytes: Int64?
    public let pesos: Bool?
    public let reinicio: Bool?
    public let conserva: String?
    public let procesos: [Int]?
    public let requisitos: RequisitosImpactoActualizacion?
    public let versiones: [TextoFlexible]?
    public let lockfile: String?
    public let comfyuiActivo: Bool?
    public let habilitado: Bool?
    public let simulado: Bool?
    public let mlx: MlxImpactoActualizacion?

    private enum CodingKeys: String, CodingKey {
        case tipo, de, a, bytes, pesos, reinicio, conserva, procesos, requisitos, versiones, lockfile,
             habilitado, simulado, mlx
        case comfyuiActivo = "comfyui_activo"
    }
}

public struct RequisitosImpactoActualizacion: Decodable, Sendable, Equatable {
    public let anadidos: [String]
    public let quitados: [String]
    public let instalados: Bool?

    private enum CodingKeys: String, CodingKey {
        case anadidos, quitados, instalados
    }
}

public struct MlxImpactoActualizacion: Decodable, Sendable, Equatable {
    public let de: TextoFlexible?
    public let a: TextoFlexible?
}

/// Snapshot previsto por la preparación (aún no creado).
public struct SnapshotPrevistoActualizacion: Decodable, Sendable, Equatable {
    public let seCreara: Bool
    public let contenido: String?

    private enum CodingKeys: String, CodingKey {
        case contenido
        case seCreara = "se_creara"
    }
}

/// Confirmación ligada a la huella; la firma la añade la app al confirmar.
public struct ConfirmacionElementoActualizacion: Decodable, Sendable, Equatable {
    public let requerida: Bool
    public let huella: String
    public let confirmado: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requerida = (try? c.decode(Bool.self, forKey: .requerida)) ?? true
        huella = (try? c.decode(String.self, forKey: .huella)) ?? ""
        confirmado = (try? c.decode(Bool.self, forKey: .confirmado)) ?? false
    }

    private enum CodingKeys: String, CodingKey { case requerida, huella, confirmado }
}

/// Respuesta de `preparar` (y de `canal`): nada se ha ejecutado todavía.
public struct RespuestaPrepararElemento: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let elemento: String
    public let categoria: String?
    public let accion: String
    public let estado: String
    public let impacto: ImpactoElementoActualizacion?
    public let snapshot: SnapshotPrevistoActualizacion?
    public let confirmacion: ConfirmacionElementoActualizacion?
    public let efectos: [String]
    public let detalle: String?
    public let simulado: Bool
    public let error: ErrorContrato

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        elemento = (try? c.decode(String.self, forKey: .elemento)) ?? ""
        categoria = try c.decodeIfPresent(String.self, forKey: .categoria)
        accion = (try? c.decode(String.self, forKey: .accion)) ?? "actualizar"
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        impacto = try? c.decodeIfPresent(ImpactoElementoActualizacion.self, forKey: .impacto)
        snapshot = try? c.decodeIfPresent(SnapshotPrevistoActualizacion.self, forKey: .snapshot)
        confirmacion = try? c.decodeIfPresent(ConfirmacionElementoActualizacion.self, forKey: .confirmacion)
        efectos = (try? c.decode([String].self, forKey: .efectos)) ?? []
        detalle = try c.decodeIfPresent(String.self, forKey: .detalle)
        simulado = (try? c.decode(Bool.self, forKey: .simulado)) ?? false
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }

    private enum CodingKeys: String, CodingKey {
        case elemento, categoria, accion, estado, impacto, snapshot, confirmacion, efectos, detalle,
             simulado, error
        case versionContrato = "version_contrato"
    }
}

/// Respuesta de `canal`: la política ya guardada con su confirmación si hacía falta.
public struct RespuestaCanalElemento: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let elemento: String
    public let estado: String
    public let canal: String?
    public let fijada: TextoFlexible?
    public let automatico: Bool?
    public let politica: PoliticaElementoActualizable?
    public let confirmacion: ConfirmacionElementoActualizacion?
    public let efectos: [String]
    public let error: ErrorContrato

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        elemento = (try? c.decode(String.self, forKey: .elemento)) ?? ""
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        canal = try c.decodeIfPresent(String.self, forKey: .canal)
        fijada = try c.decodeIfPresent(TextoFlexible.self, forKey: .fijada)
        automatico = try c.decodeIfPresent(Bool.self, forKey: .automatico)
        politica = try? c.decodeIfPresent(PoliticaElementoActualizable.self, forKey: .politica)
        confirmacion = try? c.decodeIfPresent(ConfirmacionElementoActualizacion.self, forKey: .confirmacion)
        efectos = (try? c.decode([String].self, forKey: .efectos)) ?? []
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }

    private enum CodingKeys: String, CodingKey {
        case elemento, estado, canal, fijada, automatico, politica, confirmacion, efectos, error
        case versionContrato = "version_contrato"
    }
}

/// Valor por defecto de cada categoría; un elemento sin política propia lo hereda.
public struct PoliticaGlobalActualizaciones: Decodable, Sendable, Equatable {
    public var motor: Bool
    public var runtime: Bool
    public var nodo: Bool
    public var modelo: Bool
    public let actualizado: String?

    public func valor(_ categoria: CategoriaElementoActualizable) -> Bool {
        switch categoria {
        case .motor: motor
        case .runtime: runtime
        case .nodo: nodo
        case .modelo: modelo
        }
    }

    public mutating func fijar(_ categoria: CategoriaElementoActualizable, _ valor: Bool) {
        switch categoria {
        case .motor: motor = valor
        case .runtime: runtime = valor
        case .nodo: nodo = valor
        case .modelo: modelo = valor
        }
    }
}

public struct RespuestaPoliticaActualizaciones: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let global: PoliticaGlobalActualizaciones?
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case estado, global, error
        case versionContrato = "version_contrato"
    }
}

/// Fase real de la última operación de un elemento.
public struct RespuestaProgresoElemento: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let elemento: String?
    public let accion: String?
    public let fase: String?
    public let detalle: String?
    public let desde: String?
    public let actualizado: String?
    public let cancelacionSolicitada: Bool
    public let error: ErrorContrato

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "sin_progreso"
        elemento = try c.decodeIfPresent(String.self, forKey: .elemento)
        accion = try c.decodeIfPresent(String.self, forKey: .accion)
        fase = try c.decodeIfPresent(String.self, forKey: .fase)
        detalle = try c.decodeIfPresent(String.self, forKey: .detalle)
        desde = try c.decodeIfPresent(String.self, forKey: .desde)
        actualizado = try c.decodeIfPresent(String.self, forKey: .actualizado)
        cancelacionSolicitada = (try? c.decode(Bool.self, forKey: .cancelacionSolicitada)) ?? false
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }

    public var hayProgreso: Bool { estado == "ok" && fase != nil }

    public var faseVisible: String {
        switch fase {
        case "instantanea": TextosZona02e.t("core.r4-actualizaciones-elemento.creando-instantanea")
        case "ejecutando": TextosZona02e.t("core.r4-actualizaciones-elemento.aplicando-cambio")
        case "verificando": TextosZona02e.t("core.r4-actualizaciones-elemento.comprobando-responde")
        case "terminado": TextosZona02e.t("core.r4-actualizaciones-elemento.terminado")
        case "fallido": TextosZona02e.t("core.r4-actualizaciones-elemento.fallo")
        case "revertido": TextosZona02e.t("core.r4-actualizaciones-elemento.revertido")
        case "cancelado": TextosZona02e.t("core.r4-actualizaciones-elemento.cancelado")
        case nil: TextosZona02e.t("core.r4-actualizaciones-elemento.sin-operacion")
        default: fase.map { PalabrasServicio.texto($0) } ?? TextosZona02e.t("core.r4-actualizaciones-elemento.sin-operacion")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case estado, elemento, accion, fase, detalle, desde, actualizado, error
        case cancelacionSolicitada = "cancelacion_solicitada"
        case versionContrato = "version_contrato"
    }
}

/// Entrada de historial: instantánea del propio elemento o del conjunto de nodos.
public struct SnapshotElementoActualizacion: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let creado: String?
    public let motivo: String?
    public let huella: String?
    public let clase: String?
    public let de: TextoFlexible?
    public let versiones: [TextoFlexible]?
    public let dists: Int?
    public let nodos: Int?
    public let ilegible: Bool?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        creado = try c.decodeIfPresent(String.self, forKey: .creado)
        motivo = try c.decodeIfPresent(String.self, forKey: .motivo)
        huella = try c.decodeIfPresent(String.self, forKey: .huella)
        clase = try c.decodeIfPresent(String.self, forKey: .clase)
        de = try c.decodeIfPresent(TextoFlexible.self, forKey: .de)
        versiones = try? c.decodeIfPresent([TextoFlexible].self, forKey: .versiones)
        dists = try? c.decodeIfPresent(Int.self, forKey: .dists)
        nodos = try? c.decodeIfPresent(Int.self, forKey: .nodos)
        ilegible = try? c.decodeIfPresent(Bool.self, forKey: .ilegible)
    }

    private enum CodingKeys: String, CodingKey {
        case id, creado, motivo, huella, clase, de, versiones, dists, nodos, ilegible
    }
}

public struct RespuestaHistorialElemento: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let elemento: String?
    public let snapshots: [SnapshotElementoActualizacion]
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case estado, elemento, snapshots, error
        case versionContrato = "version_contrato"
    }
}

/// Resultado de aplicar: `revertido` indica que la vuelta atrás ya ocurrió.
public struct RespuestaAplicarElemento: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let elemento: String?
    public let estado: String
    public let revertido: Bool
    public let cancelado: Bool
    public let simulado: Bool
    public let efectos: [String]
    public let detalle: String?
    public let error: ErrorContrato

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        elemento = try c.decodeIfPresent(String.self, forKey: .elemento)
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        revertido = (try? c.decode(Bool.self, forKey: .revertido)) ?? false
        cancelado = (try? c.decode(Bool.self, forKey: .cancelado)) ?? false
        simulado = (try? c.decode(Bool.self, forKey: .simulado)) ?? false
        efectos = (try? c.decode([String].self, forKey: .efectos)) ?? []
        detalle = try c.decodeIfPresent(String.self, forKey: .detalle)
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }

    private enum CodingKeys: String, CodingKey {
        case elemento, estado, revertido, cancelado, simulado, efectos, detalle, error
        case versionContrato = "version_contrato"
    }
}

/// Confirmación que viaja en el alta de la política (y en las mutaciones que la exigen).
public struct ConfirmacionEnvioElemento: Encodable, Sendable {
    public let confirmado: Bool
    public let huella: String
    public let firma: DatosFirmaBrida?

    public init(confirmado: Bool, huella: String, firma: DatosFirmaBrida? = nil) {
        self.confirmado = confirmado
        self.huella = huella
        self.firma = firma
    }
}

/// Formas de entrada que la app envía por stdin. `simulacion` solo la honra el
/// backend dentro de su aislamiento de pruebas; en producción no cambia nada.
public struct EntradaActualizacionesElemento: Encodable, Sendable {
    public var elemento: String?
    public var categoria: String?
    public var accion: String?
    public var canal: String?
    public var fijada: String?
    public var automatico: Bool?
    public var simulacion: Bool?
    public var categorias: [String: Bool]?
    public var confirmacion: ConfirmacionEnvioElemento?

    public init(elemento: String? = nil, categoria: String? = nil, accion: String? = nil,
                canal: String? = nil, fijada: String? = nil, automatico: Bool? = nil,
                simulacion: Bool? = nil, categorias: [String: Bool]? = nil,
                confirmacion: ConfirmacionEnvioElemento? = nil) {
        self.elemento = elemento
        self.categoria = categoria
        self.accion = accion
        self.canal = canal
        self.fijada = fijada
        self.automatico = automatico
        self.simulacion = simulacion
        self.categorias = categorias
        self.confirmacion = confirmacion
    }

    public func datosJSON() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(Cuerpo(versionContrato: 1, elemento: elemento, categoria: categoria,
                                           accion: accion, canal: canal, fijada: fijada, automatico: automatico,
                                           simulacion: simulacion, categorias: categorias,
                                           confirmacion: confirmacion)))
            ?? Data("{\"version_contrato\":1}".utf8)
    }

    private struct Cuerpo: Encodable {
        let versionContrato: Int
        let elemento: String?
        let categoria: String?
        let accion: String?
        let canal: String?
        let fijada: String?
        let automatico: Bool?
        let simulacion: Bool?
        let categorias: [String: Bool]?
        let confirmacion: ConfirmacionEnvioElemento?

        private enum CodingKeys: String, CodingKey {
            case elemento, categoria, accion, canal, fijada, automatico, simulacion, categorias, confirmacion
            case versionContrato = "version_contrato"
        }
    }
}
