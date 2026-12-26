// portabilidad: fixture sintético — servidor simulado dentro del proceso, sin red ni modelos
import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

@Suite("Prueba en streaming de Claude Code y Codex", .serialized, .estadoDePruebaPropio)
struct ServicioPruebaUnificadaHarnessTests {
    @Test("Claude Code: llama a la herramienta, devuelve el resultado y lee la respuesta en streaming")
    func messages() async throws {
        let resultado = try await probar(.anthropicMessages, turnos: [
            [#"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t1","name":"brida_validar_endpoint","input":{}}}"#,
             #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"confirmacion\":"}}"#,
             #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"\"Brida\"}"}}"#,
             #"{"type":"message_stop"}"#],
            [#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Todo "}}"#,
             #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"bien"}}"#,
             #"{"type":"message_stop"}"#],
        ])
        #expect(resultado.herramienta == "brida_validar_endpoint")
        #expect(resultado.respuestaFinal == "Todo bien")

        let peticiones = ServidorUnificadoFalso.peticiones.withLock { $0 }
        #expect(peticiones.map(\.ruta) == ["/health", "/v1/messages", "/health", "/v1/messages"])
        let envios = peticiones.filter { $0.ruta == "/v1/messages" }
        #expect(envios.allSatisfy { $0.autorizacion == "Bearer credencial-de-prueba" && $0.cuerpo["stream"] as? Bool == true })
        let mensajes = try #require(envios.last?.cuerpo["messages"] as? [[String: Any]])
        let devuelto = try #require((mensajes.last?["content"] as? [[String: Any]])?.first)
        #expect(devuelto["type"] as? String == "tool_result" && devuelto["tool_use_id"] as? String == "t1")
    }

    @Test("Codex: lo mismo con Responses")
    func responses() async throws {
        let resultado = try await probar(.openAIResponses, turnos: [
            [#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"c1","name":"brida_validar_endpoint","arguments":"{\"confirmacion\":\"Brida\"}"}}"#,
             #"{"type":"response.completed"}"#],
            [#"{"type":"response.output_text.delta","delta":"Listo"}"#, #"{"type":"response.completed"}"#],
        ])
        #expect(resultado.respuestaFinal == "Listo")
        let ultimo = try #require(ServidorUnificadoFalso.peticiones.withLock { $0.last })
        #expect(ultimo.ruta == "/v1/responses")
        let entrada = try #require(ultimo.cuerpo["input"] as? [[String: Any]])
        #expect(entrada.last?["type"] as? String == "function_call_output" && entrada.last?["call_id"] as? String == "c1")
    }

    @Test("Sin herramienta o sin final, la prueba no se da por buena")
    func fallos() async throws {
        await #expect(throws: ErrorPruebaEndpointHarness.herramientaNoAdmitida) {
            try await probar(.anthropicMessages, turnos: [[#"{"type":"message_stop"}"#]])
        }
        await #expect(throws: ErrorPruebaEndpointHarness.respuestaInvalida) {
            try await probar(.openAIResponses, turnos: [[#"{"type":"response.output_text.delta","delta":"a medias"}"#]])
        }
        await #expect(throws: ErrorPruebaEndpointHarness.respuestaInvalida, "Un evento cortado no se pasa por alto") {
            try await probar(.anthropicMessages, turnos: [
                [#"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t1","name":"brida_validar_endpoint","input":{}}}"#,
                 #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"confirmacion\":\"Brida\"}"}}"#,
                 #"{"type":"message_stop"}"#],
                [#"{"type":"content_block_delta","index":0,"delta":{"type":"text_del"#, #"{"type":"message_stop"}"#],
            ])
        }
    }

    @Test("Un modelo apagado se prueba igual: Brida lo enciende al recibir la petición y se le da más tiempo")
    func modeloApagado() async throws {
        let resultado = try await probar(.openAIResponses, turnos: [
            [#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"c1","name":"brida_validar_endpoint","arguments":"{\"confirmacion\":\"Brida\"}"}}"#,
             #"{"type":"response.completed"}"#],
            [#"{"type":"response.output_text.delta","delta":"Listo"}"#, #"{"type":"response.completed"}"#],
        ], activo: false)
        #expect(resultado.respuestaFinal == "Listo")
    }

    @Test("La credencial sale de la orden del perfil; si falla o no devuelve nada, se dice")
    func credencial() async throws {
        let control = FileManager.default.temporaryDirectory.appending(path: "control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: control) }
        let api = ApiUnificadaHarness(control: control, puerto: 8921)
        func orden(_ guion: String) throws {
            try Data("#!/bin/sh\n\(guion)\n".utf8).write(to: control)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: control.path)
        }
        try orden("echo \"$1-$2-$3\"")
        #expect(try await ServicioPruebaUnificadaHarness.pedirCredencial(api) == "unificada-credencial-8921")
        for guion in ["exit 3", "true", "echo dos palabras"] {
            try orden(guion)
            await #expect(throws: ErrorPruebaEndpointHarness.sinCredencial) {
                try await ServicioPruebaUnificadaHarness.pedirCredencial(api)
            }
        }
    }

    @discardableResult
    private func probar(_ protocolo: ProtocoloHarness, turnos: [[String]], activo: Bool = true) async throws -> ResultadoPruebaEndpointHarness {
        ServidorUnificadoFalso.peticiones.withLock { $0 = [] }
        ServidorUnificadoFalso.turnos.withLock { $0 = turnos }
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.protocolClasses = [ServidorUnificadoFalso.self]
        let modelo = ModeloSnapshot(
            idBackend: "modelo-a", nombre: "Modelo A", motor: "mlx", servidorPropio: false, activo: activo,
            trabajando: false, ramGib: 1, usuarios: [], contexto: 40_000, vision: false, opcionesContexto: [],
            razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [], motores: ["mlx"], motorElegido: "mlx", tokS: nil)
        return try await ServicioPruebaUnificadaHarness.probar(
            protocolo: protocolo, modelo: modelo, api: ApiUnificadaHarness(control: URL(filePath: "/sin-usar"), puerto: 8920), sesion: URLSession(configuration: configuracion),
            credencial: { "credencial-de-prueba" })
    }
}

nonisolated private final class ServidorUnificadoFalso: URLProtocol, @unchecked Sendable {
    struct Peticion: @unchecked Sendable {
        let ruta: String
        let autorizacion: String?
        let cuerpo: [String: Any]
    }

    static let peticiones = Mutex<[Peticion]>([])
    static let turnos = Mutex<[[String]]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let cuerpo = (try? JSONSerialization.jsonObject(with: leerCuerpo())) as? [String: Any] ?? [:]
        let peticion = Peticion(ruta: url.path, autorizacion: request.value(forHTTPHeaderField: "Authorization"), cuerpo: cuerpo)
        Self.peticiones.withLock { $0.append(peticion) }
        let esEstado = url.path == "/health"
        let datos = esEstado
            ? #"{"status":"ok","model":null,"en_vuelo":0}"#
            : Self.turnos.withLock { $0.isEmpty ? [] : $0.removeFirst() }.map { "data: \($0)\n\n" }.joined()
        let respuesta = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                        headerFields: ["Content-Type": esEstado ? "application/json" : "text/event-stream"])!
        client?.urlProtocol(self, didReceive: respuesta, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(datos.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func leerCuerpo() -> Data {
        guard let flujo = request.httpBodyStream else { return request.httpBody ?? Data() }
        flujo.open()
        defer { flujo.close() }
        var datos = Data()
        var tramo = [UInt8](repeating: 0, count: 4096)
        while case let leidos = flujo.read(&tramo, maxLength: tramo.count), leidos > 0 { datos.append(contentsOf: tramo[..<leidos]) }
        return datos
    }
}
