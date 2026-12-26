//
//  CargaModelo.swift — estado vivo de la carga de un modelo (`modelo` con
//  ejecución)
//
//  `modelo estado --json` publica el último trabajo `carga_modelo` de cada
//  modelo. La app lo lee mientras hay una carga en marcha (observador acotado,
//  sin Timer en reposo) y lo cruza con `activo` de `estado-app` para saber si el
//  modelo está cargando, cargado, parado o en error.
//

import Foundation

/// Estado del último trabajo de carga tal como lo publica el backend.
public struct EstadoCargaDTO: Codable, Sendable, Equatable {
    public let id: String
    public let jobId: String?
    public let accion: String?
    /// Vocabulario del backend: `aceptado`, `ejecutando`, `completado`, `fallido`, `cancelado`.
    public let estado: String
    @Requerido public var paso: String?
    @Requerido public var mensaje: String?
    @Requerido public var contexto: Int?
    /// Por qué falló, para la app: `timeout`, `memoria`, `sin-respuesta`… Nulo si no falló o si el servicio es anterior.
    public let codigoError: String?
    public let progreso: ProgresoTrabajo?
    public let actualizado: Double?
    /// Cuándo empezó el trabajo, según el gestor. Nulo si el servicio es anterior.
    public let inicio: Double?
    /// «Usé X porque Y», ya en el idioma de la app; solo si la carga acabó con otro motor.
    public let veredicto: String?

    public enum CodingKeys: String, CodingKey {
        case id, accion, estado, paso, mensaje, contexto, progreso, actualizado, inicio, veredicto
        case jobId = "job_id"
        case codigoError = "codigo_error"
    }

    public init(id: String, jobId: String?, accion: String?, estado: String, paso: String?,
                mensaje: String?, contexto: Int?, progreso: ProgresoTrabajo?, actualizado: Double?,
                veredicto: String? = nil, codigoError: String? = nil, inicio: Double? = nil) {
        self.id = id
        self.jobId = jobId
        self.accion = accion
        self.estado = estado
        self.paso = paso
        self.mensaje = mensaje
        self.contexto = contexto
        self.progreso = progreso
        self.actualizado = actualizado
        self.inicio = inicio
        self.veredicto = veredicto
        self.codigoError = codigoError
    }

    public var enCurso: Bool { estado == "aceptado" || estado == "ejecutando" }
    public var fallido: Bool { estado == "fallido" }
    /// Se dejó de esperar a que arrancara, pero nadie lo paró: puede acabar entrando.
    fileprivate var seAgotoLaEspera: Bool { fallido && accion == "cargar" && codigoError == "timeout" }
}

public struct RespuestaModeloEstado: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    @Requerido public var capturado: String?
    public let modelos: [EstadoCargaDTO]
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case capturado, modelos, error
        case versionContrato = "version_contrato"
    }
}

extension ProgresoTrabajo {
    /// «2 de 3 pasos», o «sin progreso» cuando el backend todavía no lo publica.
    public var texto: String {
        guard let hechos, let total else { return TextosZona02e.t("core.carga-modelo.sin-progreso") }
        return TextosZona02e.t("core.carga-modelo.de", hechos, total, unidad ?? "pasos")
    }
}

/// Estado que pinta la interfaz para un modelo: lo vivo manda sobre `activo`.
public enum EstadoCargaModelo: Sendable, Equatable {
    case cargando
    case cargado
    case parado
    case error(String)

    /// Cruza la lectura del inventario con el último trabajo de carga.
    /// Un trabajo en curso gana; un fallo reciente se recuerda hasta el siguiente intento, salvo que el modelo se
    /// cargara después por otro camino (un harness, por ejemplo). Que siga cargado desde antes no lo desmiente: pudo
    /// fallar un «Parar». Si lo que pasó es que tardó más de la cuenta, basta con que una lectura posterior (`leido`)
    /// lo vea en marcha: `cargadoDesde` es cuando empezó a arrancar.
    public init(activo: Bool, cargadoDesde: Int? = nil, leido: Date? = nil, carga: EstadoCargaDTO?) {
        guard let carga else {
            self = activo ? .cargado : .parado
            return
        }
        if carga.enCurso {
            self = .cargando
            return
        }
        let fallo = carga.actualizado ?? .infinity
        let cargadoDespues = activo && (cargadoDesde.map { Double($0) > fallo } ?? false
            || carga.seAgotoLaEspera && (leido?.timeIntervalSince1970 ?? 0) > fallo)
        if carga.fallido, !cargadoDespues {
            self = .error(carga.mensaje ?? TextosZona02e.t("core.acciones-modelo-servicio.accion-no-completo"))
            return
        }
        self = activo ? .cargado : .parado
    }

    public var etiqueta: String {
        switch self {
        case .cargando: return TextosZona02e.t("core.carga-modelo.cargando")
        case .cargado: return TextosZona02e.t("barra.modelo.estado.cargado")
        case .parado: return TextosZona02e.t("barra.motor.estado.parado")
        case .error: return TextosZona02e.t("core.aceleracion-apple-silicon-contratos.error")
        }
    }

    public var estaCargado: Bool {
        if case .cargado = self { return true }
        return false
    }

    /// Texto del motivo del error, para la ficha y el tooltip.
    public var motivoError: String? {
        if case let .error(mensaje) = self { return mensaje }
        return nil
    }

    public var enCurso: Bool {
        if case .cargando = self { return true }
        return false
    }
}
