import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

/// Los paneles de «+» y del engranaje dicen lo mismo que la app y con sus palabras.
@Suite("Motores y recomendados en la barra", .estadoDePruebaPropio)
@MainActor
struct MotoresYRecomendadosBarraTests {
    /// Lo que solo entiende quien hace Brida.
    static let interno = /#\d{2,}|127\.0\.0\.1|localhost|:\d{4}\b|\d{4}-\d{2}-\d{2}|[tT]\d{2}:\d{2}Z|wired|≤|bloquead|pendiente de|notarizad|firmado|daemon|fixture|humo|commit|tok\/s|release|watchdog|IOGPU|\/Users|\/Volumes/

    private func panel(_ servicio: ServicioDePrueba, prueba: RutasDePrueba,
                       copiar: @escaping @MainActor (String) -> Bool = { _ in true }) -> BarraVM {
        BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()), ejecutor: servicio,
                sistema: SistemaBarraFalso(), preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil },
                leerProgramas: { _ in [] }, copiar: copiar)
    }

    private func hasta(_ condicion: () -> Bool) async {
        for _ in 0..<400 where !condicion() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("Cada motor: su nombre, la versión en uso y una frase; nada de registro", arguments: ["es", "en", "zh-Hans"])
    func frasesDeLosMotores(codigo: String) async throws {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let vm = panel(ServicioDePrueba(), prueba: prueba)
        vm.alAbrirPanel()
        await vm.refrescar()
        let motores = try #require(vm.instantanea?.motores).instalados
        let splash = try #require(motores.first { $0.id == "splash" })
        #expect(splash.version == "1.9.1", "la que se usa, no la que está bajada")
        #expect(splash.nombre == "Splash" && !splash.hayActualizacion)
        for motor in motores {
            let texto = [motor.nombre, motor.frase()].joined(separator: " ")
            #expect(texto.firstMatch(of: Self.interno) == nil, "\(texto)")
            #expect(!motor.frase().isEmpty && motor.frase().count < 120)
        }
        #expect(!motores.contains { ["mtplx", "megakernel", "strata"].contains($0.id) }, "no están puestos: no se enseñan")
        #expect(motores.map(\.id).prefix(2) == ["mlx-vlm", "qwegn"], "primero lo que pide atención")
        #expect(motores.first { $0.id == "qwegn" }?.frase().contains("0.57.0") == true)
    }

    @Test("Solo cuenta como novedad lo que el servicio da por actualizable")
    func recuentoDeNovedades() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        try Data("[]".utf8).write(to: prueba.rutas.estado("detectados.json"))
        let vm = panel(ServicioDePrueba(), prueba: prueba)
        vm.alAbrirPanel()
        await vm.refrescar()
        #expect(vm.vistazo?.plegadas["novedades"] == "1 motor con versión nueva")
        #expect(vm.vistazo?.plegadas["mas"] == "1 motor con versión nueva")
    }

    @Test("Con el panel cerrado no se pregunta nada; abierto, solo si algo ha cambiado o en otro idioma")
    func preguntaLoJusto() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let servicio = ServicioDePrueba()
        let vm = panel(servicio, prueba: prueba)
        await vm.refrescar()
        #expect(await servicio.vecesMotores == 0)
        #expect(vm.instantanea?.motores == .leyendo)
        #expect(vm.vistazo?.plegadas["novedades"]?.contains("Todo al día") == false, "sin haberlo leído no se afirma")
        vm.alAbrirPanel()
        await hasta { vm.instantanea?.motores != .leyendo }
        await vm.refrescar()
        await vm.refrescar()
        #expect(await servicio.vecesMotores == 1)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)],
                                              ofItemAtPath: prueba.rutas.estado("versiones.json").path)
        await vm.refrescar()
        #expect(await servicio.vecesMotores == 2)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "en"), activar: true)
        defer { idioma.seleccion = .sistema }
        await vm.refrescar()
        #expect(await servicio.vecesMotores == 3, "la frase la escribe el servicio en el idioma de la persona")
    }

    @Test("Si el servicio no contesta se dice, y no se enseña lo de antes ni «todo al día»")
    func servicioCallado() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        try Data("[]".utf8).write(to: prueba.rutas.estado("detectados.json"))
        let servicio = ServicioDePrueba()
        await servicio.fallar(true)
        let vm = panel(servicio, prueba: prueba)
        vm.alAbrirPanel()
        await vm.refrescar()
        #expect(vm.instantanea?.motores == .fallo)
        #expect(vm.vistazo?.plegadas["novedades"] == "sin datos")
        #expect(!vm.puedeCopiarDiagnostico)
        await servicio.fallar(false)
        await vm.refrescar()
        #expect(vm.instantanea?.motores.instalados.isEmpty == false, "se vuelve a intentar solo")
    }

    @Test("Un motor que no está puesto no se puede elegir para un modelo, y se dice con palabras")
    func motorQueNoSePuedeElegir() {
        let motores = LecturaMotoresBarra.lista([
            ResumenMotor(motorDePrueba("splash", version: "1.9.1", disponible: "1.9.2", situacion: "instalado", estado: "bloqueado: #735")),
            ResumenMotor(motorDePrueba("mtplx", version: nil, situacion: "no_instalado")),
            ResumenMotor(motorDePrueba("omlx", version: "0.8.9", situacion: "problema")),
        ])
        #expect(motores.motivoParaNoElegir("splash") == nil, "funciona: lo que está frenado es la siguiente")
        #expect(motores.motivoParaNoElegir("mtplx") == "No instalado")
        #expect(motores.motivoParaNoElegir("omlx") == "Con problema")
        #expect(LecturaMotoresBarra.leyendo.motivoParaNoElegir("mtplx") == nil)
    }

    @Test("Lo técnico va al diagnóstico, sin la carpeta de nadie ni claves")
    func diagnostico() async throws {
        let texto = DiagnosticoMotoresBarra.texto([
            motorDePrueba("splash", version: "1.9.1", disponible: "1.9.2", situacion: "instalado",
                          estado: "bloqueado: #735 en /Users/alguien/AI con hf_abcdefghijklmnopqrstuvwx"),
            motorDePrueba("strata", version: nil, situacion: "no_instalado"),
        ])
        #expect(texto.contains("splash | 1.9.1 | nueva=1.9.2 | instalado | bloqueado: #735"))
        #expect(!texto.contains("alguien") && !texto.contains("hf_abc") && !texto.contains("strata"))

        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        var copiado: [String] = []
        let vm = panel(ServicioDePrueba(), prueba: prueba) { copiado.append($0); return true }
        vm.copiarDiagnostico()
        #expect(copiado.isEmpty, "sin haber leído nada no hay qué copiar")
        vm.alAbrirPanel()
        await vm.refrescar()
        vm.copiarDiagnostico()
        #expect(copiado.count == 1 && copiado[0].contains("#735"))
        #expect(vm.mensaje?.tono == .informacion)
    }

    // MARK: Recomendados

    private func recomendados(_ prueba: RutasDePrueba, medidas: RespuestaMedidas? = nil) async -> [CandidatoBarra] {
        let lector = LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake())
        guard case let .lista(candidatos, _) = await lector.recomendaciones(medidas: medidas, memoria: [:]) else { return [] }
        return candidatos
    }

    @Test("Se recomienda lo mismo que en la app y en su orden, sin lo instalado ni lo oculto")
    func mismaListaQueLaApp() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: Fixture.datos("recomendaciones"))
        try Data(#"{"repos_hf": ["otro/Bonsai-27B-GGUF"], "origenes": {"otro/x": "nvidia/Nemotron-Labs-Cascade-3-30B-A3B"}}"#.utf8)
            .write(to: prueba.rutas.estado("indice-instalados.json"))
        let datos = try #require(prueba.rutas.datosDeBrida)
        #expect(datos.path.hasPrefix(prueba.home.path), "un HOME de pruebas no mira los datos de la persona")
        var locales = DatosLocalesRecomendados()
        locales.ocultar(repo: "ornith-ai/Ornith-1.5-35B-A3B-MLX", motivo: "no")
        try ArchivoLocalRecomendados(directorio: datos).guardar(locales)

        let candidatos = await recomendados(prueba)
        let nombres = try CatalogoBarra.leer(prueba.rutas.catalogo).map(\.nombreCompleto)
        let contexto = ContextoRecomendados(instalados: Set(nombres + ["otro/Bonsai-27B-GGUF", "nvidia/Nemotron-Labs-Cascade-3-30B-A3B"]))
        let enLaApp = RazonYOrdenRecomendados.ordenar(
            RazonYOrdenRecomendados.visibles(cache.candidatos.filter { $0.repo.contains("/") }, contexto: contexto, ocultos: locales.clavesOcultas),
            por: .conveniencia, contexto: contexto)
        #expect(candidatos.map(\.repo) == enLaApp.prefix(6).map(\.repo))
        #expect(!candidatos.isEmpty)
        #expect(!candidatos.contains { $0.repo.contains("Ornith") || $0.repo.contains("Nemotron") || $0.repo == "prism-ml/Bonsai-27B-mlx-1bit" })
        #expect(!candidatos.contains { $0.repo == "repo-invalido" })
    }

    @Test("Una línea: lo que ocupa, que cabe y lo deprisa que contesta", arguments: ["es", "en", "zh-Hans"])
    func lineaDelCandidato(codigo: String) async throws {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        try Data("{}".utf8).write(to: prueba.rutas.catalogo)
        let vacias = try await ServicioDePrueba().medidas()
        let primero = try #require(await recomendados(prueba, medidas: vacias).first)
        #expect(primero.nombre == "Inkling 2 Mini")
        let esperada = ["es": "18,1 GB · Cabe · Rápido", "en": "18.1 GB · Fits · Fast", "zh-Hans": "18.1 GB · 放得下 · 快"]
        #expect(primero.linea == esperada[codigo])
        for candidato in await recomendados(prueba, medidas: vacias) {
            #expect(candidato.linea.firstMatch(of: Self.interno) == nil, "\(candidato.linea)")
        }
        // Sin saber lo que da cada motor aquí, no se promete un ritmo.
        #expect(await recomendados(prueba).first?.linea.components(separatedBy: " · ").count == 2)
    }

    @Test("El ritmo no promete más de lo que su motor ha dado en este Mac")
    func ritmoMedido() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let modelo = try #require(try CatalogoBarra.leer(prueba.rutas.catalogo).first)
        let lector = LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake())
        let medidas = try await ServicioDePrueba(dado: [modelo.id: ["mlx-serve": 6]]).medidas()
        guard case let .lista(candidatos, _) = await lector.recomendaciones(medidas: medidas, memoria: [modelo.id: 80]) else {
            Issue.record("se esperaba la lista")
            return
        }
        #expect(candidatos.first?.ritmo == .lento)
    }

    @Test("Sin calcular, con el archivo roto o con todo ya en el Mac se dice cada cosa")
    func estadosSinLista() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let lector = LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake())
        let archivo = prueba.rutas.estado("recomendaciones.json")
        try Data("{".utf8).write(to: archivo)
        #expect(await lector.recomendaciones(medidas: nil, memoria: [:]) == .fallo)
        try FileManager.default.removeItem(at: archivo)
        #expect(await lector.recomendaciones(medidas: nil, memoria: [:]) == .sinCalcular)
    }

    @Test("Las recomendaciones se leen al entrar en su pantalla")
    func seLeenAlEntrar() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let vm = panel(ServicioDePrueba(), prueba: prueba)
        vm.alAbrirPanel()
        await vm.refrescar()
        #expect(vm.recomendaciones == .leyendo)
        vm.irA(.anadir)
        await hasta { vm.recomendaciones != .leyendo }
        guard case let .lista(candidatos, fecha) = vm.recomendaciones else {
            Issue.record("se esperaba la lista")
            return
        }
        #expect(!candidatos.isEmpty && FormatoNumeros.fecha(texto: fecha).firstMatch(of: Self.interno) == nil)
    }

    @Test("La barra no habla de servidores, procesos ni huellas: eso no lo tiene que saber nadie", arguments: ["es", "en"])
    func sinPalabrasInternas(codigo: String) throws {
        let catalogo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelosCore/Resources/IdiomasZona02e.xcstrings")
        let raiz = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: catalogo)) as? [String: Any])
        let textos = try #require(raiz["strings"] as? [String: [String: Any]])
        let internas = /\b(huella|servidor|servicio local|proceso|petici|en vuelo|techo|wired|vigilante|backend|harness|watchdog|dar? de alta|footprint|server|process|in flight|local service|safe limit)/
            .ignoresCase()
        var mirados = 0
        for (clave, ficha) in textos where clave.hasPrefix("barra.") || clave.hasPrefix("motores.situacion") {
            let idiomas = try #require(ficha["localizations"] as? [String: [String: Any]])
            guard let texto = (idiomas[codigo]?["stringUnit"] as? [String: Any])?["value"] as? String else { continue }
            mirados += 1
            #expect(texto.firstMatch(of: internas) == nil, "\(clave): \(texto)")
        }
        #expect(mirados > 250)
    }
}
