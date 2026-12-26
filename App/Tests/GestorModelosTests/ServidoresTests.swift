//
//  ServidoresTests.swift — endpoints copiables y registros redactados
//
//  Los dos JSON son capturas reales de `estado-app` y `logs mcode` del gestor
//  de este Mac. Ninguna prueba arranca servidores ni abre red.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Secuencia de respuestas del doble de backend, una por carga del registro.
nonisolated final class ColaServidores: @unchecked Sendable {
    private let candado = NSLock()
    private var respuestas: [Data]

    init(_ respuestas: [Data]) { self.respuestas = respuestas }

    func siguiente() -> Data {
        candado.lock()
        defer { candado.unlock() }
        return respuestas.isEmpty ? Data() : respuestas.removeFirst()
    }
}

@Suite("Endpoints copiables y registros redactados", .estadoDePruebaPropio)
struct ServidoresTests {
    private func estado() throws -> RespuestaEstadoApp {
        try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_real")
    }

    private func registro() throws -> RespuestaLogsServidor {
        try Fixture.decodificar(RespuestaLogsServidor.self, "logs_mcode_real")
    }

    @Test("La allowlist acepta solo la forma cerrada de logs")
    func allowlist() throws {
        let orden = try #require(OrdenBackend(argv: ["logs", "mcode", "--lineas", "40", "--json"]))
        #expect(orden == .logs(servidor: "mcode", lineas: 40))
        #expect(orden.argumentos == ["logs", "mcode", "--lineas", "40", "--json"])
        #expect(OrdenBackend(argv: ["logs", "../vector", "--lineas", "40", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["logs", "mcode", "--lineas", "5000", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["logs", "mcode", "--json"]) == nil)
    }

    @Test("El snapshot real publica URLs y modelos con puerto del gestor")
    func endpointsReales() throws {
        let endpoints = try estado().endpointsVivos
        #expect(!endpoints.isEmpty)
        #expect(endpoints.allSatisfy { $0.baseUrl.hasPrefix("http://127.0.0.1:") })
        #expect(endpoints.allSatisfy { $0.baseUrl.hasSuffix("/v1") })
        #expect(endpoints.allSatisfy { $0.puerto > 0 && $0.puerto <= 65535 })
        let propios = endpoints.filter { $0.origen == "propio" }
        #expect(!propios.isEmpty)
        #expect(propios.allSatisfy { $0.servidorLogs == $0.idModelo })
    }

    @Test("Copiar genera curl y configuración de harness con el mismo modelo")
    func textosCopiables() throws {
        let servidor = try #require(try estado().endpointsVivos.first)
        #expect(servidor.ejemploCurl.contains(servidor.baseUrl))
        #expect(servidor.ejemploCurl.contains(servidor.idModelo))
        #expect(servidor.ejemploCurl.contains("/chat/completions"))
        let datos = Data(servidor.configHarness.utf8)
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["base_url"] as? String == servidor.baseUrl)
        #expect(objeto["model"] as? String == servidor.idModelo)
        #expect(servidor.configHarness.contains("\n"))
    }

    @Test("Los filtros locales funcionan sobre el snapshot real")
    func filtros() throws {
        let endpoints = try estado().endpointsVivos
        let primero = try #require(endpoints.first)
        let porModelo = FiltroRegistros.endpoints(endpoints, consulta: primero.idModelo)
        #expect(!porModelo.isEmpty)
        #expect(porModelo.allSatisfy { $0.idModelo == primero.idModelo })
        #expect(FiltroRegistros.endpoints(endpoints, consulta: "servidor-que-no-existe").isEmpty)
        let lineas = try registro().lineas
        #expect(FiltroRegistros.lineas(lineas, consulta: "").count == lineas.count)
        #expect(FiltroRegistros.lineas(["gestor mcode", "sin coincidencia"], consulta: "MCODE").count == 1)
    }

    @Test("La cola real está acotada, redactada y con procedencia")
    func colaReal() throws {
        let respuesta = try registro()
        #expect(respuesta.estado == "ok")
        #expect(respuesta.origen == "instancia")
        #expect(respuesta.ruta.hasSuffix(".log"))
        #expect(respuesta.lineas.count <= 200)
        #expect(respuesta.lineasDevueltas == respuesta.lineas.count)
        #expect(respuesta.limiteBytes == 262_144)
        #expect(respuesta.porTamano == false)
        #expect(respuesta.lineasOmitidas ?? 0 > 0)
        #expect(respuesta.avisoLectura?.contains("anteriores") == true)
        #expect(respuesta.redaccion?.aplicada == true)
        let texto = respuesta.textoCopiable
        #expect(!texto.localizedCaseInsensitiveContains("authorization: bearer sk-"))
        #expect(!texto.contains("sk-"))
    }

    private func datosLogs(_ lineas: [String]) -> Data {
        let objeto: [String: Any] = [
            "version_contrato": 1,
            "estado": "ok",
            "servidor": "mcode",
            "ruta": "/Users/.minimax/mcode-servidor.log",
            "origen": "servicio",
            "lineas": lineas,
            "lineas_solicitadas": lineas.count,
            "lineas_devueltas": lineas.count,
            "bytes_leidos": lineas.count * 20,
            "limite_bytes": 262_144,
            "por_tamano": false,
            "lineas_omitidas": 0,
            "truncado": false,
            "redaccion": ["aplicada": true, "marca": "[REDACTADO]"],
            "error": NSNull(),
        ]
        return try! JSONSerialization.data(withJSONObject: objeto)
    }

    @Test("Un id con comillas se escapa en curl y en JSON sin perder el modelo")
    func idConComillas() throws {
        let ident = "modelo'con\"comillas"
        let servidor = EndpointServidor(idModelo: ident, puerto: 8890,
                                        baseUrl: "http://127.0.0.1:8890/v1",
                                        motor: "mlx", origen: "propio", instancia: nil)
        let curl = servidor.ejemploCurl
        #expect(curl.hasPrefix("curl http://127.0.0.1:8890/v1/chat/completions"))
        #expect(!curl.contains("\(ident)'"))
        let cuerpo = try #require(curl.range(of: "-d '")?.upperBound)
        let jsonCurl = String(String(curl[cuerpo...]).dropLast())
            .replacingOccurrences(of: "'\\''", with: "'")
        let objetoCurl = try #require(try JSONSerialization.jsonObject(with: Data(jsonCurl.utf8))
                                     as? [String: Any])
        #expect(objetoCurl["model"] as? String == ident)
        let objetoConfig = try #require(
            try JSONSerialization.jsonObject(with: Data(servidor.configHarness.utf8))
            as? [String: Any]
        )
        #expect(objetoConfig["model"] as? String == ident)
        #expect(objetoConfig["base_url"] as? String == servidor.baseUrl)
    }

    @Test("La cola añade solo líneas nuevas y conserva los ids de las anteriores")
    func colaIncremental() async throws {
        let cola = ColaServidores([
            datosLogs(["uno", "dos", "tres"]),
            datosLogs(["dos", "tres", "nueva", "otra"]),
        ])
        let almacen = AlmacenServidores(cliente: BackendCliente(ejecutor: EjecutorMotores(
            registro: RegistroMotores(), respuesta: { _ in cola.siguiente() }
        )))
        almacen.seleccionar("mcode")
        await almacen.cargarRegistro(lineas: 3)
        let primeros = almacen.lineasPorServidor["mcode"] ?? []
        #expect(primeros.map(\.texto) == ["uno", "dos", "tres"])
        let ids = primeros.map(\.id)
        await almacen.cargarRegistro(lineas: 3)
        let segundos = almacen.lineasPorServidor["mcode"] ?? []
        #expect(segundos.map(\.texto) == ["uno", "dos", "tres", "nueva", "otra"])
        #expect(Array(segundos.prefix(3)).map(\.id) == ids)
        #expect(Set(segundos.map(\.id)).count == segundos.count)
    }

    @Test("El error del registro persiste hasta que una carga tiene éxito")
    func errorPersistente() async throws {
        let cola = ColaServidores([Data(), datosLogs(["uno"])])
        let almacen = AlmacenServidores(cliente: BackendCliente(ejecutor: EjecutorMotores(
            registro: RegistroMotores(), respuesta: { _ in cola.siguiente() }
        )))
        almacen.seleccionar("mcode")
        await almacen.cargarRegistro()
        #expect(almacen.errorRegistro != nil)
        await almacen.cargarRegistro()
        #expect(almacen.errorRegistro == nil)
        #expect(almacen.lineasPorServidor["mcode"]?.map(\.texto) == ["uno"])
    }

    @Test("La cola sigue el final, suelta el seguimiento al subir y vuelve al bajar")
    func seguimientoCola() {
        let alto: CGFloat = 1200
        let visible: CGFloat = 260
        // La última línea está en pantalla justo al abrir y al llegar la respuesta.
        #expect(SeguimientoCola.enElFinal(bordeVisible: alto, altoContenido: alto))
        #expect(SeguimientoCola.enElFinal(bordeVisible: alto - 10, altoContenido: alto))
        #expect(SeguimientoCola.debeDesplazarse(seguir: true, hayLineas: true))
        // El usuario sube con rueda o trackpad: el borde visible deja de estar al final.
        let subido = alto - visible - 120
        #expect(!SeguimientoCola.enElFinal(bordeVisible: subido, altoContenido: alto))
        #expect(!SeguimientoCola.debeDesplazarse(seguir: false, hayLineas: true))
        // Vuelve abajo: el botón «Ir al final» o la propia geometría lo reactiva.
        #expect(SeguimientoCola.enElFinal(bordeVisible: alto, altoContenido: alto))
        #expect(SeguimientoCola.debeDesplazarse(seguir: true, hayLineas: false) == false)
    }

    @Test("El cliente ejecuta la orden cerrada y descodifica el registro")
    func cliente() async throws {
        let registroOrdenes = RegistroMotores()
        let datos = try Fixture.datos("logs_mcode_real")
        let ejecutor = EjecutorMotores(registro: registroOrdenes) { orden in
            guard orden == .logs(servidor: "mcode", lineas: 20) else { return Data() }
            return datos
        }
        let cliente = BackendCliente(ejecutor: ejecutor)
        let respuesta = try await cliente.logs(servidor: "mcode", lineas: 20)
        #expect(respuesta.servidor == "mcode")
        let ordenes = await registroOrdenes.snapshot().ordenes
        #expect(ordenes == [.logs(servidor: "mcode", lineas: 20)])
    }

    @Test("Ejemplo Python usa URL y modelo reales y escapa comillas, barras y saltos de línea")
    func ejemploPythonRealYSeguro() {
        let servidor = EndpointServidor(idModelo: "qwen4\"a\\b\nc", puerto: 8790,
                                        baseUrl: "http://127.0.0.1:8790/v1",
                                        motor: "splash", origen: "propio", instancia: nil)
        let py = servidor.ejemploPython
        #expect(py.contains("from openai import OpenAI"))
        #expect(py.contains("base_url=\"http://127.0.0.1:8790/v1\""))
        #expect(py.contains("model=\"qwen4\\\"a\\\\b\\nc\""))
        #expect(py.contains("chat.completions.create"))
        #expect(EjemploApiLocal.ejemplo(.curl, baseUrl: servidor.baseUrl, modelo: servidor.idModelo) == servidor.ejemploCurl)
        #expect(EjemploApiLocal.ejemplo(.python, baseUrl: servidor.baseUrl, modelo: servidor.idModelo) == py)
    }

    @Test("puertoEfectivo prioriza el puerto del contrato y cae a la URL si falta")
    func puertoEfectivo() {
        #expect(EjemploApiLocal.puertoEfectivo(puerto: 8790, baseUrl: "http://127.0.0.1:9999/v1") == 8790)
        #expect(EjemploApiLocal.puertoEfectivo(puerto: nil, baseUrl: "http://127.0.0.1:8920/v1") == 8920)
        #expect(EjemploApiLocal.puertoEfectivo(puerto: 0, baseUrl: "http://127.0.0.1:8737/v1") == 8737)
        #expect(EjemploApiLocal.puertoEfectivo(puerto: nil, baseUrl: "http://127.0.0.1/v1") == nil)
        #expect(EjemploApiLocal.puertoEfectivo(puerto: nil, baseUrl: nil) == nil)
    }
}
