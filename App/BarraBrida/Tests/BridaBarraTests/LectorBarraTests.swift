import Foundation
import Testing
@testable import BarraBrida

@Suite("Pasada de estado", .estadoDePruebaPropio)
struct LectorBarraTests {
    private func lector(_ prueba: RutasDePrueba) -> LectorBarra {
        let red = RedFake(
            escuchando: [8811, 8812, 8813, 8901],
            saludPorPuerto: [
                8811: SaludBarra(modelo: "inkling-2-mini", enVuelo: false),
                8812: SaludBarra(modelo: "inkling-2-mini", enVuelo: true),
            ],
            slotsPorPuerto: [8811: SlotsBarra(ocupado: false)],
            imagenes: [8901]
        )
        let procesos = ProcesosFake(
            inicios: [4242: 100, 4243: 200],
            huellas: [4242: 55.6, 4243: 12.3],
            pids: [8811: 4242, 8813: 4243],
            wired: 60.5, total: 128, presion: 1,
            vivos: [4242, 4243], swapUsada: 1.8, swapTotal: 8
        )
        return LectorBarra(rutas: prueba.rutas, procesos: procesos, red: red)
    }

    @Test func componeLaInstantaneaCompleta() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let estado = await lector(prueba).leer()
        guard case let .viva(instantanea) = estado else {
            Issue.record("Se esperaba una instantánea viva")
            return
        }
        #expect(instantanea.modelos.count == 4)
        let inkling = try #require(instantanea.modelos.first { $0.id == "inkling-2-mini" })
        #expect(inkling.activo)
        #expect(inkling.trabajando)
        #expect(inkling.ramGib == 55.6)
        #expect(inkling.usuarios == ["OMP"])
        #expect(inkling.opcionesContexto == [131072, 262144])
        #expect(inkling.tokS == 95.5)
        #expect(inkling.motores == ["mtplx", "omlx"])
        #expect(instantanea.modelosCargados.count == 1)
        #expect(instantanea.wiredGib == 60.5)
        #expect(instantanea.ramTotalGib == 128)
        #expect(instantanea.descargas.count == 2)
        #expect(instantanea.avisos.count == 5)
        #expect(instantanea.historialAvisos.count == 3)
        #expect(instantanea.detectados.count == 8)
        #expect(instantanea.modelosImagen.first?.activo == true)
        #expect(instantanea.ramEnModelos == 55.6)
        #expect(instantanea.swapUsadaGib == 1.8)
        #expect(instantanea.swapTotalGib == 8)
        #expect(instantanea.descargaActiva?.porcentaje == 67)
        #expect(instantanea.ramTotalGib > 0)
    }

    /// La barra es otro proceso y compone la misma respuesta que `estado-app`: con estas mismas fuentes, qué está
    /// cargado, dónde, con cuánta memoria y contexto y desde cuándo.
    @Test func diceLoMismoQueLaAppSobreLoQueEstaEnMarcha() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let carga: [String: Any] = ["pid": 4242, "inicio": 100, "desde": 1_796_000_000,
                                    "configuracion": ["motor": "mtplx", "contexto": 131_072]]
        // La segunda es de un proceso que ya no está: no dice nada del modelo.
        let cargas = ["cargas": ["inkling-2-mini": carga, "hy4-flash": carga.merging(["inicio": 1]) { $1 }]]
        try JSONSerialization.data(withJSONObject: cargas).write(to: prueba.rutas.estado("cargas.json"))
        guard case let .viva(instantanea) = await lector(prueba).leer() else {
            Issue.record("Se esperaba una instantánea viva")
            return
        }
        let modelo = try #require(instantanea.modelosCargados.first)
        #expect(instantanea.modelosCargados.count == 1)
        #expect(modelo.id == "inkling-2-mini")
        #expect(modelo.ramGib == 55.6)
        #expect(modelo.cargadoDesde == Date(timeIntervalSince1970: 1_796_000_000))
        #expect(modelo.usuarios == ["OMP"])
        #expect(instantanea.modelosCargados.first?.contextoVisible == "128K de 1M")
        #expect(modelo.contextoActivo == 131_072)
        #expect(modelo.contextoEsActivo(131_072))
        #expect(!modelo.contextoEsActivo(262_144),
                "el contexto marcado no puede ser el del catálogo si se cargó con otro")
    }

    @Test func sinCatalogoDevuelveElErrorDeCabecera() async {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-barra-sin-catalogo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let estado = await LectorBarra(rutas: RutasBarra(home: home),
                                       procesos: ProcesosFake(), red: RedFake()).leer()
        guard case let .error(motivo) = estado else {
            Issue.record("Se esperaba el estado de error")
            return
        }
        #expect(motivo == "No puedo leer el estado de los modelos")
    }

    @Test func medidasIgnoraLasPruebasDeHumo() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let medidas = await lector(prueba).medidasRepresentativas()
        #expect(medidas["inkling-2-mini"]?["mtplx"] == 95.5)
    }
}
