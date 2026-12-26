// portabilidad: fixture sintético — modelo, versiones y rutas inventadas para pulsar los botones sin servicio
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Firma cuando la prueba lo pide, o falla: el hueco en el que cabe un segundo clic.
nonisolated final class FirmadorAMano: FirmadorConfirmacionesBrida, @unchecked Sendable {
    let llegada = SeñalPrueba()
    let seguir = SeñalPrueba()
    private let falla: Bool
    init(falla: Bool = false) { self.falla = falla }

    func claveLocal() async throws -> ClavePublicaFirmaBrida? { nil }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida { throw ErrorFirmaBrida.claveNoDisponible }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida { throw ErrorFirmaBrida.claveNoDisponible }
    func activarClavePendiente() async throws {}
    func activarClavePendiente(si huella: String) async throws -> Bool { true }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {}

    func firmar(accion: String, huella: String, confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        if falla { throw ErrorFirmaBrida.claveNoDisponible }
        llegada.marcar()
        _ = await seguir.esperar(techo: 60)
        return DatosFirmaBrida(fecha: "2026-01-01T00:00:00Z", nonce: "n", valor: "dg==")
    }

    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        try await firmar(accion: "rotacion", huella: huellaClaveActual, confirmacion: confirmacion)
    }
}

private func ejecutor(_ respuestas: [String: String]) -> EjecutorDoble {
    EjecutorDoble { orden in
        let json = respuestas[orden.argumentos.prefix(2).joined(separator: " ")] ?? respuestas[orden.argumentos[0]]
        return json.map { json in .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))) }
    }
}

@Suite("Botones de actualizar, convertir, deshacer y probar", .serialized, .estadoDePruebaPropio)
@MainActor
struct BotonesServicioTests {
    // MARK: Actualizaciones

    private static func elementoJSON(automatico: Bool = false) -> String {
        """
        {"id":"motor:demo","categoria":"motor","nombre":"Demo","instalada":"v1","disponible":"v2",
         "automatico":\(automatico),"estado":"actualizacion","canal":"estable",
         "acciones":[{"id":"actualizar","habilitada":true,"motivo":null}],
         "autorizacion":{"estado":"\(automatico ? "autorizada" : "sin_autorizacion")","motivo":"","fecha_alta":null}}
        """
    }

    private static func elemento(automatico: Bool = false) throws -> ElementoActualizable {
        try JSONDecoder().decode(ElementoActualizable.self, from: Data(elementoJSON(automatico: automatico).utf8))
    }

    nonisolated private static let preparado = """
    {"version_contrato":1,"elemento":"motor:demo","categoria":"motor","accion":"actualizar","estado":"preparado",
     "confirmacion":{"requerida":true,"huella":"huella-demo","confirmado":false},"efectos":[],"error":null}
    """
    nonisolated private static let firmaObligatoria = """
    {"version_contrato":1,"registrada":true,"huella_clave":"sha256:abc","registrada_el":"2026-01-01",
     "modo":"obligatoria","algoritmo":"ecdsa-p256-sha256","max_desfase_s":600,"acciones":{},"error":null}
    """

    private func montar(_ almacen: AlmacenActualizacionesElemento, _ elemento: ElementoActualizable) -> VistaPulsable {
        VistaPulsable(conCapasDePrueba(VistaActualizacionElemento(elemento: elemento, almacen: almacen, mostrarNombre: false)),
                      alto: 900)
    }

    @Test("Cancelar la activación automática la cancela, y después se puede volver a pedir")
    func cancelarAutomatico() async throws {
        let almacen = AlmacenActualizacionesElemento(
            cliente: BackendCliente(ejecutor: ejecutor(["actualizaciones-elemento canal": """
            {"version_contrato":1,"elemento":"motor:demo","estado":"preparado","canal":"estable","automatico":true,
             "confirmacion":{"requerida":true,"huella":"h","confirmado":false},"efectos":[],"error":null}
            """])), firmador: FirmadorAMano(), simulacion: false)
        let elemento = try Self.elemento()
        let vista = montar(almacen, elemento)
        defer { vista.cerrar() }
        let activar = TextosZona02a.t("actualizacion.politica.activar-accesible", elemento.nombre)

        try await vista.pulsar(activar)
        try await vista.pulsar(TextosZona02a.t("comun.cancelar"))
        try await vista.esperar("que se cierre la pregunta") { almacen.confirmacionPolitica == nil }
        #expect(almacen.fasePolitica == .inactiva)

        try await vista.pulsar(activar)
        try await vista.esperar("la pregunta otra vez") { almacen.fasePolitica == .esperandoConfirmacion }
    }

    @Test("Si apagar el automático falla, se dice en la ficha de ese elemento")
    func falloAlDesactivar() async throws {
        let almacen = AlmacenActualizacionesElemento(cliente: BackendCliente(ejecutor: ejecutor([:])),
                                                     firmador: FirmadorAMano(), simulacion: false)
        let elemento = try Self.elemento(automatico: true)
        let vista = montar(almacen, elemento)
        defer { vista.cerrar() }

        try await vista.pulsar(TextosZona02a.t("actualizacion.politica.desactivar-accesible", elemento.nombre))
        try await vista.esperar("el error") { almacen.errorPolitica != nil }
        let motivo = ErrorLegible.legible(try #require(almacen.errorPolitica))
        try await vista.esperar("el error en pantalla") { vista.textos.contains { $0.contains(motivo) } }
    }

    @Test("Si no se puede firmar la actualización, la ficha lo cuenta y se puede repetir")
    func falloAlConfirmar() async throws {
        let almacen = AlmacenActualizacionesElemento(
            cliente: BackendCliente(ejecutor: ejecutor(["actualizaciones-elemento preparar": Self.preparado,
                                                        "firma estado": Self.firmaObligatoria])),
            firmador: FirmadorAMano(falla: true), simulacion: false)
        let elemento = try Self.elemento()
        #expect(await almacen.preparar(elemento))
        let vista = montar(almacen, elemento)
        defer { vista.cerrar() }

        await almacen.confirmar(confirmacion: .trasClicExplicito(accion: "motor.instalar", huella: "huella-demo"))
        let motivo = try #require(almacen.errorAplicacion)
        try await vista.esperar("el motivo en pantalla") { vista.textos.contains { $0.contains(motivo) } }
        #expect(almacen.fasePreparacion == .preparada)
    }

    @Test("Una cancelación que no llega devuelve el botón y dice por qué")
    func cancelarSinRespuesta() async throws {
        let retenido = EjecutorRetenido(retener: { $0.argumentos.prefix(2) == ["actualizaciones-elemento", "aplicar"] }) { orden in
            switch orden.argumentos.prefix(2).joined(separator: " ") {
            case "actualizaciones-elemento preparar": Data(Self.preparado.utf8)
            case "firma estado": Data(Self.firmaObligatoria.utf8)
            default: throw ErrorBackend.fallo(codigo: "doble", mensaje: "El servicio no contesta.")
            }
        }
        let firmador = FirmadorAMano()
        firmador.seguir.marcar()
        let almacen = AlmacenActualizacionesElemento(cliente: BackendCliente(ejecutor: retenido),
                                                     firmador: firmador, simulacion: false)
        let elemento = try Self.elemento()
        #expect(await almacen.preparar(elemento))
        let aplicar = Task {
            await almacen.confirmar(confirmacion: .trasClicExplicito(accion: "motor.instalar", huella: "huella-demo"))
        }
        await retenido.esperarRetenida()
        let vista = montar(almacen, elemento)
        defer { vista.cerrar() }

        let cancelar = TextosZona02a.t("actualizacion.cancelacion.accesible", elemento.nombre)
        try await vista.pulsar(cancelar)
        try await vista.esperar("el motivo") { almacen.errorCancelacion != nil }
        #expect(!almacen.cancelacionPedida)
        #expect(vista.ofrece(cancelar))
        retenido.liberarRetenida()
        await aplicar.value
    }

    @Test("Con una versión de Brida preparada no se cambia de repositorio: antes se instala o se descarta")
    func versionPreparada() async throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("act-\(UUID())", isDirectory: true)
        func panel(_ escenario: String) -> VistaPulsable {
            let almacen = AlmacenActualizacionBrida(
                preferencias: DefaultsDePrueba.nuevo(), raiz: raiz, destino: raiz, identificador: "demo",
                argumentos: ["Brida", "--seccion=ajustes", "--actualizacion=\(escenario)"], versionInstalada: "1.0.0", origen: nil)
            return VistaPulsable(conCapasDePrueba(PanelActualizacionBrida(almacen: almacen)), alto: 1_200)
        }
        let cambiar = TextosZona02a.t("actualizacion.accion.cambiar-repositorio-accesible")
        let cerrar = TextosZona02a.t("actualizacion.accion.cerrar-config-accesible")

        let alDia = panel("al-dia")
        try await alDia.pulsar(cambiar)
        try await alDia.esperar("la configuración") { alDia.ofrece(cerrar) }
        alDia.cerrar()

        let preparada = panel("preparada")
        defer { preparada.cerrar() }
        try await preparada.pulsar(cambiar)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!preparada.ofrece(cerrar))
    }

    // MARK: Conversión

    private func conversion(_ doble: DobleConversion, firmador: any FirmadorConfirmacionesBrida = FirmadorConversionDoble())
        -> AlmacenConversion {
        AlmacenConversion(idModelo: "demo", nombreModelo: "Demo", cliente: doble, firmador: firmador,
                          resolutorOrigen: ResolutorOrigenDoble(url: URL(fileURLWithPath: "/modelos/demo.gguf")),
                          abrirResultado: { _ in }, intervalo: .seconds(60))
    }

    private func dobleConPlan() -> DobleConversion {
        let doble = DobleConversion()
        doble.formatosRespuesta = RespuestaFormatosConversion(formatos: [
            "gguf": ConversionFormato(cuantizaciones: ["q4_k_m"], motor: "llamacpp")])
        doble.planRespuesta = RespuestaPlanConversion(
            estado: "preparado", confirmacion: ConversionConfirmacion(requerida: true, huella: "h"))
        doble.ejecutarRespuesta = RespuestaPlanConversion(estado: "aceptado", jobId: "job")
        return doble
    }

    @Test("Si los formatos no llegan se dice por qué y se pueden volver a pedir")
    func formatosQueFallan() async throws {
        let doble = dobleConPlan()
        doble.formatosError = ErrorBackend.fallo(codigo: "doble", mensaje: "El servicio no contesta.")
        let almacen = conversion(doble)
        let vista = VistaPulsable(conCapasDePrueba(VistaConversionBrida(conversion: almacen)), alto: 700)
        defer { vista.cerrar() }

        try await vista.esperar("el motivo") { almacen.errorFormatos != nil }
        try await vista.esperar("el título del fallo") {
            vista.textos.contains { $0.contains(TextosZona02c.t("conversion.error-titulo")) }
        }
        doble.formatosError = nil
        await almacen.cargarFormatos()
        #expect(almacen.errorFormatos == nil)
        #expect(almacen.formato == "gguf")
    }

    @Test("Dos clics en Ejecutar convierten una vez")
    func dosClicsEnEjecutar() async throws {
        let doble = dobleConPlan()
        let firmador = FirmadorAMano()
        let almacen = conversion(doble, firmador: firmador)
        await almacen.cargarFormatos()
        await almacen.planificar()
        let humana = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.conversionEjecutar.rawValue, huella: "h")
        let primero = Task { await almacen.confirmar(huella: "h", humana: humana) }
        _ = await firmador.llegada.esperar(techo: 60)
        let segundo = Task { await almacen.confirmar(huella: "h", humana: humana) }
        await segundo.value
        firmador.seguir.marcar()
        await primero.value
        defer { almacen.cerrar() }
        #expect(doble.instantanea().ejecuciones.count == 1)
        #expect(almacen.fase == .enCurso(jobId: "job"))
    }

    @Test("Una conversión que no se deja cancelar sigue en marcha y lo dice")
    func cancelarConversionFalla() async throws {
        let doble = dobleConPlan()
        doble.cancelarError = ErrorBackend.fallo(codigo: "doble", mensaje: "El servicio no contesta.")
        let almacen = conversion(doble)
        await almacen.cargarFormatos()
        await almacen.planificar()
        await almacen.confirmar(huella: "h", humana: .trasClicExplicito(
            accion: AccionFirmableBrida.conversionEjecutar.rawValue, huella: "h"))
        let vista = VistaPulsable(conCapasDePrueba(VistaConversionBrida(conversion: almacen)), alto: 700)
        defer { vista.cerrar(); almacen.cerrar() }

        try await vista.pulsar(TextosZona02c.t("comun.cancelar"))
        try await vista.esperar("el motivo") { almacen.errorCancelacion != nil }
        let motivo = try #require(almacen.errorCancelacion)
        try await vista.esperar("el motivo en pantalla") { vista.textos.contains { $0.contains(motivo) } }
        #expect(almacen.fase == .enCurso(jobId: "job"))
    }

    // MARK: Historial

    @Test("Cerrar la hoja de deshacer mientras firma no deja el registro «firmando» para siempre")
    func cerrarMientrasFirma() async throws {
        let firmador = FirmadorAMano()
        let doble = ejecutor(["motor-revertir": #"{"estado":"preparado","efectos":[],"confirmacion":{"huella":"h"}}"#])
        let almacen = AlmacenHistorial(ejecutor: doble, firmador: firmador)
        await almacen.prepararDeshacer(EntradaHistorialOperaciones(
            id: "motor-1", tipo: "instalacion_motor", titulo: "Motor", resultado: "completado", fuente: "motores",
            reversible: true, reversibilidad: ReversionHistorial(
                verbo: "motor-revertir", requiereConfirmacion: true,
                entrada: EntradaReversionHistorial(versionContrato: 1, motor: "mlx"))))
        let solicitud = try #require(almacen.solicitudDeshacer)
        let deshacer = Task {
            await almacen.ejecutarDeshacer(solicitud, confirmacion: .trasClicExplicito(
                accion: solicitud.accionFirmable, huella: solicitud.huella))
        }
        _ = await firmador.llegada.esperar(techo: 60)
        #expect(almacen.resultadoReversion != nil)
        almacen.cancelarPreparacionDeshacer()
        firmador.seguir.marcar()
        await deshacer.value
        #expect(almacen.resultadoReversion == nil)
        #expect(almacen.resultadoReversionId == nil)
    }

    // MARK: Copia de seguridad

    @Test("Dos clics en Copia ahora preparan una sola copia, y mientras tanto se ve que trabaja")
    func dosCopias() async throws {
        let destino = FileManager.default.temporaryDirectory.appendingPathComponent("copia-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: destino, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destino) }
        let programador = ProgramadorCopiaBrida(defaults: DefaultsDePrueba.nuevo())
        programador.actualizar(AjustesCopiaProgramadaBrida(frecuencia: .diaria, retencion: 3, destino: destino.path))
        let llegada = SeñalPrueba(), seguir = SeñalPrueba()
        var veces = 0
        func documento() async throws -> DocumentoBrida {
            veces += 1
            llegada.marcar()
            _ = await seguir.esperar(techo: 60)
            throw ErrorBackend.fallo(codigo: "doble", mensaje: "El servicio no contesta.")
        }
        let primera = Task { await programador.ejecutarAhora(documento: documento) }
        _ = await llegada.esperar(techo: 60)
        #expect(programador.copiando)
        #expect(await !programador.ejecutarAhora(documento: documento))
        seguir.marcar()
        _ = await primera.value
        #expect(veces == 1)
        #expect(!programador.copiando)
    }

    @Test("Cada plan pendiente se llama como lo que descarga")
    func nombreDelPlan() {
        let archivo = "model.safetensors"
        #expect(EntradaPlanCatalogo.hf(repo: "autor/modelo", revision: nil, archivo: nil).nombre == "autor/modelo")
        #expect(EntradaPlanCatalogo.hf(repo: "a/uno", revision: nil, archivo: archivo).nombre == "a/uno · model.safetensors")
        #expect(EntradaPlanCatalogo.hf(repo: "a/dos", revision: nil, archivo: archivo).nombre == "a/dos · model.safetensors")
        #expect(EntradaPlanCatalogo.civitai(modelo: "42", version: "7", archivo: nil).nombre == "Civitai 42 · 7")
    }

    // MARK: Prueba local

    private static func trabajo(_ estado: String) -> String {
        #"{"version_contrato":1,"estado":"\#(estado)","job_id":"p1","tipo":"modelo_probar","cancelable":true,"error":null}"#
    }

    @Test("Si la prueba se está parando, la pantalla sigue mirando hasta que para")
    func cancelarPrueba() async throws {
        let almacen = AlmacenPrueba(cliente: BackendCliente(ejecutor: ejecutor([
            "modelo-probar": Self.trabajo("ejecutando"), "trabajo cancelar": Self.trabajo("cancelando"),
            "trabajo estado": Self.trabajo("cancelado")])))
        almacen.intervaloObservador = 0.2
        await almacen.probar(tipo: "embeddings", accion: "probar", motorId: "m", pruebaId: "embedding-pares-v1")
        #expect(almacen.fase == .enCurso)
        await almacen.cancelar()
        #expect(await esperarConPlazo(cada: .milliseconds(20), plazo: .seconds(60)) { almacen.fase == .cancelado })
    }

    @Test("Si la prueba no se deja cancelar, sigue en curso y se dice")
    func cancelarPruebaFalla() async throws {
        let almacen = AlmacenPrueba(cliente: BackendCliente(ejecutor: ejecutor([
            "modelo-probar": Self.trabajo("ejecutando")])))
        almacen.intervaloObservador = 60
        await almacen.probar(tipo: "embeddings", accion: "probar", motorId: "m", pruebaId: "embedding-pares-v1")
        await almacen.cancelar()
        #expect(almacen.fase == .enCurso)
        #expect(almacen.errorTexto != nil)
        #expect(almacen.observadorActivo)
        almacen.detenerObservador()
    }

    // MARK: Confirmaciones y piezas comunes

    @Test("Confirmar dos veces la calibración la pide una vez, y mientras dura no se cancela")
    func confirmarDosVeces() async throws {
        let calibracion = try JSONDecoder().decode(RespuestaCalibracionMemoria.self, from: Data("""
        {"version_contrato":1,"estado":"preparado","tipo":"calibracion","modelo":"demo","contextos":[4096],"efectos":[],
         "confirmacion":{"requerida":true,"huella":"h","confirmado":false},"red":{"usa":false},
         "lee_llavero":false,"error":null}
        """.utf8))
        let llegada = SeñalPrueba(), seguir = SeñalPrueba()
        var veces = 0
        let vista = VistaPulsable(conCapasDePrueba(ConfirmacionAccionVista(calibracion: calibracion) { _ in
            veces += 1
            llegada.marcar()
            _ = await seguir.esperar(techo: 60)
        }), alto: 600)
        defer { vista.cerrar() }
        let confirmar = TextosZona02a.t("confirmar.accion.etiqueta-confirmar",
                                        TextosZona02a.t("zona02a.confirmacionaccionvistaswift.001").lowercased())
        try await vista.pulsar(confirmar)
        try await vista.pulsar(confirmar)
        _ = await llegada.esperar(techo: 60)
        try await Task.sleep(for: .milliseconds(200))
        #expect(veces == 1)
        seguir.marcar()
    }

    @Test("Aceptada la orden, la hoja de confirmar se cierra aunque el trabajo siga")
    func confirmarNoRetiene() async throws {
        let trabajo = Self.trabajo("ejecutando")
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(trabajo.utf8)))
        }))
        let flujo = FlujoAccionesModelo(almacen: almacen, modelo: try modeloPrueba())
        await flujo.preparar(.probar)
        #expect(flujo.solicitud != nil)
        let confirmar = Task { await flujo.confirmar(.trasClicExplicito(accion: "", huella: "")) }
        #expect(await esperarConPlazo(cada: .milliseconds(20), plazo: .seconds(60)) { flujo.fase == .siguiendo })
        #expect(flujo.solicitud == nil)
        #expect(!flujo.textoFase.isEmpty)
        confirmar.cancel()
        await confirmar.value
    }

    @Test("Abrir LM Studio lo abre con un clic, y solo pregunta si no pudo")
    func abrirLMStudio() async throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("estudio-\(UUID()).app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }
        var abiertas: [String] = []
        let vista = VistaPulsable(conCapasDePrueba(BotonAbrirLMStudio(
            rutaApp: app.path, aviso: "", abrir: { ruta, _ in abiertas.append(ruta); return true })), alto: 300)
        defer { vista.cerrar() }
        try await vista.pulsar(TextosZona02d.t("lmstudio.abrir-lm-studio"))
        try await vista.esperar("que se abra") { abiertas.count == 1 }
        #expect(!vista.textos.contains(TextosZona02d.t("lmstudio.no-se-pudo-abrir-lm-studio")))
    }

    @Test("Tras un fallo se puede volver a medir, pero no con una medición viva")
    func medirTrasFallo() throws {
        let almacen = AlmacenBenchmarksMultimedia()
        almacen.fase = .error
        #expect(!almacen.admiteMedir)
        almacen.respuesta = try Fixture.decodificar(RespuestaMedidaMultimedia.self, "benchmarks_real")
        #expect(almacen.admiteMedir)
        almacen.trabajo = TrabajoBenchmarkMultimedia(jobId: "a", estado: .ejecutando, paso: nil, progreso: nil,
                                                     cancelable: false, hijos: [])
        #expect(!almacen.admiteMedir)
        almacen.trabajo?.estado = .fallido
        #expect(almacen.admiteMedir)
    }
}
