import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

/// Los motores de `motores-descubrir` llegan a la barra de extremo a extremo, se anuncian una sola
/// vez, se consultan con su cadencia y no provocan ninguna acción.
private let novedadAvisable = #"{"nombre":"Motor Nuevo","repo":"Org/Nuevo","categoria":"motor_texto","ya_gestionado":false}"#
private let novedadGestionada = #"{"nombre":"llama.cpp","repo":"ggml-org/llama.cpp","categoria":"motor_texto","ya_gestionado":true}"#
private let novedadCliente = #"{"nombre":"Cliente X","repo":"org/cliente","categoria":"cliente","ya_gestionado":false}"#

private func respuestaB17(_ novedades: [String], error: String = "null") -> String {
    #"{"error":\#(error),"novedades":[\#(novedades.joined(separator: ","))]}"#
}

/// Reloj controlable para la caché de la fuente.
private final class RelojNovedades: @unchecked Sendable {
    var momento: Date
    init(_ momento: Date) { self.momento = momento }
}

/// Binario falso de `modelos-control`: anota su argv en cada llamada y devuelve `salida.json`.
private struct BinarioDescubrimiento {
    let url: URL
    let carpeta: URL
    private let argv: URL
    private let salida: URL

    init(respuesta: String) throws {
        carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("novedades-b17-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        argv = carpeta.appendingPathComponent("argv.txt")
        salida = carpeta.appendingPathComponent("salida.json")
        url = carpeta.appendingPathComponent("modelos-control")
        try respuesta.write(to: salida, atomically: true, encoding: .utf8)
        let codigo = """
        #!/bin/sh
        echo "$@" >> "\(argv.path)"
        cat "\(salida.path)"
        """
        try codigo.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func responder(_ respuesta: String) throws {
        try respuesta.write(to: salida, atomically: true, encoding: .utf8)
    }

    /// Cada línea es el argv de una llamada, sin el nombre del binario. Se omite la retirada de avisos
    /// resueltos, que la barra lanza por su cuenta cuando hay avisos y no tiene que ver con los
    /// motores nuevos.
    func llamadas() -> [String] {
        (try? String(contentsOf: argv, encoding: .utf8))?.split(separator: "\n").map(String.init)
            .filter { $0 != "avisos depurar --json" } ?? []
    }

    func limpiar() { try? FileManager.default.removeItem(at: carpeta) }
}

@MainActor
private final class SistemaFake: SistemaBarra {
    private(set) var acciones = 0
    func abrirBrida() throws { acciones += 1 }
    let trabajaEnBrida = false
    func trabajarEnBrida(modelo: String) async throws {}
    let ompInstalado = true
    func abrirOMP(modelo: String, preparado: RespuestaInstalarPieza) async throws -> AperturaPrograma.Sitio { acciones += 1; return .tern }
    func abrirURL(_ url: URL) throws { acciones += 1 }
    func cerrarPanel() { acciones += 1 }
}

@Suite("Motores de `motores-descubrir` en la barra", .estadoDePruebaPropio)
struct NovedadesMotoresBarraTests {
    private func json(_ texto: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(texto.utf8)) as? [String: Any]) ?? [:]
    }

    @Test("Solo motores; los ya gestionados no son avisables; los duplicados se colapsan")
    func filtraMotoresYDuplicados() throws {
        let candidatos = try #require(NovedadesMotoresBarra.candidatos(json: json(
            respuestaB17([novedadAvisable, novedadGestionada, novedadCliente, novedadAvisable]))))
        #expect(candidatos.count == 2)
        #expect(candidatos.map(\.avisable) == [true, false])
        #expect(candidatos[0].id == "motor_texto|repo:org/nuevo")
    }

    @Test("Una respuesta con error no produce candidatos")
    func errorNoProduceCandidatos() {
        let error = #"{"codigo":"fuentes","mensaje":"ninguna fuente respondió"}"#
        #expect(NovedadesMotoresBarra.candidatos(json: json(respuestaB17([novedadAvisable], error: error))) == nil)
    }

    @Test("La primera lectura fija la línea base y no anuncia nada")
    func primeraLecturaCallada() {
        var observador = ObservadorNovedades()
        #expect(observador.observar([CandidatoNovedad(id: "a", avisable: true)]).isEmpty)
    }

    @Test("Un motor avisable nuevo se anuncia una sola vez; uno ya gestionado no se anuncia")
    func anunciaNuevosAvisablesUnaVez() {
        var observador = ObservadorNovedades()
        _ = observador.observar([CandidatoNovedad(id: "a", avisable: true)])
        let nuevos = observador.observar([
            CandidatoNovedad(id: "a", avisable: true),
            CandidatoNovedad(id: "b", avisable: true),
            CandidatoNovedad(id: "b", avisable: true),
            CandidatoNovedad(id: "c", avisable: false),
        ])
        #expect(nuevos == ["b"])
        #expect(observador.observar([CandidatoNovedad(id: "b", avisable: true)]).isEmpty)
    }

    @Test("Un motor que desaparece y reaparece (A → vacío → A) no se anuncia dos veces")
    func noRepiteAlReaparecer() {
        var observador = ObservadorNovedades()
        _ = observador.observar([])
        #expect(observador.observar([CandidatoNovedad(id: "A", avisable: true)]) == ["A"])
        #expect(observador.observar([]).isEmpty)
        #expect(observador.observar([CandidatoNovedad(id: "A", avisable: true)]).isEmpty)
    }

    @Test("La fuente llama a `motores-descubrir` solo con su argv cerrado, sin --refrescar, y cachea dentro del intervalo")
    func fuenteCacheaYNoRefresca() async throws {
        let falso = try BinarioDescubrimiento(respuesta: respuestaB17([novedadAvisable]))
        defer { falso.limpiar() }
        let reloj = RelojNovedades(Date(timeIntervalSince1970: 1_000_000))
        let fuente = FuenteNovedadesBarra(ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]),
                                          intervalo: 3600, ahora: { reloj.momento })

        #expect(await fuente.ultimoConocido() == nil)
        await fuente.actualizarSiVence()
        #expect(await fuente.ultimoConocido()?.map(\.id) == ["motor_texto|repo:org/nuevo"])
        reloj.momento.addTimeInterval(3000)
        await fuente.actualizarSiVence()
        #expect(falso.llamadas() == ["motores-descubrir --json"])

        reloj.momento.addTimeInterval(601)
        await fuente.actualizarSiVence()
        #expect(falso.llamadas() == ["motores-descubrir --json", "motores-descubrir --json"])
        #expect(!falso.llamadas().contains { $0.contains("--refrescar") })
    }

    @Test("Si `motores-descubrir` falla se conserva la última lectura válida")
    func fuenteConservaUltimoSiFalla() async throws {
        let falso = try BinarioDescubrimiento(respuesta: respuestaB17([novedadAvisable]))
        defer { falso.limpiar() }
        let reloj = RelojNovedades(Date(timeIntervalSince1970: 1_000_000))
        let fuente = FuenteNovedadesBarra(ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]),
                                          intervalo: 3600, ahora: { reloj.momento })
        await fuente.actualizarSiVence()
        try falso.responder("no es json")
        reloj.momento.addTimeInterval(3601)
        await fuente.actualizarSiVence()
        #expect(await fuente.ultimoConocido()?.count == 1)
    }

    @MainActor
    @Test("De extremo a extremo: `motores-descubrir` → fuente → lector → instantánea → aviso en la barra, sin acciones")
    func extremoAExtremo() async throws {
        let falso = try BinarioDescubrimiento(respuesta: respuestaB17([novedadAvisable, novedadGestionada]))
        defer { falso.limpiar() }
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let reloj = RelojNovedades(Date(timeIntervalSince1970: 1_000_000))
        let novedades = FuenteNovedadesBarra(ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]),
                                             intervalo: 3600, ahora: { reloj.momento })
        let lector = LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake(),
                                 novedades: novedades)
        let sistema = SistemaFake()
        let vm = BarraVM(lector: lector, ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]), sistema: sistema)

        // Primera pasada: `motores-descubrir` todavía no ha respondido; la barra
        // sigue sin anunciar.
        await novedades.actualizarSiVence()
        await vm.refrescar()
        #expect(vm.mensaje == nil)

        // `motores-descubrir` publica un motor nuevo y la caché de la fuente caduca: se
        // anuncia una vez.
        try falso.responder(respuestaB17([novedadAvisable, novedadGestionada,
                                          #"{"nombre":"Otro Motor","repo":"org/otro","categoria":"motor_audio","ya_gestionado":false}"#]))
        reloj.momento.addTimeInterval(3601)
        await novedades.actualizarSiVence()
        await vm.refrescar()
        #expect(vm.mensaje?.texto == "Hay un motor nuevo disponible. Revísalo en Brida: nada se instala solo.")

        // Repetir la pasada no vuelve a anunciar el mismo motor.
        vm.cerrarMensaje()
        await vm.refrescar()
        #expect(vm.mensaje == nil)

        // Solo se llamó a `motores-descubrir` con el argv de lectura y la barra no ejecutó
        // ninguna acción.
        #expect(falso.llamadas().allSatisfy { $0 == "motores-descubrir --json" })
        #expect(sistema.acciones == 0)
    }
}

@Suite("Cuándo aparece el aviso (reloj y estado inyectados)", .estadoDePruebaPropio)
struct CuandoApareceAvisoTests {
    @MainActor
    @Test("La primera lectura fija la línea base; el motor nuevo se anuncia en la consulta de 3600 s, no antes")
    func apareceEnLaConsultaDeTresMilSeiscientos() async throws {
        let falso = try BinarioDescubrimiento(respuesta: respuestaB17([novedadAvisable]))
        defer { falso.limpiar() }
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let reloj = RelojNovedades(Date(timeIntervalSince1970: 1_000_000))
        let novedades = FuenteNovedadesBarra(ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]),
                                             intervalo: 3600, ahora: { reloj.momento })
        let lector = LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake(),
                                 novedades: novedades)
        let vm = BarraVM(lector: lector, ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]),
                         sistema: SistemaFake())

        // t0: primera consulta. Línea base: el motor ya presente no se anuncia.
        await novedades.actualizarSiVence()
        await vm.refrescar()
        #expect(vm.mensaje == nil)

        // t0 + 3599 s: la caché de la fuente sigue vigente; `motores-descubrir` no se
        // vuelve a llamar.
        try falso.responder(respuestaB17([novedadAvisable, #"{"nombre":"Motor Nuevo 2","repo":"org/nuevo2","categoria":"motor_video","ya_gestionado":false}"#]))
        reloj.momento.addTimeInterval(3599)
        await novedades.actualizarSiVence()
        await vm.refrescar()
        #expect(vm.mensaje == nil)
        #expect(falso.llamadas().count == 1)

        // t0 + 3600 s: vence la caché; la consulta trae el motor nuevo y la barra lo anuncia.
        reloj.momento.addTimeInterval(1)
        await novedades.actualizarSiVence()
        await vm.refrescar()
        #expect(falso.llamadas().count == 2)
        #expect(vm.mensaje?.texto == "Hay un motor nuevo disponible. Revísalo en Brida: nada se instala solo.")
    }

    @MainActor
    @Test("Modo de depuración: sin consultar `motores-descubrir` aparece el aviso en la segunda lectura, una sola vez")
    func modoDeDepuracionForzaElAviso() async throws {
        let falso = try BinarioDescubrimiento(respuesta: respuestaB17([]))
        defer { falso.limpiar() }
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let novedades = FuenteNovedadesBarra(ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]),
                                             depuracion: true)
        let lector = LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake(),
                                 novedades: novedades)
        let vm = BarraVM(lector: lector, ejecutor: EjecutorBarra(binario: falso.url, entorno: [:]),
                         sistema: SistemaFake())

        await novedades.actualizarSiVence()
        await vm.refrescar()
        #expect(vm.mensaje == nil)

        await novedades.actualizarSiVence()
        await vm.refrescar()
        #expect(vm.mensaje?.texto == "Hay un motor nuevo disponible. Revísalo en Brida: nada se instala solo.")

        vm.cerrarMensaje()
        await vm.refrescar()
        #expect(vm.mensaje == nil)
        #expect(falso.llamadas().isEmpty)
    }
}
