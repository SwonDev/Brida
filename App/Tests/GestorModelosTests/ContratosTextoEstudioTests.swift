//
//  ContratosTextoEstudioTests.swift — contrato de `texto-estudio --json-stdin`
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Ejecutor falso que devuelve una respuesta fijada y guarda lo que recibe.
final class EjecutorTextoEstudioFalso: EjecutorBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var codigo: Int32
    private var datos: Data
    private var fallo: Error?
    private var ordenesRecibidas: [OrdenBackend] = []
    private var entradasRecibidas: [Data] = []
    /// Respuesta según lo que se pide, en el hilo de la interfaz; sin ella vale la fija.
    var alEjecutar: (@MainActor (Data) -> String)?

    init(codigo: Int32 = 0, datos: String, fallo: Error? = nil) {
        self.codigo = codigo
        self.datos = Data(datos.utf8)
        self.fallo = fallo
    }

    func responder(codigo: Int32 = 0, datos: String? = nil, fallo: Error? = nil) {
        lock.lock()
        defer { lock.unlock() }
        self.codigo = codigo
        if let datos { self.datos = Data(datos.utf8) }
        self.fallo = fallo
    }

    var ordenes: [OrdenBackend] {
        lock.lock()
        defer { lock.unlock() }
        return ordenesRecibidas
    }

    var entradas: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return entradasRecibidas
    }

    /// Registro y lectura del estado bajo el cerrojo, fuera del contexto asíncrono.
    private func registrarYPendiente(_ orden: OrdenBackend,
                                     jsonStdin: Data?) -> (Int32, Data, Error?) {
        lock.lock()
        defer { lock.unlock() }
        ordenesRecibidas.append(orden)
        if let jsonStdin { entradasRecibidas.append(jsonStdin) }
        return (codigo, datos, fallo)
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        var (codigo, datos, fallo) = registrarYPendiente(orden, jsonStdin: jsonStdin)
        if let alEjecutar, let jsonStdin { datos = Data(await alEjecutar(jsonStdin).utf8) }
        if let fallo { throw fallo }
        return RespuestaRunner(orden: orden, codigoSalida: codigo, datos: datos, errorEstandar: Data())
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?,
                  alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws -> RespuestaRunner {
        try await ejecutar(orden, jsonStdin: jsonStdin)
    }
}

enum RespuestasTextoFixture {
    static let modelos = """
    [{"ident":"qwen3-8b-4bit","nombre":"Qwen3 8B 4-bit","motor":"mlx-serve",
      "motores":["mlx-serve","mtplx"],"puerto":8080,"cargado":true,"en_vuelo":0,
      "instalado":true,"vision":false,"contexto":32768,"pesos_gib":4.5},
     {"ident":"llama-3.1-8b-q4","nombre":"Llama 3.1 8B Q4","motor":"llamacpp",
      "motores":["llamacpp"],"puerto":8081,"cargado":false,"en_vuelo":0,
      "instalado":true,"vision":false,"contexto":8192,"pesos_gib":4.9}]
    """

    static let parametros = """
    {"temperatura":{"min":0,"max":2,"defecto":0.7,"paso":0.1,"tipo":"real"},
     "top_p":{"min":0,"max":1,"defecto":0.95,"paso":0.05,"tipo":"real"},
     "max_tokens":{"min":1,"max":4096,"defecto":512,"paso":1,"tipo":"entero"}}
    """

    static var estado: String {
        """
        {"version_contrato":1,"accion":"estado","estado":"ok","modelos":\(modelos),
         "parametros":\(parametros),"texto":null,"modelo":null,"metricas":null,"error":null}
        """
    }

    static var generado: String {
        """
        {"version_contrato":1,"accion":"generar","estado":"ok","modelos":\(modelos),
         "parametros":\(parametros),"texto":"Hola desde local",
         "modelo":{"ident":"qwen3-8b-4bit","puerto":8080,"motor":"mlx-serve"},
         "metricas":{"caracteres":17,"palabras":3,"tokens_salida":4,"duracion_s":0.42},
         "error":null}
        """
    }

    static let sinModelo = """
    {"version_contrato":1,"accion":"generar","estado":"error","modelos":[],
     "parametros":null,"texto":null,"modelo":null,"metricas":null,
     "error":{"codigo":"sin-modelo","mensaje":"No hay ningún modelo cargado."}}
    """

    static let textoVacio = """
    {"version_contrato":1,"accion":"generar","estado":"ok","modelos":[],"parametros":null,
     "texto":"","modelo":null,"metricas":null,"error":null}
    """

    static let ocupado = """
    {"version_contrato":1,"accion":"generar","estado":"error","modelos":[],"parametros":null,
     "texto":null,"modelo":null,"metricas":null,
     "error":{"codigo":"ocupado","mensaje":"El modelo está respondiendo ahora mismo."}}
    """
}

@Suite("Estudio Texto — contrato", .estadoDePruebaPropio)
struct ContratosTextoEstudioTests {
    private func objeto(_ datos: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @Test("estado lee los modelos y las reglas, y envía solo la acción")
    func estadoSeDecodifica() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)
        let cliente = BackendCliente(ejecutor: ejecutor)
        let respuesta = try await cliente.estadoTextoEstudio()
        #expect(respuesta.versionContrato == 1)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.modelos.count == 2)
        #expect(respuesta.modelos.first?.ident == "qwen3-8b-4bit")
        #expect(respuesta.modelos.first?.cargado == true)
        #expect(respuesta.modelos.last?.enVuelo == 0)
        #expect(respuesta.parametros?["temperatura"]?.defecto == 0.7)
        #expect(respuesta.parametros?["top_p"]?.paso == 0.05)
        #expect(respuesta.parametros?["max_tokens"]?.max == 4096)

        #expect(ejecutor.ordenes == [.textoEstudio])
        let enviado = try objeto(try #require(ejecutor.entradas.first))
        #expect(enviado["version_contrato"] as? Int == 1)
        #expect(enviado["accion"] as? String == "estado")
        #expect(enviado["modelo"] == nil)
        #expect(enviado["prompt"] == nil)
        #expect(enviado["sistema"] == nil)
        #expect(enviado["parametros"] == nil)
    }

    @Test("generar envía parámetros básicos y omite sistema cuando es nulo")
    func generarOmiteSistemaNulo() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.generado)
        let cliente = BackendCliente(ejecutor: ejecutor)
        let respuesta = try await cliente.generarTextoEstudio(
            modelo: "qwen3-8b-4bit", prompt: "Hola", sistema: nil,
            temperatura: 0.4, topP: 0.8, maxTokens: 128)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.texto == "Hola desde local")
        #expect(respuesta.modelo?.ident == "qwen3-8b-4bit")
        #expect(respuesta.modelo?.puerto == 8080)
        #expect(respuesta.metricas?.tokensSalida == 4)
        #expect(respuesta.metricas?.duracionS == 0.42)

        #expect(ejecutor.ordenes == [.textoEstudio])
        let enviado = try objeto(try #require(ejecutor.entradas.first))
        #expect(enviado["accion"] as? String == "generar")
        #expect(enviado["modelo"] as? String == "qwen3-8b-4bit")
        #expect(enviado["prompt"] as? String == "Hola")
        #expect(enviado["sistema"] == nil)
        let parametros = try #require(enviado["parametros"] as? [String: Any])
        #expect(parametros["temperatura"] as? Double == 0.4)
        #expect(parametros["top_p"] as? Double == 0.8)
        #expect(parametros["max_tokens"] as? Int == 128)
    }

    @Test("generar incluye la instrucción de sistema cuando existe")
    func generarIncluyeSistema() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.generado)
        let cliente = BackendCliente(ejecutor: ejecutor)
        _ = try await cliente.generarTextoEstudio(
            modelo: "qwen3-8b-4bit", prompt: "Hola", sistema: "Responde en español.",
            temperatura: 0.7, topP: 0.95, maxTokens: 512)
        let enviado = try objeto(try #require(ejecutor.entradas.first))
        #expect(enviado["sistema"] as? String == "Responde en español.")
    }

    @Test("un error tipado con código distinto de cero se lee como sobre con su código")
    func errorTipadoSeDecodifica() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(codigo: 1, datos: RespuestasTextoFixture.ocupado)
        let cliente = BackendCliente(ejecutor: ejecutor)
        let respuesta = try await cliente.generarTextoEstudio(
            modelo: "qwen3-8b-4bit", prompt: "Hola", temperatura: 0.7, topP: 0.95, maxTokens: 64)
        #expect(respuesta.estado == "error")
        #expect(respuesta.texto == nil)
        #expect(respuesta.error?.codigo == "ocupado")
        #expect(respuesta.error?.mensaje == "El modelo está respondiendo ahora mismo.")
    }

    @Test("una respuesta sin versión de contrato se rechaza como datos no válidos")
    func respuestaSinVersionSeRechaza() async {
        let ejecutor = EjecutorTextoEstudioFalso(datos: #"{"estado":"ok","modelos":[]}"#)
        let cliente = BackendCliente(ejecutor: ejecutor)
        await #expect(throws: ErrorBackend.self) {
            _ = try await cliente.estadoTextoEstudio()
        }
        let noJSON = BackendCliente(ejecutor: EjecutorTextoEstudioFalso(datos: "no es json"))
        await #expect(throws: ErrorBackend.self) {
            _ = try await noJSON.estadoTextoEstudio()
        }
    }

    @Test("la entrada codifica solo los campos presentes")
    func entradaCodificaOpcionales() throws {
        let estado = try objeto(try JSONEncoder().encode(EntradaTextoEstudio.estado))
        #expect(estado.keys.sorted() == ["accion", "version_contrato"])
        let generar = try objeto(try JSONEncoder().encode(EntradaTextoEstudio.generar(
            modelo: "qwen3", prompt: "Hola", sistema: nil,
            parametros: ParametrosTextoEstudio(temperatura: 0.7, topP: 0.95, maxTokens: 512))))
        #expect(generar["sistema"] == nil)
        #expect(generar["accion"] as? String == "generar")
        #expect(generar["modelo"] as? String == "qwen3")
    }
}
