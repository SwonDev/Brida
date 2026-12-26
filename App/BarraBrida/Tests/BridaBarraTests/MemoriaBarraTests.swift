import Foundation
import Testing
@testable import BarraBrida

@Suite("Memoria y opciones de contexto", .estadoDePruebaPropio)
struct MemoriaBarraTests {
    private var perfil: PerfilHardwareBarra {
        PerfilHardwareBarra(ramGib: 128, techoGib: 104, wiredReposoGib: 3.2)
    }

    @Test func modeloMedidoConDosPuntos() throws {
        let specs = try CatalogoBarra.leer(Fixture.url("catalogo"))
        let inkling = try #require(specs.first { $0.id == "inkling-2-mini" })
        let memoria = JSONBarra.leer(Fixture.url("memoria-modelos")) as? [String: Any] ?? [:]
        let opciones = MemoriaBarra.opcionesContexto(
            spec: inkling, perfil: perfil, presion: 1, memoria: memoria, wiredMedido: [:]
        )
        #expect(opciones == [131072, 262144])
    }

    @Test func modeloEstimadoConMedidaPrevia() throws {
        let specs = try CatalogoBarra.leer(Fixture.url("catalogo"))
        let hy4 = try #require(specs.first { $0.id == "hy4-flash" })
        let wired = JSONBarra.leer(Fixture.url("wired-medido")) as? [String: Any] ?? [:]
        let memoria = JSONBarra.leer(Fixture.url("memoria-modelos")) as? [String: Any] ?? [:]
        let opciones = MemoriaBarra.opcionesContexto(
            spec: hy4, perfil: perfil, presion: 1, memoria: memoria, wiredMedido: wired
        )
        #expect(opciones == [131072])
    }

    @Test("El contexto que el motor reserva con la primera petición no cuenta también como pico")
    func picoSinRepetirElContexto() {
        let spec = SpecBarra(
            id: "m", motor: "splash", motorElegido: nil, puerto: nil, servicio: nil,
            contexto: 524_288, contextoMax: 1_048_576, vision: false, pesosGib: 19.5, kvKibPorToken: 16,
            razonamientoDefecto: nil, razonamientoForzar: false, plantillaRazonamiento: [:],
            motores: ["splash"], medir: true, tokSMedido: nil
        )
        func memoria(_ puntos: [[String: Any]]) -> [String: Any] { ["m": ["splash": ["puntos": puntos]]] }
        // Un contexto: recién cargado ocupa 3,7 y al contestar llega a 26, menos que los 30 que ya cuentan sus pesos y contexto.
        let uno = MemoriaBarra.modeloMemoria(
            spec: spec, memoria: memoria([["contexto": 524_288, "huella_gib": 3.7, "pico_gib": 22.3]]), wiredMedido: [:])
        #expect(uno.picoGib == 0.585)
        // Dos: 10 y 18 dan 2 de base y 8 por cada 256K; el pico es lo que pasa de ahí.
        let dos = MemoriaBarra.modeloMemoria(
            spec: spec, memoria: memoria([["contexto": 262_144, "huella_gib": 10.0, "pico_gib": 0.5],
                                          ["contexto": 524_288, "huella_gib": 18.0, "pico_gib": 1.5]]), wiredMedido: [:])
        #expect(dos == .init(baseGib: 2, kvKibPorToken: 32, picoGib: 1.5))
    }

    @Test("Un modelo que ha soltado sus pesos dice lo que ocupará al contestar, con la misma cuenta que la app")
    func enReposo() {
        func spec(motor: String = "splash", pesos: Double? = 17, tope: Double? = 36) -> SpecBarra {
            SpecBarra(id: "m", motor: motor, motorElegido: nil, puerto: nil, servicio: nil, contexto: 32768, contextoMax: nil, vision: false,
                      pesosGib: pesos, kvKibPorToken: 32, razonamientoDefecto: nil, razonamientoForzar: false, plantillaRazonamiento: [:],
                      motores: [motor], medir: true, tokSMedido: nil, topePropioGib: tope)
        }
        func alUsar(_ spec: SpecBarra, ocupa: Double? = 0.9, trabajando: Bool = false, reservado: Double? = nil) -> Double? {
            MemoriaBarra.enReposo(spec: spec, ocupaGib: ocupa, trabajando: trabajando, reservadoGib: reservado, memoria: [:], wiredMedido: [:])?.alUsarGib
        }
        #expect(alUsar(spec(), reservado: 30) == 30)
        #expect(alUsar(spec()) == 36)
        #expect(alUsar(spec(motor: "llamacpp", tope: nil)) == 20.9, "17 de pesos, su andamiaje, el contexto y lo que crece al contestar")
        #expect(alUsar(spec(), trabajando: true) == nil)
        #expect(alUsar(spec(), ocupa: 19.1) == nil)
        #expect(alUsar(spec(), ocupa: nil) == nil)
        #expect(alUsar(spec(pesos: nil)) == nil)
    }

    @Test("El límite de memoria de cada motor se lee como lo lee el servicio",
          arguments: [(#"{"motor":"splash","max_memoria":"36G"}"#, 36.0), (#"{"motor":"splash"}"#, 40), (#"{"motor":"splash","max_memoria":"auto"}"#, nil),
                      (#"{"motor":"splash","max_memoria":"512M"}"#, 0.5), (#"{"motor":"omlx","guardia_gb":48}"#, 48),
                      (#"{"motor":"omlx","pesos_gib":10}"#, 91), (#"{"motor":"llamacpp"}"#, nil)] as [(String, Double?)])
    func topePropio(ficha: String, gib: Double?) throws {
        let spec = try #require(try JSONSerialization.jsonObject(with: Data(ficha.utf8)) as? [String: Any])
        #expect(MemoriaBarra.topePropio(spec, ramGib: 128) == gib)
    }

    @Test func sinPesosNoHayOpciones() {
        let spec = SpecBarra(
            id: "sin-pesos", motor: "omlx", motorElegido: nil, puerto: nil, servicio: nil,
            contexto: 32768, contextoMax: nil, vision: false, pesosGib: nil, kvKibPorToken: 32,
            razonamientoDefecto: nil, razonamientoForzar: false, plantillaRazonamiento: [:],
            motores: ["omlx"], medir: true, tokSMedido: nil
        )
        #expect(MemoriaBarra.opcionesContexto(
            spec: spec, perfil: perfil, presion: 1, memoria: [:], wiredMedido: [:]
        ).isEmpty)
    }

    @Test func presionCriticaReduceElTecho() throws {
        let specs = try CatalogoBarra.leer(Fixture.url("catalogo"))
        let hy4 = try #require(specs.first { $0.id == "hy4-flash" })
        let wired = JSONBarra.leer(Fixture.url("wired-medido")) as? [String: Any] ?? [:]
        let opciones = MemoriaBarra.opcionesContexto(
            spec: hy4, perfil: perfil, presion: 4, memoria: [:], wiredMedido: wired
        )
        // 104 - 3,2 - 20 = 80,8 GiB disponibles: ni 128K cabe.
        #expect(opciones.isEmpty)
    }

    @Test("La barra da lo mismo que `memoria.presupuesto_gib` en cada Mac y con cada perfil")
    func paraModelosComoElServicio() throws {
        // Las cifras de `test_presupuesto_modelos.py`: RAM, tope de la gráfica, sistema en reposo y lo que queda para modelos.
        for (ram, grafica, reposo, esperado) in [(16.0, 11.8, 3.0, 6.8), (64, 53.8, 3.2, 40.8), (128, 107.5, 3.2, 92.8), (128, 60, 3.2, 52)] {
            let archivo = FileManager.default.temporaryDirectory.appendingPathComponent("hardware-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: archivo) }
            try JSONSerialization.data(withJSONObject: [
                "version": 2, "ram_gib": ram, "tope_gpu_gib": grafica, "wired_reposo_gib": reposo, "techo_wired_gib": 1,
            ]).write(to: archivo)
            let hardware = PerfilHardwareBarra.leer(archivo, ramActual: ram)
            #expect(abs(hardware.paraModelosGib(perfil: nil) - esperado) < 0.05)
            if ram == 128, grafica > 100 {
                #expect(abs(hardware.paraModelosGib(perfil: "economico") - 84.8) < 0.05)
                #expect(abs(hardware.paraModelosGib(perfil: "maximo") - 96.8) < 0.05)
                let conLimite = PerfilHardwareBarra.leer(archivo, ramActual: ram, limiteGraficaGib: 60)
                #expect(abs(conLimite.paraModelosGib(perfil: nil) - 52) < 0.05)
            }
        }
    }
}
