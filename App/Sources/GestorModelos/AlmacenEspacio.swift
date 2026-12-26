//
//  AlmacenEspacio.swift — desinstalar un motor, conversaciones guardadas y espacio retenido
//
//  Desinstalar tiene tres pasos: la previa, que solo lee; la confirmación de la persona sobre esa previa; y el
//  resultado, que puede ser que el motor quede esperando a dejar de usarse.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenDesinstalarMotor {
    enum Fase: Equatable {
        case leyendo, preparado, desinstalando, terminado
        case fallo(String)
    }

    let cliente: BackendCliente
    let firmador: any FirmadorConfirmacionesBrida

    private(set) var motor: String?
    private(set) var fase: Fase = .leyendo
    private(set) var previa: RespuestaDesinstalarMotor?
    private(set) var resultado: RespuestaDesinstalarMotor?
    /// Motor cuya espera se está anulando, y por qué no se pudo anular la última.
    private(set) var anulando: String?
    private(set) var errorAnular: (motor: String, causa: String)?

    init(cliente: BackendCliente = BackendCliente(),
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida) {
        self.cliente = cliente
        self.firmador = firmador
    }

    func preparar(_ motor: String) async {
        guard fase != .desinstalando else { return }
        self.motor = motor
        fase = .leyendo
        previa = nil
        resultado = nil
        do {
            let respuesta = try await cliente.motorDesinstalarPreparar(motor)
            guard self.motor == motor else { return }
            if case let .fallo(_, mensaje) = respuesta.error {
                fase = .fallo(ErrorLegible.legible(mensaje))
                return
            }
            previa = respuesta
            fase = .preparado
        } catch {
            guard self.motor == motor else { return }
            fase = .fallo(ErrorLegible.causa(error))
        }
    }

    func desinstalar(confirmacion humana: ConfirmacionHumana) async {
        guard fase == .preparado, let previa, let huella = previa.confirmacion?.huella else { return }
        fase = .desinstalando
        do {
            let firma = try await firmador.firmar(
                accion: AccionFirmableBrida.motorDesinstalar.rawValue, huella: huella, confirmacion: humana)
            let respuesta = try await cliente.motorDesinstalar(previa.motor, huella: huella, firma: firma)
            if case let .fallo(_, mensaje) = respuesta.error {
                fase = .fallo(ErrorLegible.legible(mensaje))
                return
            }
            resultado = respuesta
            fase = .terminado
        } catch {
            fase = .fallo(ErrorLegible.causa(error))
        }
    }

    /// El motor que esperaba se queda. `true` si hay que volver a leer el catálogo.
    func dejarInstalado(_ motor: String) async -> Bool {
        guard anulando == nil else { return false }
        anulando = motor
        errorAnular = nil
        defer { anulando = nil }
        do {
            let respuesta = try await cliente.motorDesinstalarCancelar(motor)
            guard case let .fallo(_, mensaje) = respuesta.error else { return true }
            errorAnular = (motor, ErrorLegible.legible(mensaje))
        } catch {
            errorAnular = (motor, ErrorLegible.causa(error))
        }
        return false
    }
}

@Observable
@MainActor
final class AlmacenEspacio {
    let cliente: BackendCliente

    private(set) var conversaciones: RespuestaConversaciones?
    private(set) var errorConversaciones: String?
    private(set) var guardandoLimite = false
    private(set) var retenido: RespuestaEspacioRetenido?

    init(cliente: BackendCliente = BackendCliente()) { self.cliente = cliente }

    func cargar() async {
        async let retenido: Void = cargarRetenido()
        await cargarConversaciones()
        await retenido
    }

    func cargarConversaciones() async {
        await publicar { try await self.cliente.conversaciones() }
    }

    private func cargarRetenido() async {
        do {
            retenido = try await cliente.espacioRetenido()
        } catch {
            retenido = nil   // es un aviso: sin poder mirarlo no hay nada que contar
        }
    }

    /// `nil`: que lo calcule Brida.
    func fijarLimite(gib: Int?) async {
        guard !guardandoLimite else { return }
        guardandoLimite = true
        defer { guardandoLimite = false }
        await publicar { try await self.cliente.conversacionesLimite(gib: gib) }
    }

    private func publicar(_ pedir: () async throws -> RespuestaConversaciones) async {
        do {
            let respuesta = try await pedir()
            if case let .fallo(_, mensaje) = respuesta.error {
                errorConversaciones = ErrorLegible.legible(mensaje)
                return
            }
            conversaciones = respuesta
            errorConversaciones = nil
        } catch {
            errorConversaciones = ErrorLegible.causa(error)
        }
    }
}
