//
//  ActualizacionesModelosTests.swift — `actualizaciones` (revisión de lo instalado,
//  solo lectura)
//
//  Fixture REAL capturada (muestra_actualizaciones): nunca se descarga ni se instala
//  nada; la comparación es solo lectura sobre caché.
//
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Revisión de lo instalado", .estadoDePruebaPropio)
struct ActualizacionesModelosTests {
    nonisolated private static let fixture = "muestra_actualizaciones"

    private static func cliente() -> BackendCliente {
        let nombreFixture = Self.fixture
        return BackendCliente(ejecutor: EjecutorDescargas(registro: RegistroDescargas(), responder: { orden in
            respuestaFixture(orden, nombreFixture)
        }))
    }

    @Test("La fixture real decodifica estado, resumen y procedencia")
    func fixtureReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaActualizaciones.self, Self.fixture)
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.error == .ninguno)
        #expect(respuesta.desdeCache == true)
        #expect(respuesta.leeLlavero == true)
        #expect(respuesta.capturado == "2026-11-24T17:18:39+00:00")
        #expect(respuesta.red.usa == false)
        #expect(respuesta.red.proveedores == ["huggingface", "civitai"])
        #expect(respuesta.aviso == nil)
        #expect(respuesta.proximoPermitido == nil)

        #expect(respuesta.modelos.count == 10)
        #expect(respuesta.resumen?.alDia == 8)
        #expect(respuesta.resumen?.sinOrigen == 2)
        #expect(respuesta.resumen?.actualizacion == 0)
        #expect(respuesta.resumen?.otros == 0)

        let primero = try #require(respuesta.modelos.first)
        #expect(primero.id == "hy4-flash")
        #expect(primero.nombre == "hy4-flash")
        #expect(primero.tipo == "chat")
        #expect(primero.origen == "huggingface")
        #expect(primero.estado == "al_dia")
        #expect(primero.disponible == nil)
        #expect(primero.motivo == nil)
        #expect(primero.comprobado == "2026-11-24T17:18:39+00:00")
        let instalado = try #require(primero.instalado)
        #expect(instalado.repo == "Jundot/Hy4-flash-oQ4h-mtp")
        #expect(instalado.revision == "6255edf3c073313496b68b5b4405bc3837ec391a")

        let civitai = try #require(respuesta.modelos.first { $0.id == "civitai:58390:62833" })
        #expect(civitai.tipo == "recurso_civitai")
        #expect(civitai.origen == "civitai")
        let civitaiInstalado = try #require(civitai.instalado)
        #expect(civitaiInstalado.modeloId == 58390)
        #expect(civitaiInstalado.versionId == 62833)

        let sinOrigen = respuesta.modelos.filter { $0.origen == nil }
        #expect(sinOrigen.count == 2)
        #expect(sinOrigen.allSatisfy { $0.instalado == nil })
    }

    @Test("El cliente decodifica la lectura por la allowlist cerrada")
    func clienteLectura() async throws {
        let respuesta = try await Self.cliente().actualizaciones()
        #expect(respuesta.modelos.count == 10)
        #expect(respuesta.resumen?.alDia == 8)
    }

    @Test("Comprobar ahora usa la orden de Motores, relee la lista y nunca se queda sin respuesta")
    @MainActor
    func comprobarAhora() async throws {
        let registro = RegistroMotores()
        func almacen(_ cambios: [String: Any] = [:], problema: String? = nil) throws -> AlmacenActualizaciones {
            let lista = try Fixture.datos(try Fixture.objeto("muestra_actualizaciones").merging(cambios) { _, nuevo in nuevo })
            let problemas = problema.map { #"{"elemento":"modelo","mensaje":"\#($0)"}"# } ?? ""
            let hecha = Data(#"{"version_contrato":1,"estado":"ok","error":null,"elementos":[],"problemas":[\#(problemas)]}"#.utf8)
            return AlmacenActualizaciones(cliente: BackendCliente(ejecutor: MotoresDoble.respuesta(registro: registro) {
                $0 == .actualizacionesElementoComprobar ? hecha : lista
            }), firmador: FirmadorFalsoBrida())
        }
        let bueno = try almacen()
        await bueno.cargar()
        #expect(registro.snapshot().ordenes == [.actualizaciones], "leer no comprueba")
        let alDia = try #require(bueno.respuesta?.modelos.first { $0.estado == "al_dia" }).id
        let sinOrigen = try #require(bueno.respuesta?.modelos.first { $0.estado == "sin_origen" }).id
        await bueno.comprobar(modeloId: alDia)
        #expect(registro.snapshot().ordenes == [.actualizaciones, .actualizacionesElementoComprobar, .actualizaciones])
        let enviado = try #require(registro.snapshot().stdin.first)
        #expect((try JSONSerialization.jsonObject(with: enviado) as? [String: Any])?["categoria"] as? String == "modelo")
        #expect(bueno.comprobacion == .inactivo && bueno.fase == .listo)

        // Terminó sin poder comprobar ese modelo, o ninguno: se dice.
        await bueno.comprobar(modeloId: sinOrigen)
        #expect(bueno.comprobacion == .nota(TextosZona02a.t("ficha.mapa.comprobar-sigue")))
        let sinDisco = try almacen(["omitida": true])
        await sinDisco.comprobar(modeloId: alDia)
        #expect(sinDisco.comprobacion == .fallo(TextosZona02a.t("ficha.mapa.sin-comprobar.desconocido")))
        let roto = try almacen(problema: "no se pudo leer la lista")
        await roto.comprobar(modeloId: alDia)
        guard case .fallo = roto.comprobacion else { Issue.record("un problema del servicio no es una comprobación"); return }
    }

    @Test("La allowlist admite la forma exacta y rechaza refrescos y variantes")
    func allowlist() throws {
        let orden = OrdenBackend(argv: ["actualizaciones", "--json"])
        #expect(orden == .actualizaciones)
        #expect(orden?.argumentos == ["actualizaciones", "--json"])
        #expect(orden?.usaStdinJSON == false)
        #expect(OrdenBackend.esDenegada(["actualizaciones", "--json"]) == false)

        for argv in [
            ["actualizaciones"],
            ["actualizaciones", "--json", "--refrescar"],
            ["actualizaciones", "--json", "extra"],
            ["actualizaciones", "--refresco"],
            ["actualizaciones", "--json", "--otra"],
        ] {
            #expect(OrdenBackend(argv: argv) == nil)
            #expect(OrdenBackend.esDenegada(argv) == false)
        }
    }
}
