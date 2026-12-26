//
//  NovedadesTests.swift — `motores-descubrir` (descubrimiento y novedades de
//  X, solo lectura)
//
//  Fixtures REALES capturadas (muestra_motores_descubrir / novedades_x):
//  navegación de lecturas sin instalar ni descargar nada.
//
import Foundation
import GestorModelosCore
import Testing

@Suite("Descubrimiento y novedades de X", .estadoDePruebaPropio)
struct NovedadesTests {
    private static func cliente(_ nombreFixture: String) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDescargas(registro: RegistroDescargas(), responder: { orden in
            respuestaFixture(orden, nombreFixture)
        }))
    }

    @Test("La fixture real de motores decodifica fuentes, categoría e instalaciones")
    func motoresDescubrirFixture() throws {
        let respuesta = try Fixture.decodificar(RespuestaMotoresDescubrir.self, "muestra_motores_descubrir")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.error == .ninguno)
        #expect(respuesta.capturado == "2026-12-01T12:03:16+00:00")
        #expect(respuesta.fuentes.count == 9)
        #expect(respuesta.novedades.count == 156)
        #expect(respuesta.errores.isEmpty)
        #expect(respuesta.desdeCache == true)
        #expect(respuesta.instala == false)
        #expect(respuesta.porCategoria["motor_texto"] == 109)
        #expect(respuesta.porCategoria["cliente"] == 32)
        #expect(respuesta.porCategoria["otro"] == 5)
        #expect(respuesta.porCategoria["motor_audio"] == 10)
        #expect(respuesta.red.usa == true)
        #expect(respuesta.red.proveedores == ["GitHub"])
        #expect(respuesta.red.peticionesEstimadas == 8)
        #expect(respuesta.aviso == nil)
        #expect(respuesta.proximoPermitido == nil)
        let primera = try #require(respuesta.novedades.first)
        #expect(primera.nombre == "llama.cpp")
        #expect(primera.categoria == "motor_texto")
        #expect(primera.categoriaMotivo == "consulta de motores de X: tema «llama.cpp»")
        #expect(primera.modalidades == ["motor_texto"])
        #expect(primera.estrellas == nil)
        #expect(primera.yaGestionado == nil)
        #expect(primera.repo == nil)
        #expect(primera.enlace == "https://x.com/i/status/2125317662612041819")
    }

    @Test("La fixture real de novedades-x decodifica canal, consultas y el reparto de tipos")
    func novedadesXFixture() throws {
        let respuesta = try Fixture.decodificar(RespuestaNovedadesX.self, "novedades_x")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.error == .ninguno)
        #expect(respuesta.recogiendo == false)
        #expect(respuesta.ultimaRecogida == "2026-12-01T11:56:03+00:00")
        #expect(respuesta.consultas.count == 19)
        // Valor decodificado de la fixture; la ruta es sintética (usuario-prueba), no la cuenta real.
        #expect(respuesta.archivoConsultas == "/Users/usuario-prueba/.config/modelos-locales/novedades-x.json")
        #expect(respuesta.red.usa == false)
        #expect(respuesta.aviso == nil)
        let canal = try #require(respuesta.canal)
        #expect(canal.estado == "unverified")
        #expect(canal.verificado == false)
        #expect(respuesta.items.count == 166)
        let modelos = respuesta.items.filter { $0.tipo == "modelo" }
        let motores = respuesta.items.filter { $0.tipo == "motor" }
        #expect(modelos.count == 93)
        #expect(motores.count == 73)
        let primera = try #require(respuesta.items.first)
        #expect(primera.tipo == "motor")
        #expect(primera.nombre == "llama.cpp")
        #expect(primera.autor == "ollama")
        #expect(primera.procedencia == "agent-reach twitter search «llama.cpp release»")
        #expect(respuesta.errores.isEmpty)
    }

    @Test("Los enlaces de X aceptan destinos tipados sin exigirlos en cachés antiguas")
    func destinoXTipado() throws {
        var objeto = try Fixture.objeto("novedades_x")
        var items = try #require(objeto["items"] as? [[String: Any]])
        items[0]["destino"] = [
            "proveedor": "civitai", "identificador": "91234", "version": "56789",
            "url": "https://civitai.com/models/91234?modelVersionId=56789",
        ]
        objeto["items"] = items
        let nueva = try JSONDecoder().decode(RespuestaNovedadesX.self, from: Fixture.datos(objeto))
        let destino = try #require(nueva.items.first?.destino)
        #expect(destino.proveedor == "civitai")
        #expect(destino.identificador == "91234")
        #expect(destino.version == "56789")
        #expect(destino.url?.contains("modelVersionId=56789") == true)

        let antigua = try Fixture.decodificar(RespuestaNovedadesX.self, "novedades_x")
        #expect(antigua.items.allSatisfy { $0.destino == nil })
        #expect(antigua.catalogoMotores == nil)
    }

    @Test("Una entrada sin destino lleva su motivo y el resumen de destinos se decodifica")
    func destinoMotivoYResumen() throws {
        var objeto = try Fixture.objeto("novedades_x")
        var items = try #require(objeto["items"] as? [[String: Any]])
        items[0]["destino"] = nil
        items[0]["destino_motivo"] = "enlace_no_guardado"
        objeto["items"] = items
        objeto["destinos"] = ["total": 200, "con_ficha": 6,
                              "motivos": ["enlace_no_guardado": 189, "repo_sin_verificar": 5]]
        let respuesta = try JSONDecoder().decode(RespuestaNovedadesX.self, from: Fixture.datos(objeto))
        #expect(respuesta.items.first?.destinoMotivo == "enlace_no_guardado")
        #expect(respuesta.destinos?.conFicha == 6)
        #expect(respuesta.destinos?.motivos["repo_sin_verificar"] == 5)
    }

    @Test("Las lecturas viajan por la allowlist cerrada")
    func allowlistLecturas() throws {
        let motores = OrdenBackend(argv: ["motores-descubrir", "--json"])
        #expect(motores == .motoresDescubrir)
        #expect(motores?.usaStdinJSON == false)
        #expect(motores?.argumentos == ["motores-descubrir", "--json"])
        let x = OrdenBackend(argv: ["novedades-x", "--json"])
        #expect(x == .novedadesX)
        #expect(x?.usaStdinJSON == false)
        let actualizaciones = OrdenBackend(argv: ["actualizaciones", "--json"])
        #expect(actualizaciones == .actualizaciones)
        #expect(actualizaciones?.usaStdinJSON == false)

        for argv in [
            ["motores-descubrir"],
            ["motores-descubrir", "--json", "--refrescar"],
            ["motores-descubrir", "--json", "extra"],
            ["motores-descubrir", "--json", "--otro"],
            ["motores-descubrir", "--refresco"],
            ["novedades-x"],
            ["novedades-x", "--json", "--refrescar"],
            ["novedades-x", "--json", "extra"],
            ["actualizaciones"],
            ["actualizaciones", "--json", "--refrescar"],
            ["actualizaciones", "--json", "extra"],
        ] {
            #expect(OrdenBackend(argv: argv) == nil)
            #expect(OrdenBackend.esDenegada(argv) == false)
        }
    }

    @Test("El cliente decodifica las lecturas sin lanzar acciones")
    func clienteLecturas() async throws {
        let clienteMotores = Self.cliente("muestra_motores_descubrir")
        let motores = try await clienteMotores.motoresDescubrir()
        #expect(motores.novedades.count == 156)

        let clienteX = Self.cliente("novedades_x")
        let x = try await clienteX.novedadesX()
        #expect(x.items.count == 166)

        let clienteActualizaciones = Self.cliente("muestra_actualizaciones")
        let actualizaciones = try await clienteActualizaciones.actualizaciones()
        #expect(actualizaciones.modelos.count == 10)
    }
}
