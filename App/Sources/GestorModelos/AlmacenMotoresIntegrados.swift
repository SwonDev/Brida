//
//  AlmacenMotoresIntegrados.swift — motores descubiertos por Brida
//
//  Cada orden devuelve el contrato completo: tras activar, retirar o cambiar la política
//  no hace falta una segunda lectura.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenMotoresIntegrados {
    enum Fase: Equatable {
        case cargando, listo
        case error(String)
    }

    let ejecutor: any EjecutorBackend
    private let firmador: any FirmadorConfirmacionesBrida

    private(set) var fase: Fase = .cargando
    private(set) var automatica = true
    private(set) var motores: [MotorIntegrado] = []
    private(set) var ocupado = false
    /// Fallo de una acción: la lista que ya se veía se conserva.
    private(set) var fallo: String?

    init(ejecutor: any EjecutorBackend = BackendProcessRunner(),
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida) {
        self.ejecutor = ejecutor
        self.firmador = firmador
    }

    func cargar() async { await pedir(.motoresIntegrados) }

    func retirar(_ id: String) async { await pedir(.motorIntegradoRetirar(id)) }

    /// Activa un motor fuera del catálogo de confianza: firma la huella de lo que la persona vio.
    func activar(_ motor: MotorIntegrado, confirmacion humana: ConfirmacionHumana?) async {
        guard !ocupado, let huella = motor.confirmacion?.huella else { return }
        ocupado = true
        defer { ocupado = false }
        let stdin: Data
        do {
            let firma = try await firmador.firmar(accion: AccionFirmableBrida.motorInstalar.rawValue,
                                                  huella: huella, confirmacion: humana)
            stdin = try JSONSerialization.data(withJSONObject: [
                "version_contrato": 1,
                "confirmacion": ["confirmado": true, "huella": huella, "firma": try firma.objetoJSON()],
            ])
        } catch {
            fallo = TextosZona02a.t("zona02a.almacenmotoresintegradosswift.001")
            return
        }
        await enviar(.motorIntegradoActivar(motor.id), stdin: stdin)
    }

    func cambiarPolitica(automatica: Bool) async {
        await pedir(automatica ? .motoresIntegracionActivar : .motoresIntegracionDesactivar)
    }

    private func pedir(_ orden: OrdenBackend) async {
        guard !ocupado else { return }
        ocupado = true
        defer { ocupado = false }
        await enviar(orden, stdin: nil)
    }

    private func enviar(_ orden: OrdenBackend, stdin: Data?) async {
        do {
            let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: stdin)
            aplicar(try JSONDecoder().decode(RespuestaMotoresIntegrados.self, from: respuesta.datos))
        } catch {
            fallar(AlmacenNovedadesMotores.texto(error))
        }
    }

    /// Aplica un sobre ya leído; también lo usa la semilla de capturas.
    func aplicar(_ datos: RespuestaMotoresIntegrados) {
        if case let .fallo(_, mensaje) = datos.error {
            fallar(ErrorLegible.legible(mensaje))
            return
        }
        automatica = datos.automatica ?? automatica
        motores = datos.motores ?? []
        fallo = nil
        fase = .listo
    }

    /// Solo para la captura del estado de error.
    func reiniciar() {
        fase = .cargando
        motores = []
    }

    private func fallar(_ mensaje: String) {
        if fase == .listo {
            fallo = mensaje
        } else {
            fase = .error(mensaje)
        }
    }
}
