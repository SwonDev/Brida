//
//  ApiUnificadaTests.swift — interruptor «API local unificada»
//
//  Ninguna prueba arranca la API ni instala un LaunchAgent: el ejecutor es un
//  doble que registra cada orden y devuelve salidas fijadas aquí.
//

import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Doble del ejecutor: anota las órdenes recibidas y responde con la salida configurada.
nonisolated final class EjecutorUnificadaFalso: EjecutorBackend, @unchecked Sendable {
    struct Llamada: Sendable {
        let orden: OrdenBackend
        let stdin: Data?
    }

    private let candado = NSLock()
    private var llamadas: [Llamada] = []
    private var respuestas: [String: Data]
    private let fallar: Bool

    init(respuestas: [String: String] = [:], fallar: Bool = false) {
        self.respuestas = respuestas.mapValues { Data($0.utf8) }
        self.fallar = fallar
    }

    var registradas: [Llamada] {
        candado.lock()
        defer { candado.unlock() }
        return llamadas
    }

    private func registrar(_ orden: OrdenBackend, stdin: Data?) -> Data {
        candado.lock()
        defer { candado.unlock() }
        llamadas.append(Llamada(orden: orden, stdin: stdin))
        return respuestas[String(describing: orden)] ?? Data()
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let datos = registrar(orden, stdin: jsonStdin)
        if fallar { throw RunnerError.procesoNoDisponible }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

nonisolated private enum SalidasUnificada {
    static let enMarcha = """
    {"version_contrato":1,"estado":"en_marcha","url":"http://127.0.0.1:8920/v1","puerto":8920,"pid":4242,\
    "gestor":"http://127.0.0.1:8790","peticiones":7,"tok_por_s":12.5,"tokens":{"prompt":120,"completion":340},\
    "modelos":["qwen-demo"],"arranque_al_iniciar":false,"error":null}
    """
    static let parada = """
    {"version_contrato":1,"estado":"parada","url":null,"puerto":null,"pid":null,"gestor":null,\
    "peticiones":null,"tok_por_s":null,"tokens":null,"modelos":[],"arranque_al_iniciar":false,"error":null}
    """
    static let error = """
    {"version_contrato":1,"estado":"error","url":"http://127.0.0.1:8920/v1","puerto":8920,"pid":4242,\
    "gestor":null,"peticiones":null,"tok_por_s":null,"tokens":null,"modelos":[],"arranque_al_iniciar":false,\
    "error":{"codigo":"metricas","mensaje":"la API está abierta, pero no responde a la consulta de estado"}}
    """
    static let errorSinProceso = """
    {"version_contrato":1,"estado":"error","url":null,"puerto":8920,"pid":null,"gestor":null,"origen":null,\
    "peticiones":null,"tok_por_s":null,"tokens":null,"modelos":[],"arranque_al_iniciar":false,\
    "error":{"codigo":"motor","mensaje":"falta la orden «unificada» de Brida; vuelve a instalar la aplicación"}}
    """
    static func preparar(huella: String) -> String {
        """
        {"version_contrato":1,"accion":"preparar","activar":true,"ruta":"/Users/x/Library/LaunchAgents/dev.brida.unificada.plist",\
        "explicacion":"Crea el LaunchAgent. Al iniciar sesión, macOS abrirá la API local unificada.",\
        "huella":"\(huella)","arranque_al_iniciar":false,"error":null}
        """
    }
}

@Suite("Interruptor de la API local unificada", .estadoDePruebaPropio)
struct ApiUnificadaTests {
    // MARK: Órdenes

    @Test("Las órdenes de la API local tienen argv cerrado y stdin solo en arranque")
    func argumentosCerrados() {
        #expect(OrdenBackend.unificadaEstado.argumentos == ["unificada", "estado", "--json"])
        #expect(OrdenBackend.unificadaIniciar.argumentos == ["unificada", "iniciar", "--json"])
        #expect(OrdenBackend.unificadaParar.argumentos == ["unificada", "parar", "--json"])
        #expect(OrdenBackend.unificadaArranque.argumentos == ["unificada", "arranque", "--json-stdin"])
        #expect(OrdenBackend.unificadaArranque.usaStdinJSON)
        #expect(!OrdenBackend.unificadaEstado.usaStdinJSON)
        #expect(OrdenBackend.unificadaArranque.limiteStdin == 4 * 1024)
    }

    @Test("Ninguna orden de la API local lleva URL, puerto ni token en argv")
    func sinSecretosNiUrlEnArgv() {
        let todas: [OrdenBackend] = [.unificadaEstado, .unificadaIniciar, .unificadaParar, .unificadaArranque]
        for orden in todas {
            #expect(!orden.argumentos.contains { $0.contains("http") || $0.contains("token") })
        }
    }

    // MARK: Contrato

    @Test("Decodifica el estado en marcha con su URL, métricas y modelos del gateway")
    func decodificaEnMarcha() throws {
        let valor = try JSONDecoder().decode(RespuestaUnificada.self, from: Data(SalidasUnificada.enMarcha.utf8))
        #expect(valor.estadoApp == .enMarcha)
        #expect(valor.url == "http://127.0.0.1:8920/v1")
        #expect(valor.peticiones == 7)
        #expect(valor.tokPorS == 12.5)
        #expect(valor.modelos == ["qwen-demo"])
    }

    @Test("Decodifica la parada sin inventar métricas")
    func decodificaParada() throws {
        let valor = try JSONDecoder().decode(RespuestaUnificada.self, from: Data(SalidasUnificada.parada.utf8))
        #expect(valor.estadoApp == .parada)
        #expect(valor.url == nil)
        #expect(valor.tokPorS == nil)
    }

    @Test("Un estado error llega como dato visible, no como fallo de lectura")
    func decodificaError() throws {
        let valor = try JSONDecoder().decode(RespuestaUnificada.self, from: Data(SalidasUnificada.error.utf8))
        guard case let .error(codigo, mensaje) = valor.estadoApp else {
            Issue.record("se esperaba estado error")
            return
        }
        #expect(codigo == "metricas")
        #expect(mensaje.contains("no responde"))
    }

    // MARK: Almacén

    @Test("Con la API parada, el interruptor la enciende con la orden iniciar")
    @MainActor
    func alternarEnciende() async {
        let ejecutor = EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaEstado): SalidasUnificada.parada,
            String(describing: OrdenBackend.unificadaIniciar): SalidasUnificada.enMarcha,
        ])
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.cargar()
        #expect(!almacen.estaEncendida)
        await almacen.alternar()
        #expect(almacen.estaEncendida)
        #expect(ejecutor.registradas.map(\.orden) == [.unificadaEstado, .unificadaIniciar])
    }

    @Test("Con la API en marcha, el interruptor la detiene con la orden parar")
    @MainActor
    func alternarApaga() async {
        let ejecutor = EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaEstado): SalidasUnificada.enMarcha,
            String(describing: OrdenBackend.unificadaParar): SalidasUnificada.parada,
        ])
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.cargar()
        await almacen.alternar()
        #expect(!almacen.estaEncendida)
        #expect(ejecutor.registradas.last?.orden == .unificadaParar)
    }

    @Test("Arrancar al iniciar sesión solo prepara: no confirma nada sin la explicación")
    @MainActor
    func prepararNoEscribe() async throws {
        let ejecutor = EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaArranque): SalidasUnificada.preparar(huella: "abc123"),
        ])
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.prepararArranque(activar: true)
        let preparado = try #require(almacen.arranquePreparado)
        #expect(preparado.explicacion.contains("LaunchAgent"))
        let stdin = try #require(ejecutor.registradas.first?.stdin)
        let cuerpo = try #require(try JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        #expect(cuerpo["accion"] as? String == "preparar")
        #expect(cuerpo["huella"] == nil)
    }

    @Test("Confirmar envía exactamente la huella que se mostró")
    @MainActor
    func confirmarUsaLaHuellaMostrada() async throws {
        let ejecutor = EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaArranque): SalidasUnificada.preparar(huella: "abc123"),
        ])
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.prepararArranque(activar: true)
        await almacen.confirmarArranque()
        let ultimo = try #require(ejecutor.registradas.last?.stdin)
        let cuerpo = try #require(try JSONSerialization.jsonObject(with: ultimo) as? [String: Any])
        #expect(cuerpo["accion"] as? String == "confirmar")
        #expect(cuerpo["huella"] as? String == "abc123")
    }

    @Test("Cancelar la explicación no envía ninguna confirmación")
    @MainActor
    func cancelarNoConfirma() async {
        let ejecutor = EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaArranque): SalidasUnificada.preparar(huella: "abc123"),
        ])
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.prepararArranque(activar: true)
        almacen.cancelarArranque()
        #expect(almacen.arranquePreparado == nil)
        #expect(ejecutor.registradas.count == 1)
    }

    @Test("Un fallo del proceso deja un aviso legible y la fase de error al leer")
    @MainActor
    func falloVisible() async {
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: EjecutorUnificadaFalso(fallar: true)))
        await almacen.cargar()
        guard case .error = almacen.fase else {
            Issue.record("se esperaba fase de error")
            return
        }
        await almacen.alternar()
        #expect(almacen.avisoEsError)
    }
    // MARK: Estados coherentes, etiquetas reales y arranque sin error

    @Test("Decodifica el origen del proceso: manual o arranque al iniciar sesión")
    func decodificaOrigen() throws {
        let arranque = SalidasUnificada.enMarcha.replacingOccurrences(of: "\"arranque_al_iniciar\":false", with: "\"arranque_al_iniciar\":true")
            .replacingOccurrences(of: "\"error\":null}", with: "\"error\":null,\"origen\":\"arranque\"}")
        let valor = try JSONDecoder().decode(RespuestaUnificada.self, from: Data(arranque.utf8))
        #expect(valor.origen == "arranque")
        #expect(valor.estadoApp == .enMarcha)
    }

    @Test("El estado sin origen sigue decodificando (compatibilidad con respuestas antiguas)")
    func decodificaSinOrigen() throws {
        let valor = try JSONDecoder().decode(RespuestaUnificada.self, from: Data(SalidasUnificada.parada.utf8))
        #expect(valor.origen == nil)
    }

    @Test("La respuesta de arranque trae el puerto que decide el backend")
    func decodificaPuertoArranque() throws {
        let texto = SalidasUnificada.preparar(huella: "h1").replacingOccurrences(of: "\"huella\":\"h1\"", with: "\"puerto\":8920,\"huella\":\"h1\"")
        let valor = try JSONDecoder().decode(RespuestaArranqueUnificada.self, from: Data(texto.utf8))
        #expect(valor.puerto == 8920)
    }

    @Test("La etiqueta del interruptor describe lo que hace: Encender cuando está parada, Detener cuando hay proceso")
    @MainActor
    func etiquetasSegunEstado() async {
        let parada = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaEstado): SalidasUnificada.parada])))
        await parada.cargar()
        #expect(parada.etiquetaInterruptor == "Encender")
        #expect(parada.accionInterruptor == .encender)

        let encendida = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaEstado): SalidasUnificada.enMarcha])))
        await encendida.cargar()
        #expect(encendida.etiquetaInterruptor == "Detener")
        #expect(encendida.accionInterruptor == .detener)
    }

    @Test("Con error y proceso vivo el interruptor ofrece Detener; sin proceso, Reintentar arranca otra vez")
    @MainActor
    func accionesEnError() async {
        let conProceso = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaEstado): SalidasUnificada.error])))
        await conProceso.cargar()
        #expect(conProceso.accionInterruptor == .detener)

        let sinProceso = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaEstado): SalidasUnificada.errorSinProceso])))
        await sinProceso.cargar()
        #expect(sinProceso.accionInterruptor == .reintentar)
    }

    @Test("Con error y proceso vivo, el interruptor manda la orden parar")
    @MainActor
    func detenerDesdeError() async {
        let ejecutor = EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaEstado): SalidasUnificada.error,
            String(describing: OrdenBackend.unificadaParar): SalidasUnificada.parada,
        ])
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.cargar()
        await almacen.alternar()
        #expect(ejecutor.registradas.last?.orden == .unificadaParar)
    }

    @Test("Con error sin proceso, Reintentar manda la orden iniciar")
    @MainActor
    func reintentarDesdeErrorSinProceso() async {
        let ejecutor = EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaEstado): SalidasUnificada.errorSinProceso,
            String(describing: OrdenBackend.unificadaIniciar): SalidasUnificada.enMarcha,
        ])
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.cargar()
        await almacen.alternar()
        #expect(ejecutor.registradas.last?.orden == .unificadaIniciar)
    }

    @Test("«Volver a leer» solo relee el estado: nunca enciende ni apaga la API")
    @MainActor
    func volverALeerSoloRelee() async {
        let ejecutor = EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaEstado): SalidasUnificada.parada,
        ])
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.releer()
        #expect(ejecutor.registradas.map(\.orden) == [.unificadaEstado])
    }

    @Test("Si preparar devuelve error, no queda nada preparado para confirmar y el error se muestra")
    @MainActor
    func prepararConErrorNoOfreceConfirmar() async {
        let conError = """
        {"version_contrato":1,"accion":"preparar","activar":true,"ruta":"/x/dev.brida.unificada.plist",\
        "explicacion":"","huella":"h","arranque_al_iniciar":false,\
        "error":{"codigo":"motor","mensaje":"falta la orden «unificada» de Brida; vuelve a instalar la aplicación"}}
        """
        let ejecutor = EjecutorUnificadaFalso(respuestas: [
            String(describing: OrdenBackend.unificadaArranque): conError,
        ])
        let almacen = AlmacenApiUnificada(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.prepararArranque(activar: true)
        #expect(almacen.arranquePreparado == nil)
        #expect(almacen.avisoEsError)
        #expect(almacen.aviso?.contains("vuelve a instalar la aplicación") == true)
    }

    @Test("EstadoVisibleServidorApi distingue en marcha, parado, puerto ocupado y error genérico")
    func estadoVisibleClasificaPuertoOcupado() {
        #expect(EstadoVisibleServidorApi.desde(.enMarcha).etiqueta == "En marcha")
        #expect(EstadoVisibleServidorApi.desde(.parada).etiqueta == "Parado")
        let porCodigo = EstadoVisibleServidorApi.desde(.error(codigo: "puerto_ocupado", mensaje: "ocupado"))
        #expect(porCodigo.esPuertoOcupado)
        #expect(porCodigo.etiqueta == "Puerto ocupado")
        let porMensaje = EstadoVisibleServidorApi.desde(
            .error(codigo: "arranque", mensaje: "OSError: [Errno 48] Address already in use en 8920")
        )
        #expect(porMensaje.esPuertoOcupado)
        let generico = EstadoVisibleServidorApi.desde(.error(codigo: "motor", mensaje: "no está instalado"))
        #expect(!generico.esPuertoOcupado)
        #expect(generico.etiqueta == "Error")
    }

    @Test("SemillaApiUnificada expone el modo puerto-ocupado para capturas y verificación")
    func semillaPuertoOcupado() async throws {
        let semilla = SemillaApiUnificada(modo: "puerto-ocupado")
        let respuesta = try await semilla.ejecutar(.unificadaEstado, jsonStdin: nil)
        let decodificada = try JSONDecoder().decode(RespuestaUnificada.self, from: respuesta.datos)
        let visible = EstadoVisibleServidorApi.desde(decodificada.estadoApp)
        #expect(visible.esPuertoOcupado)
        #expect(decodificada.puerto == 8920)
    }

    @Test("resumenModelosAdicionales evita duplicar «Modelo servido» con cero o un modelo")
    func resumenModelosEvitaDuplicado() {
        #expect(EjemploApiLocal.resumenModelosAdicionales([]) == nil)
        #expect(EjemploApiLocal.resumenModelosAdicionales(["qwen3.6-27b"]) == nil)
        let varios = EjemploApiLocal.resumenModelosAdicionales(["qwen3.6-27b", "gemma4-e4b"]) { $0.uppercased() }
        #expect(varios == "QWEN3.6-27B, GEMMA4-E4B")
    }

    @Test("REBASE-TRY: si el cuerpo de curl no se puede codificar, el ejemplo conserva «{}» y no se rompe")
    func cuerpoCurlConservaDefectoSiLaCodificacionFalla() {
        struct NoCodificable: Encodable {
            func encode(to encoder: Encoder) throws {
                throw EncodingError.invalidValue(0, .init(codingPath: [], debugDescription: "forzado por la prueba"))
            }
        }
        let fallido = EjemploApiLocal.datosJson(NoCodificable(), con: JSONEncoder())
        #expect(String(decoding: fallido, as: UTF8.self) == "{}")
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys]
        let correcto = EjemploApiLocal.datosJson(["model": "m"], con: codificador)
        #expect(String(decoding: correcto, as: UTF8.self) == #"{"model":"m"}"#)
    }

    @Test("«Datos de demostración» se enciende con --api-unificada, no con la presentación")
    func semillaActivaElDistintivo() {
        // La semilla sustituye al backend por datos sintéticos: la cabecera lo dice.
        #expect(ArgumentosCaptura.hayDatosDemostracion(en: ["Brida", "--api-unificada=encendida"]))
        #expect(ArgumentosCaptura.datosDeDemostracion(en: ["Brida", "--seccion=motores",
                                                           "--api-unificada=puerto-ocupado"]))
        // Sin la clave, una captura de presentación no siembra: no lleva distintivo.
        #expect(!ArgumentosCaptura.hayDatosDemostracion(en: ["Brida", "--seccion=motores",
                                                              "--apariencia=oscuro"]))
    }

    @Test("El botón de copiar anuncia el resultado con la etiqueta que copia")
    func anuncioDeCopia() {
        // El anuncio de VoiceOver y la etiqueta accesible salen de la misma función pura:
        // la prueba comprueba el texto real, no una cadena dentro del código fuente.
        #expect(AnuncioCopiaBrida.anuncio(etiqueta: "URL base de la API local")
                == "URL base de la API local copiado")
        #expect(AnuncioCopiaBrida.etiquetaAccesible(etiqueta: "ejemplo curl", copiado: false)
                == "Copiar ejemplo curl")
        #expect(AnuncioCopiaBrida.etiquetaAccesible(etiqueta: "ejemplo curl", copiado: true)
                == AnuncioCopiaBrida.anuncio(etiqueta: "ejemplo curl"))
    }

    @Test("Retorno y Espacio seleccionan la fila; otras teclas no")
    func teclasDeSeleccionDeFila() {
        #expect(TeclaSeleccionEndpoint.selecciona(.retorno))
        #expect(TeclaSeleccionEndpoint.selecciona(.espacio))
        #expect(!TeclaSeleccionEndpoint.selecciona(.otra))
    }

    @Test("La tecla real que llega a la fila se traduce a su tecla de activación")
    func traduccionDeTeclaReal() {
        #expect(AccionFilaEndpoint.tecla(.return) == .retorno)
        #expect(AccionFilaEndpoint.tecla(.space) == .espacio)
        #expect(AccionFilaEndpoint.tecla(.escape) == .otra)
        #expect(AccionFilaEndpoint.tecla(.tab) == .otra)
        #expect(AccionFilaEndpoint.tecla(KeyEquivalent("a")) == .otra)
    }

    @Test("Retorno y Espacio sobre la fila enfocada ejecutan la misma selección que el clic")
    @MainActor
    func tecladoEjecutaLaMismaSeleccionQueElClic() async throws {
        let ejecutor = EjecutorMotores(registro: RegistroMotores()) { orden in
            guard orden == .estadoApp else { return Data() }
            return try Fixture.datos("estado_app_real")
        }
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor))
        let almacen = AlmacenServidores(cliente: app.cliente)
        await almacen.cargar(con: app)
        let servidores = almacen.endpoints.map(\.servidorLogs)
        let primero = try #require(servidores.first)
        let segundo = try #require(servidores.dropFirst().first)

        // El closure de selección es el mismo que construye la fila real en
        // `PanelServidores.fila`: el manejador de teclado y el clic lo reciben igual.
        let seleccionarFila = { almacen.seleccionar(segundo) }

        // Clic y acción accesible: vía `activar`.
        almacen.seleccionar(primero)
        AccionFilaEndpoint.activar(seleccionar: seleccionarFila)
        let trasClic = almacen.servidorSeleccionado
        #expect(trasClic == segundo, "el clic elige la fila")

        // Retorno sobre la fila enfocada: la misma selección.
        almacen.seleccionar(primero)
        #expect(AccionFilaEndpoint.pulsar(.return, seleccionar: seleccionarFila) == .manejada)
        #expect(almacen.servidorSeleccionado == trasClic, "Retorno ejecuta la selección del clic")

        // Espacio sobre la fila enfocada: la misma selección.
        almacen.seleccionar(primero)
        #expect(AccionFilaEndpoint.pulsar(.space, seleccionar: seleccionarFila) == .manejada)
        #expect(almacen.servidorSeleccionado == trasClic, "Espacio ejecuta la selección del clic")

        // Cualquier otra tecla que llega a la fila enfocada no la activa ni cambia la selección.
        let otras: [KeyEquivalent] = [.escape, .tab, .leftArrow, .upArrow, .delete,
                                      KeyEquivalent("a"), KeyEquivalent("1")]
        for tecla in otras {
            almacen.seleccionar(primero)
            #expect(AccionFilaEndpoint.pulsar(tecla, seleccionar: seleccionarFila) == .ignorada,
                    "la fila no consume la tecla")
            #expect(almacen.servidorSeleccionado == primero, "la tecla no selecciona la fila")
        }
    }

    @Test("El almacén selecciona la fila y la mantiene hasta elegir otra")
    @MainActor
    func seleccionDeFilaEnElAlmacen() async throws {
        let ejecutor = EjecutorMotores(registro: RegistroMotores()) { orden in
            guard orden == .estadoApp else { return Data() }
            return try Fixture.datos("estado_app_real")
        }
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor))
        let almacen = AlmacenServidores(cliente: app.cliente)
        await almacen.cargar(con: app)
        let servidores = almacen.endpoints.map(\.servidorLogs)
        #expect(servidores.count >= 2, "la fixture real tiene al menos dos endpoints")
        let primero = try #require(servidores.first)
        let segundo = try #require(servidores.dropFirst().first)
        #expect(almacen.servidorSeleccionado == primero, "al cargar se elige el primero")

        // Simula la acción de la fila (Retorno/Espacio/clic/accesible): selecciona ese endpoint.
        almacen.seleccionar(segundo)
        #expect(almacen.servidorSeleccionado == segundo)

        // Elegir la fila que ya está seleccionada no cambia nada ni dispara recargas.
        almacen.seleccionar(segundo)
        #expect(almacen.servidorSeleccionado == segundo)
    }
}
