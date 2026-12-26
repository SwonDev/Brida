//
//  SeguridadTests.swift — regresiones de la auditoría de seguridad
//
//  Pruebas puras y locales: ninguna abre red, pide micrófono ni ejecuta el backend.
//  Cubren tres fallos posibles de seguridad.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Límites de confianza de la app", .estadoDePruebaPropio)
struct SeguridadTests {

    // MARK: - WebSocket de voz

    @Test("Solo se conecta a loopback con esquema ws/wss")
    func websocketSoloLoopback() throws {
        #expect(EstadoServicioVoz.urlLoopback("ws://127.0.0.1:8741/v1/realtime") != nil)
        #expect(EstadoServicioVoz.urlLoopback("wss://localhost:8742/v1/duplex") != nil)
        for mala in ["ws://externo.example/ws", "https://127.0.0.1:8741/ws",
                     "ws://user@127.0.0.1:8741/ws", "ws://127.0.0.1:8741/ws?x=1",
                     "ws://127.0.0.1:8741/ws#f", "ws://127.0.0.1:0/ws", "basura"] {
            #expect(EstadoServicioVoz.urlLoopback(mala) == nil, "Aceptada: \(mala)")
        }
    }

    @Test("La cabecera del token es fija y no la elige el backend")
    func cabeceraSoloPermitida() throws {
        #expect(EstadoServicioVoz.cabeceraTokenPermitida == "X-Gestor-Token")
        let estado = try JSONDecoder().decode(EstadoServicioVoz.self, from: Data("""
        {"version_contrato":1,"estado":"activo","url_tiempo_real":"ws://127.0.0.1:8741/v1/realtime",
         "cabecera_token":"X-Gestor-Token","token":"token-secreto","modelo":null,"pid":1,
         "reposo_s":600,"muestreo_hz":24000,"muestras_por_trama":3200,"aplazado":null,"error":null}
        """.utf8))
        #expect(estado.cabeceraTokenSegura == "X-Gestor-Token")
        let sin = estado.sinToken()
        #expect(sin.token == nil)
        #expect(sin.estado == "activo")
        let mala = try #require(try? JSONDecoder().decode(EstadoServicioVoz.self, from: Data("""
        {"version_contrato":1,"estado":"activo","url_tiempo_real":"ws://127.0.0.1:8741/ws",
         "cabecera_token":"Cookie","token":"t","aplazado":null,"error":null}
        """.utf8)))
        #expect(mala.cabeceraTokenSegura == nil)
    }

    @Test("Un estado con URL externa no se considera activo")
    func estadoExternoNoActivo() throws {
        let externo = try JSONDecoder().decode(EstadoServicioVoz.self, from: Data("""
        {"version_contrato":1,"estado":"activo","url_tiempo_real":"wss://atacante.example/ws",
         "cabecera_token":"X-Gestor-Token","token":"t","aplazado":null,"error":null}
        """.utf8))
        #expect(externo.url == nil)
        #expect(!externo.activo)
    }

    @Test("El transporte rechaza URLs externas antes de poner el token")
    func transporteRechazaExterno() async throws {
        let cliente = ClienteWebSocketRealtimeVoz()
        let externa = try #require(URL(string: "ws://atacante.example/ws"))
        await #expect(throws: ErrorWebSocketVoz.urlNoPermitida) {
            try await cliente.conectar(url: externa, token: "token-secreto",
                                       cabecera: EstadoServicioVoz.cabeceraTokenPermitida)
        }
    }

    // MARK: - URLs externas

    @Test("Los enlaces externos solo aceptan https y hosts exactos")
    func enlacesExternosSoloHttpsYHostsFijos() {
        let hosts: Set<String> = ["x.com", "www.x.com"]
        #expect(EnlacesBrida.seguro("https://x.com/i/status/1", hosts: hosts) != nil)
        #expect(EnlacesBrida.seguro("https://X.COM/i/status/1", hosts: hosts) != nil)
        for mala in ["httpfoo://x.com/x", "http://x.com/x", "https://x.com.evil.test/x",
                     "https://user@x.com/x", "https://x.com:8443/x", "https://x.com/x#f", "null"] {
            #expect(EnlacesBrida.seguro(mala, hosts: hosts) == nil, "Aceptada: \(mala)")
        }
        #expect(EnlacesBrida.ultimaPalabra("splash bloqueado https://github.com/org/repo")
                == "https://github.com/org/repo")
        #expect(EnlacesBrida.seguro("https://github.com/org/repo", hosts: ["github.com"]) != nil)
        #expect(EnlacesBrida.seguro("httpfoo://github.com/org/repo", hosts: ["github.com"]) == nil)
    }

    // MARK: - Importación JSON

    private func copia(nombre: String, bytes: Int) throws -> URL {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("s104-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let url = carpeta.appendingPathComponent(nombre)
        try Data(repeating: 0x20, count: bytes).write(to: url)
        return url
    }

    @Test("La importación rechaza un archivo grande antes de leerlo")
    func importacionRechazaArchivoGrande() throws {
        let url = try copia(nombre: "grande.json", bytes: DocumentoBrida.longitudMaxima + 1)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        guard case .failure(let error) = ExportadorBrida.leerSeguro(de: url) else {
            Issue.record("Se aceptó un archivo de más de 4 MB")
            return
        }
        #expect(error == .demasiadoGrande)
    }

    @Test("La importación sanea el manifiesto con la allowlist")
    func importacionSaneaManifiesto() throws {
        let documento = DocumentoBrida(
            manifiesto: [ModeloManifiesto(origen: "hf", id: "org/modelo")]
        )
        let datos = try #require(documento.codificada())
        guard case .success(let leido) = ExportadorBrida.importar(datos) else {
            Issue.record("Se rechazó una copia válida")
            return
        }
        #expect(leido.manifiesto.count == 1)
        #expect(leido.manifiesto[0].origen == "hf")

        var objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        objeto["manifiesto"] = [["origen": "otro", "id": "org/modelo"]]
        let sucio = try JSONSerialization.data(withJSONObject: objeto)
        guard case .failure(let error) = ExportadorBrida.importar(sucio) else {
            Issue.record("Se aceptó un manifiesto fuera de la allowlist")
            return
        }
        #expect(error == .esquemaInvalido)
    }
}
