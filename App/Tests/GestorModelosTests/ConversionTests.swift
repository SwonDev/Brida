//
//  ConversionTests.swift — pruebas de la UI de conversión y cuantización
//
//  Verifican la máquina de estados `AlmacenConversion` con dobles (sin procesos ni
//  disco real) y la decodificación de las DTOs contra fixtures: dos capturas reales
//  del backend (`formatos`, `estado no_disponible`) y dos formas de contrato
//  (plan preparado, estado completado), porque planificar/ejecutar no se ejecutan.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

// MARK: - Dobles

/// Doble de `ClienteConversion`: respuestas guionizables y registro de lo recibido.
/// Solo expone las cinco órdenes de conversión; no tiene ninguna ruta de borrado o
/// escritura del origen, de modo que «el original no se toca» es estructural.
/// `NSLock` no es usable directamente en contexto asíncrono, así que cada método
/// `async` delega la sección bloqueada en un helper síncrono (patrón del repo).
nonisolated final class DobleConversion: ClienteConversion, @unchecked Sendable {
    private let cerrojo = NSLock()

    var formatosRespuesta: RespuestaFormatosConversion?
    var formatosError: (any Error)?
    var cancelarError: (any Error)?
    var planRespuesta: RespuestaPlanConversion?
    var planError: (any Error)?
    var ejecutarRespuesta: RespuestaPlanConversion?
    var estadosCola: [RespuestaEstadoConversion] = []
    var estadoFinal: RespuestaEstadoConversion?
    var cancelarRespuesta: RespuestaEstadoConversion?

    private var planes: [EntradaPlanConversion] = []
    private var ejecuciones: [EntradaEjecutarConversion] = []
    private var cancelados: [String] = []
    private var consultados: [String] = []

    func formatos() async throws -> RespuestaFormatosConversion {
        if let formatosError { throw formatosError }
        return formatosRespuesta ?? RespuestaFormatosConversion(formatos: [:])
    }

    func planificar(_ entrada: EntradaPlanConversion) async throws -> RespuestaPlanConversion {
        registrarPlan(entrada)
        if let planError { throw planError }
        return planRespuesta ?? RespuestaPlanConversion(estado: "error")
    }

    func ejecutar(_ entrada: EntradaEjecutarConversion) async throws -> RespuestaPlanConversion {
        registrarEjecucion(entrada)
        return ejecutarRespuesta ?? RespuestaPlanConversion(estado: "error")
    }

    func estado(_ jobId: String) async throws -> RespuestaEstadoConversion {
        siguienteEstado(jobId)
    }

    func cancelar(_ jobId: String) async throws -> RespuestaEstadoConversion {
        registrarCancelacion(jobId)
        if let cancelarError { throw cancelarError }
        return cancelarRespuesta ?? RespuestaEstadoConversion(estado: "cancelado", jobId: jobId)
    }

    private func registrarPlan(_ entrada: EntradaPlanConversion) {
        cerrojo.lock(); planes.append(entrada); cerrojo.unlock()
    }

    private func registrarEjecucion(_ entrada: EntradaEjecutarConversion) {
        cerrojo.lock(); ejecuciones.append(entrada); cerrojo.unlock()
    }

    private func registrarCancelacion(_ jobId: String) {
        cerrojo.lock(); cancelados.append(jobId); cerrojo.unlock()
    }

    private func siguienteEstado(_ jobId: String) -> RespuestaEstadoConversion {
        cerrojo.lock()
        consultados.append(jobId)
        let respuesta: RespuestaEstadoConversion
        if !estadosCola.isEmpty { respuesta = estadosCola.removeFirst() }
        else if let estadoFinal { respuesta = estadoFinal }
        else { respuesta = RespuestaEstadoConversion(estado: "ejecutando", jobId: jobId) }
        cerrojo.unlock()
        return respuesta
    }

    func instantanea() -> (planes: [EntradaPlanConversion], ejecuciones: [EntradaEjecutarConversion],
                           cancelados: [String], consultados: [String]) {
        cerrojo.lock(); defer { cerrojo.unlock() }
        return (planes, ejecuciones, cancelados, consultados)
    }
}

/// Doble de `FirmadorConfirmacionesBrida`: registra cada firma y devuelve una firma fija.
nonisolated final class FirmadorConversionDoble: FirmadorConfirmacionesBrida, @unchecked Sendable {
    private let cerrojo = NSLock()
    private var firmas: [(accion: String, huella: String)] = []

    private static let clave = ClavePublicaFirmaBrida(
        der: Data([0x30, 0x00]), base64: Data([0x30, 0x00]).base64EncodedString(),
        huella: "sha256:prueba-conversion"
    )

    func claveLocal() async throws -> ClavePublicaFirmaBrida? { Self.clave }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida { Self.clave }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida { Self.clave }
    func activarClavePendiente() async throws {}
    func activarClavePendiente(si huella: String) async throws -> Bool { huella == Self.clave.huella }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {}

    func firmar(accion: String, huella: String,
                confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        registrarFirma(accion: accion, huella: huella)
        return DatosFirmaBrida(fecha: "2026-12-06T00:00:00Z", nonce: "nonce-prueba-conversion",
                               valor: "firma-prueba-conversion")
    }

    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        DatosFirmaBrida(fecha: "2026-12-06T00:00:00Z", nonce: "nonce-rotacion-conversion",
                        valor: Data(clavePublicaNueva.utf8).base64EncodedString())
    }

    private func registrarFirma(accion: String, huella: String) {
        cerrojo.lock(); firmas.append((accion, huella)); cerrojo.unlock()
    }

    func firmadas() -> [(accion: String, huella: String)] {
        cerrojo.lock(); defer { cerrojo.unlock() }
        return firmas
    }
}

/// Resolutor de origen fijo para pruebas: no toca el disco.
struct ResolutorOrigenDoble: ResolutorOrigenConversion {
    let url: URL?
    func origen(_ idModelo: String) async throws -> URL? { url }
}

/// Caja que registra las URL que la hoja pide abrir.
nonisolated final class CajaAbridor: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var urls: [URL] = []

    func registrar(_ urls: [URL]) {
        cerrojo.lock(); self.urls.append(contentsOf: urls); cerrojo.unlock()
    }

    func obtenerUrls() -> [URL] {
        cerrojo.lock(); defer { cerrojo.unlock() }
        return urls
    }
}

// MARK: - Candidatura por modalidad

@Suite("ConversionCandidatura · modalidades candidatas", .estadoDePruebaPropio)
struct ConversionCandidaturaTests {
    @Test("Texto o código son candidatas")
    func candidatas() {
        #expect(ConversionCandidatura.esCandidata(modalidades: ["texto", "codigo"]))
        #expect(ConversionCandidatura.esCandidata(modalidades: ["texto"]))
        #expect(ConversionCandidatura.esCandidata(modalidades: ["codigo"]))
    }

    @Test("Imagen, música o ninguna modalidad no son candidatas")
    func noCandidatas() {
        #expect(!ConversionCandidatura.esCandidata(modalidades: ["imagen"]))
        #expect(!ConversionCandidatura.esCandidata(modalidades: ["musica"]))
        #expect(!ConversionCandidatura.esCandidata(modalidades: []))
        #expect(!ConversionCandidatura.esCandidata(modalidades: ["imagen", "musica"]))
    }
}

// MARK: - Decodificación de DTOs

@Suite("Conversion · decodificación de DTOs", .estadoDePruebaPropio)
struct ConversionDecodificacionTests {
    @Test("formatos real: gguf primero y con sus cuantizaciones")
    func formatos() throws {
        let respuesta = try Fixture.decodificar(RespuestaFormatosConversion.self, "conversion_formatos")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.error == nil)
        #expect(respuesta.ordenados.map { $0.clave } == ["gguf", "mlx"])
        let gguf = try #require(respuesta.formatos?["gguf"])
        #expect(gguf.cuantizaciones?.contains("q4_k_m") == true)
        #expect(gguf.motor == "llamacpp")
    }

    @Test("estado no_disponible real: las claves ausentes decodifican a nil")
    func estadoNoDisponible() throws {
        // Protege el arreglo de optionals peladas: `no_disponible` omite paso,
        // progreso, cancelable, validacion y revertir_huella; @Tolerante habría
        // lanzado keyNotFound, la optional pelada los deja en nil.
        let respuesta = try Fixture.decodificar(RespuestaEstadoConversion.self, "conversion_estado_no_disponible")
        #expect(respuesta.terminal)
        #expect(respuesta.estado == "no_disponible")
        #expect(respuesta.error?.codigo == "no_encontrado")
        #expect(respuesta.paso == nil)
        #expect(respuesta.progreso == nil)
        #expect(respuesta.cancelable == nil)
        #expect(respuesta.validacion == nil)
        #expect(respuesta.revertirHuella == nil)
    }

    @Test("plan preparado: campos del contrato")
    func planPreparado() throws {
        let plan = try Fixture.decodificar(RespuestaPlanConversion.self, "conversion_plan_preparado")
        #expect(plan.preparada)
        #expect(plan.estado == "preparado")
        #expect(plan.memoriaPrevistaGib == 6.5)
        #expect(plan.memoriaDisponibleGib == 16.0)
        #expect(plan.espacioTemporalBytes == 5368709120)
        #expect(plan.confirmacion?.huella == "huella-r503ui-prueba")
    }

    @Test("estado completado: resultado y validación")
    func estadoCompletado() throws {
        let respuesta = try Fixture.decodificar(RespuestaEstadoConversion.self, "conversion_estado_completado")
        #expect(respuesta.terminal)
        #expect(respuesta.estado == "completado")
        #expect(respuesta.resultado?.destino == "/Users/modelos/Qwen3-8B-q4_k_m.gguf")
        #expect(respuesta.resultado?.tamanoDestinoBytes == 5368709120)
        #expect(respuesta.validacion?.estado == "ok")
    }
}

// MARK: - Máquina de estados

@Suite("AlmacenConversion · máquina de estados con dobles", .serialized, .estadoDePruebaPropio)
@MainActor
struct AlmacenConversionTests {
    private let origenURL = URL(fileURLWithPath: "/modelos/prueba.gguf")

    private func hacerAlmacen(
        _ doble: DobleConversion,
        firmador: FirmadorConversionDoble = FirmadorConversionDoble(),
        caja: CajaAbridor = CajaAbridor()
    ) -> (AlmacenConversion, FirmadorConversionDoble, CajaAbridor) {
        let almacen = AlmacenConversion(
            idModelo: "modelo-prueba",
            nombreModelo: "Qwen3 8B",
            cliente: doble,
            firmador: firmador,
            resolutorOrigen: ResolutorOrigenDoble(url: origenURL),
            abrirResultado: { urls in caja.registrar(urls) },
            intervalo: .milliseconds(1)
        )
        return (almacen, firmador, caja)
    }

    @Test("El plan pinta RAM, disco, temporal y destino tal cual los da el backend")
    func planTalCual() async {
        let doble = DobleConversion()
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "preparado",
            destino: "/modelos/Qwen3-8B-q4_k_m.gguf",
            memoriaPrevistaGib: 6.5,
            memoriaDisponibleGib: 16.0,
            espacioPrevistoBytes: 5368709120,
            espacioDisponibleBytes: 1099511627776,
            espacioTemporalBytes: 5368709120,
            temporalCarpeta: "/private/var/tmp/brida",
            confirmacion: ConversionConfirmacion(requerida: true, huella: "huella-tal-cual")
        )
        let (almacen, _, _) = hacerAlmacen(doble)
        almacen.seleccionar(formato: "gguf", cuantizacion: "q4_k_m")
        await almacen.planificar()
        guard case .planListo(let plan) = almacen.fase else {
            Issue.record("Se esperaba un plan listo, no \(almacen.fase)")
            return
        }
        #expect(plan.memoriaPrevistaGib == 6.5)
        #expect(plan.memoriaDisponibleGib == 16.0)
        #expect(plan.espacioTemporalBytes == 5368709120)
        #expect(plan.espacioDisponibleBytes == 1099511627776)
        #expect(plan.espacioPrevistoBytes == 5368709120)
        #expect(plan.destino == "/modelos/Qwen3-8B-q4_k_m.gguf")
        #expect(plan.temporalCarpeta == "/private/var/tmp/brida")
    }

    @Test("confirmar firma una sola vez con la huella del plan y la envía a ejecutar")
    func confirmarFirmaHuella() async {
        let doble = DobleConversion()
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "preparado",
            confirmacion: ConversionConfirmacion(requerida: true, huella: "huella-r503ui")
        )
        doble.ejecutarRespuesta = RespuestaPlanConversion(estado: "aceptado", jobId: "job-1")
        let firmador = FirmadorConversionDoble()
        let (almacen, _, _) = hacerAlmacen(doble, firmador: firmador)
        almacen.seleccionar(formato: "gguf", cuantizacion: "q4_k_m")
        await almacen.planificar()
        let humana = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.conversionEjecutar.rawValue, huella: "huella-r503ui")
        await almacen.confirmar(huella: "huella-r503ui", humana: humana)
        defer { almacen.cerrar() }

        let firmadas = firmador.firmadas()
        #expect(firmadas.count == 1)
        #expect(firmadas.first?.accion == "conversion.ejecutar")
        #expect(firmadas.first?.huella == "huella-r503ui")

        let instantanea = doble.instantanea()
        #expect(instantanea.ejecuciones.count == 1)
        #expect(instantanea.ejecuciones.first?.confirmacion.huella == "huella-r503ui")
        #expect(instantanea.ejecuciones.first?.origen == origenURL.path)

        if case .enCurso(let jobId) = almacen.fase {
            #expect(jobId == "job-1")
        } else {
            Issue.record("Se esperaba .enCurso, no \(almacen.fase)")
        }
    }

    @Test("Sin confirmación humana no se firma ni se encola la conversión")
    func sinConfirmacionNoEjecuta() async {
        let doble = DobleConversion()
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "preparado",
            confirmacion: ConversionConfirmacion(requerida: true, huella: "huella-r503ui")
        )
        let firmador = FirmadorConversionDoble()
        let (almacen, _, _) = hacerAlmacen(doble, firmador: firmador)
        almacen.seleccionar(formato: "gguf", cuantizacion: "q4_k_m")
        await almacen.planificar()
        await almacen.confirmar(huella: "huella-r503ui", humana: nil)

        #expect(firmador.firmadas().isEmpty)
        #expect(doble.instantanea().ejecuciones.isEmpty)
        if case .planFallido(let error) = almacen.fase {
            #expect(error.codigo == "confirmacion")
        } else {
            Issue.record("Se esperaba .planFallido, no \(almacen.fase)")
        }
    }

    @Test("cancelar detiene el trabajo y llega a cancelado")
    func cancelarDetiene() async {
        let doble = DobleConversion()
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "preparado",
            confirmacion: ConversionConfirmacion(requerida: true, huella: "huella-cancelar")
        )
        doble.ejecutarRespuesta = RespuestaPlanConversion(estado: "aceptado", jobId: "job-cancelar")
        doble.cancelarRespuesta = RespuestaEstadoConversion(estado: "cancelado", jobId: "job-cancelar")
        let firmador = FirmadorConversionDoble()
        let (almacen, _, _) = hacerAlmacen(doble, firmador: firmador)
        almacen.seleccionar(formato: "gguf", cuantizacion: "q4_k_m")
        await almacen.planificar()
        let humana = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.conversionEjecutar.rawValue, huella: "huella-cancelar")
        await almacen.confirmar(huella: "huella-cancelar", humana: humana)
        defer { almacen.cerrar() }

        await almacen.cancelar()

        #expect(doble.instantanea().cancelados == ["job-cancelar"])
        #expect(almacen.fase == .cancelado)
    }

    @Test("Al completarse, la hoja ofrece abrir el destino")
    func completadoOfreceAbrir() async {
        let doble = DobleConversion()
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "preparado",
            confirmacion: ConversionConfirmacion(requerida: true, huella: "huella-completar")
        )
        doble.ejecutarRespuesta = RespuestaPlanConversion(estado: "aceptado", jobId: "job-completar")
        doble.estadoFinal = RespuestaEstadoConversion(
            estado: "completado", jobId: "job-completar", progreso: 1.0,
            resultado: ConversionManifiesto(destino: "/modelos/Qwen3-8B-q4_k_m.gguf",
                                            tamanoDestinoBytes: 5368709120)
        )
        let firmador = FirmadorConversionDoble()
        let caja = CajaAbridor()
        let (almacen, _, _) = hacerAlmacen(doble, firmador: firmador, caja: caja)
        almacen.seleccionar(formato: "gguf", cuantizacion: "q4_k_m")
        await almacen.planificar()
        let humana = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.conversionEjecutar.rawValue, huella: "huella-completar")
        await almacen.confirmar(huella: "huella-completar", humana: humana)
        defer { almacen.cerrar() }

        _ = await esperarConPlazo(cada: .milliseconds(5)) {
            if case .completado = almacen.fase { return true }
            return false
        }

        guard case .completado(let manifiesto) = almacen.fase else {
            Issue.record("Se esperaba .completado, no \(almacen.fase)")
            return
        }
        #expect(manifiesto?.destino == "/modelos/Qwen3-8B-q4_k_m.gguf")

        almacen.abrir()
        #expect(caja.obtenerUrls() == [URL(fileURLWithPath: "/modelos/Qwen3-8B-q4_k_m.gguf")])
    }

    @Test("El origen solo se lee: ninguna orden lo modifica ni lo borra")
    func originalIntacto() async {
        let doble = DobleConversion()
        doble.formatosRespuesta = RespuestaFormatosConversion(formatos: [
            "gguf": ConversionFormato(cuantizaciones: ["q4_k_m"], motor: "llamacpp"),
        ])
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "preparado",
            confirmacion: ConversionConfirmacion(requerida: true, huella: "huella-intacto")
        )
        doble.ejecutarRespuesta = RespuestaPlanConversion(estado: "aceptado", jobId: "job-intacto")
        let firmador = FirmadorConversionDoble()
        let (almacen, _, _) = hacerAlmacen(doble, firmador: firmador)
        await almacen.cargarFormatos()
        await almacen.planificar()
        let humana = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.conversionEjecutar.rawValue, huella: "huella-intacto")
        await almacen.confirmar(huella: "huella-intacto", humana: humana)
        defer { almacen.cerrar() }

        #expect(almacen.origen == origenURL)
        let instantanea = doble.instantanea()
        #expect(instantanea.planes.first?.origen == origenURL.path)
        #expect(instantanea.ejecuciones.first?.origen == origenURL.path)
        // El doble solo expone las cinco órdenes de conversión: no existe ninguna
        // ruta de borrado o escritura del origen. Lo registrado es solo lectura y encolado.
        #expect(instantanea.planes.count == 1)
        #expect(instantanea.ejecuciones.count == 1)
    }

    @Test("Un plan rechazado se muestra con su mensaje y detalle")
    func planRechazado() async {
        let doble = DobleConversion()
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "sin_memoria",
            error: ConversionError(codigo: "sin_memoria", mensaje: "Memoria insuficiente",
                                   detalle: "Se prevén 24 GB y hay 16 GB")
        )
        let (almacen, _, _) = hacerAlmacen(doble)
        almacen.seleccionar(formato: "gguf", cuantizacion: "q4_k_m")
        await almacen.planificar()
        if case .planFallido(let error) = almacen.fase {
            #expect(error.codigo == "sin_memoria")
            #expect(error.mensaje == "Memoria insuficiente")
            #expect(error.detalle == "Se prevén 24 GB y hay 16 GB")
        } else {
            Issue.record("Se esperaba .planFallido, no \(almacen.fase)")
        }
    }

    @Test("Un fallo de transporte al planificar se refleja con su detalle")
    func planFallaTransporte() async {
        let doble = DobleConversion()
        doble.planError = NSError(domain: "prueba-conversion", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "fallo de prueba de conversión"])
        let (almacen, _, _) = hacerAlmacen(doble)
        almacen.seleccionar(formato: "gguf", cuantizacion: "q4_k_m")
        await almacen.planificar()
        if case .planFallido(let error) = almacen.fase {
            #expect(error.codigo == "fallo")
            #expect(error.detalle == "fallo de prueba de conversión")
        } else {
            Issue.record("Se esperaba .planFallido, no \(almacen.fase)")
        }
    }

    @Test("cargarFormatos preselecciona el primer formato del catálogo")
    func cargarFormatosPreselecciona() async {
        let doble = DobleConversion()
        doble.formatosRespuesta = RespuestaFormatosConversion(formatos: [
            "mlx": ConversionFormato(cuantizaciones: ["4bit"], motor: "omlx"),
            "gguf": ConversionFormato(cuantizaciones: ["q4_k_m", "q8_0"], motor: "llamacpp"),
        ])
        let (almacen, _, _) = hacerAlmacen(doble)
        await almacen.cargarFormatos()
        #expect(almacen.formato == "gguf")
        #expect(almacen.cuantizacion == "q4_k_m")
        #expect(almacen.formatos?.ordenados.map { $0.clave } == ["gguf", "mlx"])
    }

    @Test("volverAEligir descarta el plan y vuelve a la elección")
    func volverAEligir() async {
        let doble = DobleConversion()
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "preparado",
            confirmacion: ConversionConfirmacion(requerida: true, huella: "huella-volver")
        )
        let (almacen, _, _) = hacerAlmacen(doble)
        almacen.seleccionar(formato: "gguf", cuantizacion: "q4_k_m")
        await almacen.planificar()
        guard case .planListo = almacen.fase else {
            Issue.record("Se esperaba un plan listo, no \(almacen.fase)")
            return
        }
        almacen.volverAEligir()
        #expect(almacen.fase == .eligiendo)
        #expect(almacen.estado == nil)
        #expect(almacen.origen == nil)
    }
}