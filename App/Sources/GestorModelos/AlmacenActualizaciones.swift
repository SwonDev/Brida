//
//  AlmacenActualizaciones.swift — actualización de modelos
//
//  Lectura de `actualizaciones`: caché, jamás «--refrescar». La persona puede
//  pedir otra comprobación con `comprobar`, la misma orden de Motores.
//  Preparación `actualizar-modelo`: no descarga ni ejecuta nada; conserva el
//  plan y la huella que devuelva el backend. La ejecución solo pasa con esa
//  huella, disparada por la persona.
//
//  Ningún campo de los del backend se reescribe aquí: lo que no llega se dice
//  ausente, nunca se inventa.
//

import Foundation
import GestorModelosCore
import Observation

/// Fase de la lectura de actualizaciones.
public enum FaseActualizaciones: Sendable, Equatable {
    case inicial
    case cargando
    case listo
    case vacio
    case fallo(String)

    /// El listado está presente y no falló; las filas solo se muestran así.
    public var hayDatos: Bool { self == .listo }
}

/// Fase del panel de preparación de la actualización.
public enum FasePreparacion: Sendable, Equatable {
    case inactivo
    case preparando
    case listo
    case fallo(String)
}

/// Fase de la comprobación que pide la persona.
public enum FaseComprobacion: Sendable, Equatable {
    case inactivo
    case comprobando
    /// Terminó, pero sin poder decir nada nuevo del modelo por el que se preguntó.
    case nota(String)
    case fallo(String)
}

@Observable
@MainActor
public final class AlmacenActualizaciones {
    public let cliente: BackendCliente
    let firmador: any FirmadorConfirmacionesBrida

    public private(set) var fase: FaseActualizaciones = .inicial
    /// La salida del backend tal cual; nunca rehecha a partir de ella.
    public private(set) var respuesta: RespuestaActualizaciones?
    /// Motivo legible del último fallo de lectura; `nil` en éxito.
    public private(set) var motivo: String?

    public private(set) var comprobacion: FaseComprobacion = .inactivo

    /// El plan preparado para el modelo mostrada; `nil` si no hay ninguno.
    public private(set) var preparacion: RespuestaActualizarModelo?
    public private(set) var fasePreparacion: FasePreparacion = .inactivo
    /// Resultado de la última ejecución confirmada; se limpia al cambiar de modelo.
    public private(set) var ultimaEjecucion: RespuestaActualizarModelo?

    @ObservationIgnored private var leyendo = false

    public convenience init(cliente: BackendCliente = BackendCliente()) {
        self.init(cliente: cliente, firmador: FirmaBrida.compartida)
    }

    init(cliente: BackendCliente, firmador: any FirmadorConfirmacionesBrida) {
        self.cliente = cliente
        self.firmador = firmador
    }

    // MARK: Lectura

    /// Lee «actualizaciones --json» (caché, nunca «--refrescar»). Una lectura ya
    /// en curso no se duplica; las llamadas repetidas releen el caché.
    public func cargar() async {
        guard !leyendo else { return }
        leyendo = true
        defer { leyendo = false }
        // Lo ya leído sigue a la vista mientras llega lo nuevo.
        if respuesta == nil { fase = .cargando }
        motivo = nil
        do {
            let respuesta = try await cliente.actualizaciones()
            switch respuesta.error {
            case .ninguno:
                if respuesta.estado != "ok" {
                    self.respuesta = nil
                    motivo = TextosZona02a.t("zona02a.almacenactualizacionesswift.001", String(describing: (respuesta.estado)))
                    fase = .fallo(motivo!)
                    return
                }
                await recibir(respuesta)
            case .fallo(let codigo, let mensaje):
                self.respuesta = nil
                motivo = TextosZona02a.t("zona02a.almacenactualizacionesswift.002", String(describing: (codigo)), String(describing: (mensaje)))
                fase = .fallo(motivo!)
            }
        } catch {
            self.respuesta = nil
            motivo = Self.texto(TextosZona02a.t("zona02a.almacenactualizacionesswift.003"), error: error)
            fase = .fallo(motivo ?? TextosZona02a.t("zona02a.almacenactualizacionesswift.004"))
        }
    }

    private func recibir(_ respuesta: RespuestaActualizaciones) async {
        self.respuesta = respuesta
        fase = respuesta.modelos.isEmpty ? .vacio : .listo
        if AvisosSistemaBrida.disponible {
            let disponibles = respuesta.modelos
                .filter { $0.estado == "actualizacion" }
                .map(\.id)
            await NotificacionesBrida.compartidas.actualizacionesDisponibles(disponibles)
        }
    }

    /// Comprueba ahora si los modelos instalados tienen versiones nuevas; no descarga ninguna. Usa Internet: solo la
    /// lanza la persona, desde la ficha de `modeloId`. Si no sirve para ese modelo, se dice por qué, y lo que se sabía
    /// sigue a la vista.
    public func comprobar(modeloId: String) async {
        guard comprobacion != .comprobando else { return }
        comprobacion = .comprobando
        do {
            let hecha = try await cliente.comprobarElementos(.modelo)
            if case let .fallo(codigo, mensaje) = hecha.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            if let problema = hecha.problemas.first(where: { $0.elemento == "modelo" }) {
                throw ErrorBackend.fallo(codigo: "comprobacion", mensaje: problema.mensaje)
            }
            let respuesta = try await cliente.actualizaciones()
            if case let .fallo(codigo, mensaje) = respuesta.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            await recibir(respuesta)
            if respuesta.omitida == true {
                comprobacion = .fallo(TextosZona02a.t("ficha.mapa.sin-comprobar.desconocido"))
            } else if !["al_dia", "actualizacion"].contains(modelo(id: modeloId)?.estado) {
                comprobacion = .nota(TextosZona02a.t("ficha.mapa.comprobar-sigue"))
            } else {
                comprobacion = .inactivo
            }
        } catch {
            comprobacion = .fallo(TextosZona02a.t("ficha.mapa.comprobar-fallo", ErrorLegible.causaEnFrase(error)))
        }
    }

    /// El dato de un modelo concreto: `id` del backend tal cual lo da
    /// `actualizaciones`.
    public func modelo(id: String) -> ModeloActualizacion? {
        respuesta?.modelos.first { $0.id == id }
    }

    // MARK: Preparación

    /// Prepara la actualización de un modelo: no descarga ni ejecuta nada.
    /// Cualquier fallo se conserva como motivo; nunca se lanza nada.
    public func preparar(modeloId: String) async {
        guard fasePreparacion != .preparando else { return }
        fasePreparacion = .preparando
        preparacion = nil
        do {
            let respuesta = try await cliente.actualizarModeloPreparar(modeloId: modeloId)
            preparacion = respuesta
            if tienePlanConfirmado(respuesta) {
                fasePreparacion = .listo
            } else {
                fasePreparacion = .fallo(Self.motivoPreparacion(respuesta))
            }
        } catch {
            preparacion = nil
            fasePreparacion = .fallo(Self.texto(TextosZona02a.t("zona02a.almacenactualizacionesswift.005"), error: error))
        }
    }

    /// Confirma y ejecuta la actualización con la huella del backend. Solo la
    /// dispara la persona al confirmar; sin huella no se lanza nada.
    @discardableResult
    func ejecutar(modeloId: String, huella: String,
                  confirmacion humana: ConfirmacionHumana?) async -> RespuestaActualizarModelo? {
        // Un segundo clic mientras está en curso no la repite ni la invalida.
        if fasePreparacion == .preparando { return nil }
        guard !huella.isEmpty, fasePreparacion == .listo,
              preparacion?.plan != nil, preparacion?.confirmacion?.huella == huella else {
            fasePreparacion = .fallo(TextosZona02a.t("zona02a.almacenactualizacionesswift.006"))
            return nil
        }
        fasePreparacion = .preparando
        do {
            let firma = try await firmador.firmar(
                accion: AccionFirmableBrida.actualizarModeloEjecutar.rawValue, huella: huella,
                confirmacion: humana
            )
            guard fasePreparacion == .preparando,
                  preparacion?.plan != nil, preparacion?.confirmacion?.huella == huella else {
                return nil
            }
            let respuesta = try await cliente.actualizarModeloEjecutar(
                modeloId: modeloId, huella: huella, firma: firma
            )
            fasePreparacion = .inactivo
            preparacion = nil
            ultimaEjecucion = respuesta
            return respuesta
        } catch {
            fasePreparacion = .fallo(Self.texto(TextosZona02a.t("zona02a.almacenactualizacionesswift.005"), error: error))
            ultimaEjecucion = nil
            return nil
        }
    }

    /// Descarta el plan preparado sin ejecutar nada (cambio de modelo o cancelación).
    public func cancelarPreparacion() {
        preparacion = nil
        fasePreparacion = .inactivo
    }

    /// Limpia el resultado de la última ejecución y el de la última comprobación (cambio de modelo).
    public func limpiarEjecucion() {
        ultimaEjecucion = nil
        if comprobacion != .comprobando { comprobacion = .inactivo }
    }

    // MARK: Helpers

    /// La preparación solo es confirmarble si trae plan y huella verificable.
    private func tienePlanConfirmado(_ respuesta: RespuestaActualizarModelo) -> Bool {
        let huella = respuesta.confirmacion?.huella ?? ""
        return respuesta.plan != nil && !huella.isEmpty
    }

    private static func motivoPreparacion(_ respuesta: RespuestaActualizarModelo) -> String {
        switch respuesta.error {
        case .ninguno:
            return TextosZona02a.t("zona02a.almacenactualizacionesswift.007")
        case .fallo(let codigo, let mensaje):
            return TextosZona02a.t("zona02a.almacenactualizacionesswift.008", String(describing: (codigo)), String(describing: (mensaje)))
        }
    }

    private static func texto(_ accion: String, error: Error) -> String {
        if let backend = error as? ErrorBackend, case let .fallo(codigo, mensaje) = backend {
            return TextosZona02a.t("zona02a.almacenactualizacionesswift.009", String(describing: (accion)), String(describing: (codigo)), String(describing: (mensaje)))
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("zona02a.almacenactualizacionesswift.010", String(describing: (accion)))
            case .cancelado: return TextosZona02a.t("zona02a.almacenactualizacionesswift.011", String(describing: (accion)))
            case .contratoInvalido: return TextosZona02a.t("zona02a.almacenactualizacionesswift.012")
            case .codigoSalida(let codigo): return TextosZona02a.t("zona02a.almacenactualizacionesswift.013", String(describing: (accion)), String(describing: (codigo)))
            default: return TextosZona02a.t("zona02a.almacenactualizacionesswift.014")
            }
        }
        return TextosZona02a.t("zona02a.almacenactualizacionesswift.014")
    }
}

