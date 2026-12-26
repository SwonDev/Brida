//
//  ActualizacionConfirmarDobleClicTests.swift — dos clics en «Confirmar y actualizar»
//
//  Un segundo clic mientras la actualización está en curso no la repite ni la
//  invalida. El cliente y el firmador son dobles: no se descarga ni se actualiza nada.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

/// Respuesta sintética de `actualizar-modelo` (preparación y ejecución), igual a la de ActualizarModeloTests.
private enum RespuestaSintetica {
    nonisolated static let actualizacion = """
    {"version_contrato": 1, "estado": "ok", "error": null,
     "plan": {"modelo_id": "hy4-flash", "origen": "huggingface", "repo": "Jundot/Hy4-flash-oQ4h-mtp",
              "de": {"revision": "6255edf3c073313496b68b5b4405bc3837ec391a"},
              "a": {"revision": "a1b2c3d4e5f6"},
              "archivos": [{"nombre": "model.gguf", "bytes": 100, "sha256": "abc123", "reutilizado": false}],
              "bytes_a_descargar": 100, "destino": "/algo", "cabe_ahora": true},
     "conserva": {"contexto": 8192, "ajustes": ["contexto:8192"]},
     "anterior": {"revision": "6255edf3c073313496b68b5b4405bc3837ec391a", "ruta": "/anterior",
                  "bytes": 100, "borrable": true, "huella_borrado": "h-b"},
     "efectos": ["cambio de revisión"],
     "confirmacion": {"requerida": true, "huella": "H", "confirmado": true},
     "propagacion": {"automatizacion": null, "estado": "no_aplica", "destinos": [], "iniciada_por_app": false}}
    """
}

nonisolated private final class CuentaLlamadas: @unchecked Sendable {
    private let cerradura = NSLock()
    private var valor = 0
    func siguiente() -> Int {
        cerradura.lock()
        defer { cerradura.unlock() }
        valor += 1
        return valor
    }
    func total() -> Int {
        cerradura.lock()
        defer { cerradura.unlock() }
        return valor
    }
}

/// Firmador que se queda a mitad de `firmar` hasta que la prueba lo suelta, para que el segundo clic llegue en vuelo.
nonisolated private final class FirmadorConPuerta: FirmadorConfirmacionesBrida, @unchecked Sendable {
    private let cerradura = NSLock()
    private var pendiente: CheckedContinuation<Void, Never>?
    private var avisosEntrada: [CheckedContinuation<Void, Never>] = []
    private var entro = false
    private let base = FirmadorFalsoBrida()

    func claveLocal() async throws -> ClavePublicaFirmaBrida? { try await base.claveLocal() }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida { try await base.asegurarClave() }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida { try await base.crearClavePendiente() }
    func activarClavePendiente() async throws { try await base.activarClavePendiente() }
    func activarClavePendiente(si huella: String) async throws -> Bool { try await base.activarClavePendiente(si: huella) }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async { await base.actualizarAccionesPermitidas(acciones) }

    func firmar(accion: String, huella: String, confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        await withCheckedContinuation { (continuacion: CheckedContinuation<Void, Never>) in
            cerradura.lock()
            entro = true
            let avisos = avisosEntrada
            avisosEntrada = []
            pendiente = continuacion
            cerradura.unlock()
            for aviso in avisos { aviso.resume() }
        }
        return try await base.firmar(accion: accion, huella: huella, confirmacion: confirmacion)
    }

    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        try await base.firmarRotacion(clavePublicaNueva: clavePublicaNueva,
                                      huellaClaveActual: huellaClaveActual, confirmacion: confirmacion)
    }

    func esperarQueEntre() async {
        await withCheckedContinuation { (continuacion: CheckedContinuation<Void, Never>) in
            cerradura.lock()
            if entro {
                cerradura.unlock()
                continuacion.resume()
            } else {
                avisosEntrada.append(continuacion)
                cerradura.unlock()
            }
        }
    }

    func soltar() {
        cerradura.lock()
        let continuacion = pendiente
        pendiente = nil
        cerradura.unlock()
        continuacion?.resume()
    }
}

@Suite("Confirmar la actualización no se duplica ni se invalida", .estadoDePruebaPropio)
struct ActualizacionConfirmarDobleClicTests {
    @Test("Un segundo clic en «Confirmar y actualizar» no repite ni invalida la actualización en curso")
    @MainActor
    func dobleClicNoInvalida() async throws {
        let llamadas = CuentaLlamadas()
        let registro = RegistroDescargas()
        let cliente = BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
            guard orden == .actualizarModelo else { return respuestaFixture(orden, "cola_exito") }
            _ = llamadas.siguiente()
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(RespuestaSintetica.actualizacion.utf8)))
        })
        let firmador = FirmadorConPuerta()
        let almacen = AlmacenActualizaciones(cliente: cliente, firmador: firmador)
        await almacen.preparar(modeloId: "hy4-flash")
        #expect(almacen.fasePreparacion == .listo)
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.actualizarModeloEjecutar.rawValue, huella: "H")

        let primera = Task { await almacen.ejecutar(modeloId: "hy4-flash", huella: "H", confirmacion: confirmacion) }
        await firmador.esperarQueEntre()
        // El segundo clic llega mientras la primera confirmación espera la firma.
        let segunda = await almacen.ejecutar(modeloId: "hy4-flash", huella: "H", confirmacion: confirmacion)
        firmador.soltar()
        let resultado = await primera.value

        #expect(segunda == nil, "el segundo clic no ejecuta nada")
        #expect(resultado != nil, "la actualización en curso termina y devuelve su resultado")
        #expect(almacen.ultimaEjecucion != nil)
        #expect(almacen.fasePreparacion == .inactivo)
        // Preparar (1) + una sola ejecución (2): el segundo clic no llega al backend.
        #expect(llamadas.total() == 2)
    }
}
