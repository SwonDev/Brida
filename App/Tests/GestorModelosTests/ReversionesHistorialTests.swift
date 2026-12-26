import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Reversión segura del historial", .estadoDePruebaPropio)
@MainActor
struct ReversionesHistorialTests {
    @Test("el contrato conserva el booleano histórico y la reversibilidad enriquecida")
    func decodificaAmbasFormas() throws {
        let datos = Data(#"{"version_contrato":1,"entradas":[{"id":"legacy","tipo":"ajuste","titulo":"A","resultado":"completado","fuente":"ajustes","reversible":true},{"id":"rica","tipo":"migracion","titulo":"M","resultado":"completado","fuente":"autopiloto","reversible":{"verbo":"autopiloto revertir","requiere_confirmacion":true,"entrada":{"job_id":"abcdef12","confirmacion":{"huella":"sha256:plan"}}}}],"fuentes":{},"truncado":false}"#.utf8)
        let respuesta = try JSONDecoder().decode(RespuestaHistorialOperaciones.self, from: datos)
        #expect(respuesta.entradas[0].reversible == true)
        #expect(respuesta.entradas[0].reversibilidad == nil)
        #expect(respuesta.entradas[1].reversible == true)
        #expect(respuesta.entradas[1].reversibilidad?.verbo == "autopiloto revertir")
        #expect(respuesta.entradas[1].reversibilidad?.entrada?.confirmacion?.huella == "sha256:plan")
    }

    @Test("la captura real del historial conserva sus operaciones actuales")
    func fixtureHistorialS94() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialOperaciones.self, "historial_operaciones_real")
        #expect(respuesta.entradas.count == 147)
        #expect(respuesta.truncado == false)
        #expect(respuesta.entradas.allSatisfy { $0.reversible == nil })
    }

    @Test("la reversión de motor prepara sin ejecutar y exige confirmar la huella exacta")
    func prepararYConfirmarMotor() async throws {
        let registro = RegistroLlamadasReversion()
        let almacen = AlmacenHistorial(ejecutor: EjecutorReversionesFalso(registro: registro), firmador: FirmadorFalsoBrida())
        let entrada = EntradaHistorialOperaciones(
            id: "motor-1", tipo: "instalacion_motor", titulo: "Instalación de motor",
            resultado: "completado", fuente: "motores", reversible: true,
            reversibilidad: ReversionHistorial(
                verbo: "motor-revertir", requiereConfirmacion: true,
                entrada: EntradaReversionHistorial(versionContrato: 1, motor: "mlx")
            )
        )

        await almacen.prepararDeshacer(entrada)
        let solicitud = try #require(almacen.solicitudDeshacer)
        #expect(solicitud.huella == "sha256:reversion")
        #expect(solicitud.accionFirmable == "motor.revertir")
        let trasPreparar = await registro.llamadas
        #expect(trasPreparar.count == 1)
        #expect(trasPreparar[0].orden == .motorRevertir)
        let entradaPrep = try #require(trasPreparar[0].stdin)
        let jsonPrep = try #require(JSONSerialization.jsonObject(with: entradaPrep) as? [String: Any])
        #expect(jsonPrep["version_contrato"] as? Int == 1)
        #expect(jsonPrep["motor"] as? String == "mlx")
        #expect(Set(jsonPrep.keys) == ["version_contrato", "motor"])

        let solicitudCaducada = SolicitudDeshacerHistorial(
            entrada: solicitud.entrada, reversion: solicitud.reversion, preparacion: solicitud.preparacion,
            huella: "sha256:huella-antigua", accionFirmable: solicitud.accionFirmable)
        await almacen.ejecutarDeshacer(
            solicitudCaducada,
            confirmacion: .trasClicExplicito(accion: solicitud.accionFirmable, huella: "sha256:huella-antigua"))
        let trasHuellaCaducada = await registro.llamadas
        #expect(trasHuellaCaducada.count == 1, "Una petición obsoleta del mismo registro no debe firmarse ni enviarse.")

        await almacen.ejecutarDeshacer(
            solicitud, confirmacion: .trasClicExplicito(accion: "limpieza.restaurar", huella: solicitud.huella))
        let trasRechazo = await registro.llamadas
        #expect(trasRechazo.count == 1, "La acción no autorizada no debe firmarse ni enviarse.")

        await almacen.ejecutarDeshacer(
            solicitud, confirmacion: .trasClicExplicito(accion: solicitud.accionFirmable, huella: solicitud.huella))
        let llamadas = await registro.llamadas
        #expect(llamadas.count == 2)
        #expect(llamadas[1].orden == .motorRevertir)
        let stdin = try #require(llamadas[1].stdin)
        let json = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        #expect(json["version_contrato"] as? Int == 1)
        #expect(json["motor"] as? String == "mlx")
        let confirmacion = try #require(json["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == "sha256:reversion")
        #expect(confirmacion["firma"] != nil)
        #expect(almacen.solicitudDeshacer == nil)
    }

    @Test("restaurar generaciones usa operación validada, firma y confirmación de huella")
    func prepararYConfirmarRestauracionGeneraciones() async throws {
        let registro = RegistroLlamadasReversion()
        let almacen = AlmacenHistorial(ejecutor: EjecutorReversionesFalso(registro: registro), firmador: FirmadorFalsoBrida())
        let entrada = EntradaHistorialOperaciones(
            id: "generaciones-1", tipo: "generacion", titulo: "Generaciones a la papelera",
            resultado: "completado", fuente: "generaciones", reversible: true,
            reversibilidad: ReversionHistorial(
                verbo: "generaciones restaurar", requiereConfirmacion: true,
                entrada: EntradaReversionHistorial(versionContrato: 1, operacionId: "0123456789abcdef")
            )
        )

        await almacen.prepararDeshacer(entrada)
        let solicitud = try #require(almacen.solicitudDeshacer)
        #expect(solicitud.huella == "sha256:reversion")
        #expect(solicitud.accionFirmable == "generaciones.restaurar")
        let trasPreparar = await registro.llamadas
        #expect(trasPreparar.count == 1)
        #expect(trasPreparar[0].orden == .generacionesRestaurar)
        let entradaPrep = try #require(trasPreparar[0].stdin)
        let jsonPrep = try #require(JSONSerialization.jsonObject(with: entradaPrep) as? [String: Any])
        #expect(jsonPrep["version_contrato"] as? Int == 1)
        #expect(jsonPrep["operacion_id"] as? String == "0123456789abcdef")
        #expect(Set(jsonPrep.keys) == ["version_contrato", "operacion_id"])

        await almacen.ejecutarDeshacer(
            solicitud,
            confirmacion: .trasClicExplicito(accion: solicitud.accionFirmable, huella: solicitud.huella)
        )
        let llamadas = await registro.llamadas
        #expect(llamadas.count == 2)
        #expect(llamadas[1].orden == .generacionesRestaurar)
        let stdin = try #require(llamadas[1].stdin)
        let json = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        #expect(json["version_contrato"] as? Int == 1)
        #expect(json["operacion_id"] as? String == "0123456789abcdef")
        #expect(Set(json.keys) == ["version_contrato", "operacion_id", "confirmacion"])
        let confirmacion = try #require(json["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == "sha256:reversion")
        #expect(confirmacion["firma"] != nil)
        #expect(almacen.solicitudDeshacer == nil)
    }

    @Test("rechaza identificadores y versiones de generaciones no admitidos antes de llamar al backend")
    func rechazaDatosGeneracionesMalformados() async {
        let registro = RegistroLlamadasReversion()
        let almacen = AlmacenHistorial(ejecutor: EjecutorReversionesFalso(registro: registro), firmador: FirmadorFalsoBrida())
        let idMalformado = EntradaHistorialOperaciones(
            id: "generaciones-malformada", tipo: "generacion", titulo: "Generaciones a la papelera",
            resultado: "completado", fuente: "generaciones", reversible: true,
            reversibilidad: ReversionHistorial(
                verbo: "generaciones restaurar", requiereConfirmacion: true,
                entrada: EntradaReversionHistorial(versionContrato: 1, operacionId: "../0123456789abcdef")
            )
        )
        let versionNoAdmitida = EntradaHistorialOperaciones(
            id: "generaciones-version-futura", tipo: "generacion", titulo: "Generaciones a la papelera",
            resultado: "completado", fuente: "generaciones", reversible: true,
            reversibilidad: ReversionHistorial(
                verbo: "generaciones restaurar", requiereConfirmacion: true,
                entrada: EntradaReversionHistorial(versionContrato: 2, operacionId: "0123456789abcdef")
            )
        )

        await almacen.prepararDeshacer(idMalformado)
        await almacen.prepararDeshacer(versionNoAdmitida)
        #expect(almacen.solicitudDeshacer == nil)
        let llamadas = await registro.llamadas
        #expect(llamadas.isEmpty)
    }

    @Test("Autopiloto reutiliza la huella del plan y no inventa una preparación")
    func autopilotoReusaHuella() async throws {
        let registro = RegistroLlamadasReversion()
        let almacen = AlmacenHistorial(ejecutor: EjecutorReversionesFalso(registro: registro), firmador: FirmadorFalsoBrida())
        let entrada = EntradaHistorialOperaciones(
            id: "auto-1", tipo: "migracion", titulo: "Migración de runtimes",
            resultado: "completado", fuente: "autopiloto", reversible: true,
            reversibilidad: ReversionHistorial(
                verbo: "autopiloto revertir", requiereConfirmacion: true,
                entrada: EntradaReversionHistorial(
                    versionContrato: 1, jobId: "abcdef12",
                    confirmacion: HuellaReversionHistorial(huella: "sha256:plan")
                ),
                descripcion: "Vuelve a la ubicación anterior."
            )
        )

        await almacen.prepararDeshacer(entrada)
        let solicitud = try #require(almacen.solicitudDeshacer)
        #expect(solicitud.huella == "sha256:plan")
        #expect(solicitud.preparacion.efectos == ["Vuelve a la ubicación anterior."])
        let llamadasTrasPreparar = await registro.llamadas
        #expect(llamadasTrasPreparar.isEmpty)

        await almacen.ejecutarDeshacer(
            solicitud, confirmacion: .trasClicExplicito(accion: solicitud.accionFirmable, huella: solicitud.huella))
        let llamadas = await registro.llamadas
        #expect(llamadas.count == 1)
        #expect(llamadas[0].orden == .autopilotoRevertir)
        let stdin = try #require(llamadas[0].stdin)
        let json = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        #expect(json["job_id"] as? String == "abcdef12")
        let confirmacion = try #require(json["confirmacion"] as? [String: Any])
        #expect(confirmacion["huella"] as? String == "sha256:plan")
        #expect(confirmacion["confirmado"] as? Bool == true)
    }

    @Test("dos clics mientras se firma solo envían una reversión")
    func evitaDobleEnvioMientrasFirma() async throws {
        let registro = RegistroLlamadasReversion()
        let compuerta = CompuertaFirma()
        let almacen = AlmacenHistorial(
            ejecutor: EjecutorReversionesFalso(registro: registro),
            firmador: FirmadorConCompuerta(compuerta: compuerta)
        )
        let entrada = EntradaHistorialOperaciones(
            id: "motor-doble", tipo: "instalacion_motor", titulo: "Instalación de motor",
            resultado: "completado", fuente: "motores", reversible: true,
            reversibilidad: ReversionHistorial(
                verbo: "motor-revertir", requiereConfirmacion: true,
                entrada: EntradaReversionHistorial(versionContrato: 1, motor: "mlx")
            )
        )
        await almacen.prepararDeshacer(entrada)
        let solicitud = try #require(almacen.solicitudDeshacer)
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: solicitud.accionFirmable, huella: solicitud.huella)

        let primerEnvio = Task { @MainActor in
            await almacen.ejecutarDeshacer(solicitud, confirmacion: confirmacion)
        }
        await compuerta.esperarInicio()
        #expect(almacen.ejecutandoReversionId == solicitud.id)
        await almacen.ejecutarDeshacer(solicitud, confirmacion: confirmacion)
        let mientrasFirma = await registro.llamadas
        #expect(mientrasFirma.count == 1, "El segundo clic no debe llegar al backend.")

        await compuerta.liberar()
        await primerEnvio.value
        let alTerminar = await registro.llamadas
        #expect(alTerminar.count == 2, "La firma debe desembocar en un solo envío.")
    }
}

private struct LlamadaReversion: Sendable {
    let orden: OrdenBackend
    let stdin: Data?
}

private actor RegistroLlamadasReversion {
    private(set) var llamadas: [LlamadaReversion] = []

    func agregar(_ llamada: LlamadaReversion) -> Int {
        llamadas.append(llamada)
        return llamadas.count
    }
}

private actor CompuertaFirma {
    private var inicioEntregado = false
    private var continuacionInicio: CheckedContinuation<Void, Never>?
    private var continuacionFirma: CheckedContinuation<Void, Never>?

    func firmarEnEspera() async {
        inicioEntregado = true
        continuacionInicio?.resume()
        continuacionInicio = nil
        await withCheckedContinuation { continuacionFirma = $0 }
    }

    func esperarInicio() async {
        if inicioEntregado { return }
        await withCheckedContinuation { continuacionInicio = $0 }
    }

    func liberar() {
        continuacionFirma?.resume()
        continuacionFirma = nil
    }
}

private struct FirmadorConCompuerta: FirmadorConfirmacionesBrida, Sendable {
    let compuerta: CompuertaFirma

    func claveLocal() async throws -> ClavePublicaFirmaBrida? {
        try await FirmadorFalsoBrida().claveLocal()
    }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida {
        try await FirmadorFalsoBrida().asegurarClave()
    }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida {
        try await FirmadorFalsoBrida().crearClavePendiente()
    }
    func activarClavePendiente() async throws { try await FirmadorFalsoBrida().activarClavePendiente() }
    func activarClavePendiente(si huella: String) async throws -> Bool {
        try await FirmadorFalsoBrida().activarClavePendiente(si: huella)
    }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {
        await FirmadorFalsoBrida().actualizarAccionesPermitidas(acciones)
    }
    func firmar(accion: String, huella: String,
                confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        await compuerta.firmarEnEspera()
        return try await FirmadorFalsoBrida().firmar(
            accion: accion, huella: huella, confirmacion: confirmacion)
    }
    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        try await FirmadorFalsoBrida().firmarRotacion(
            clavePublicaNueva: clavePublicaNueva, huellaClaveActual: huellaClaveActual,
            confirmacion: confirmacion)
    }
}

private struct EjecutorReversionesFalso: EjecutorBackend, Sendable {
    let registro: RegistroLlamadasReversion

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let numero = await registro.agregar(LlamadaReversion(orden: orden, stdin: jsonStdin))
        let respuesta: String
        if (orden == .motorRevertir || orden == .generacionesRestaurar), numero == 1 {
            respuesta = #"{"estado":"preparado","efectos":["Revierte el motor."],"confirmacion":{"huella":"sha256:reversion"}}"#
        } else {
            respuesta = #"{"estado":"aceptado"}"#
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(respuesta.utf8))
    }
}
