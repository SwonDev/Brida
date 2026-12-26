//
//  RecomendadosTests.swift — caché y refresco `trabajo` con dobles
//
//  Ninguna prueba toca red ni `modelos-control`: las respuestas salen de
//  fixtures y el ejecutor es un doble que registra órdenes y stdin.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Recomendados y su refresco `trabajo`", .serialized, .estadoDePruebaPropio)
@MainActor
struct RecomendadosTests {
    private func almacen(
        cache: CacheRecomendaciones? = nil,
        fallo: ErrorLocal? = nil,
        ahora: Date? = nil,
        senales: (any LectorSenalesRecomendaciones)? = nil,
        registro: RegistroRecomendados = RegistroRecomendados(),
        respuesta: @escaping @Sendable (OrdenBackend) throws -> RespuestaRunner = { orden in
            RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data())
        }
    ) -> AlmacenRecomendados {
        let valor = cache ?? (try? RecomendadosDoble.cache())
        let fecha = valor?.fechaParsed ?? Date()
        return AlmacenRecomendados(
            lector: LectorRecomendadosDoble(valor: valor, fallo: fallo),
            lectorSenales: senales,
            ejecutor: EjecutorRecomendados(registro: registro, respuesta: respuesta),
            ahora: { ahora ?? fecha.addingTimeInterval(60) }
        )
    }

    @Test("La caché real decodifica candidatos, descartes y procedencia")
    func cacheReal() async throws {
        let almacen = almacen()
        await almacen.cargarCache()
        #expect(almacen.cache.fase == .listo)
        #expect(almacen.cache.valor?.candidatos.count == 3)
        #expect(almacen.cache.valor?.descartes.count == 1)
        #expect(almacen.cache.marca?.fuente == "caché de recomendaciones")
        #expect(almacen.cache.marca?.tipo == .archivoGuardado)
        #expect(almacen.cache.valor?.fechaParsed != nil)
    }

    @Test("Sin candidatos el estado es vacío; con fallo local, error con causa")
    func estadosCache() async throws {
        var objeto = try Fixture.objeto("recomendaciones_exito")
        objeto["candidatos"] = [] as [Any]
        objeto["evaluados"] = 0
        let vacio = try JSONDecoder().decode(
            CacheRecomendaciones.self, from: Fixture.datos(objeto)
        )
        let a = almacen(cache: vacio)
        await a.cargarCache()
        #expect(a.cache.fase == .vacio)

        let b = almacen(fallo: .archivoNoLegible("recomendaciones.json"))
        await b.cargarCache()
        #expect(b.cache.fase == .error("No se pudieron leer las recomendaciones guardadas."))
    }

    @Test("El descubrimiento se lee aunque no haya caché de candidatos")
    func descubrimientoSinCacheLocal() async throws {
        var objeto = try Fixture.objeto("recomendaciones_exito")
        objeto["catalogo_motores"] = [[
            "id": "diffusionkit", "tipo": "motor", "nombre": "DiffusionKit",
            "repo": "argmaxinc/DiffusionKit", "enlace": "https://github.com/argmaxinc/DiffusionKit",
            "madurez": "Archivado", "licencia": "MIT", "modalidades": ["imagen"],
            "requisitos": "Archivado", "adaptador": false, "archivado": true,
            "alerta_archivado": true,
        ]]
        objeto["radar_loras"] = [
            "estado": "ok", "bases_instaladas": ["SDXL 1.0"],
            "items": [["id": "1234", "nombre": "LoRA de prueba",
                       "base_models": ["SDXL 1.0"], "modalidad": "imagen"]],
        ]
        let descubrimiento = try JSONDecoder().decode(
            CacheRecomendaciones.self, from: Fixture.datos(objeto)
        )
        let a = almacen(
            fallo: .ausente("recomendaciones.json"),
            senales: SenalesRecomendadosDoble(valor: descubrimiento)
        )

        await a.cargarCache()

        #expect(a.cache.fase == .vacio)
        #expect(a.cache.valor == nil)
        #expect(a.catalogoMotores.map(\.id) == ["diffusionkit"])
        #expect(a.radarLoras?.basesInstaladas == ["SDXL 1.0"])
        #expect(a.radarLoras?.items.first?.nombre == "LoRA de prueba")
    }

    @Test("La lista que renueva el servicio aparece sola, sin vaciar la que se está leyendo")
    func listaRenovadaPorElServicio() async throws {
        let estado = FileManager.default.temporaryDirectory
            .appendingPathComponent("recomendados-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: estado, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: estado) }
        let lista = estado.appendingPathComponent("recomendaciones.json")
        let a = AlmacenRecomendados(lector: LectorRecomendacionesEnAlmacen(directorio: estado), lectorSenales: nil)
        await a.cargarCache()
        #expect(a.cache.fase == .vacio)

        let seguimiento = Task { await a.seguirCache(estado: estado) }
        defer { seguimiento.cancel() }
        try await Task.sleep(for: .milliseconds(200))
        try Fixture.datos("recomendaciones_exito").write(to: lista, options: .atomic)
        try await esperar { a.cache.valor?.candidatos.count == 3 }

        var objeto = try Fixture.objeto("recomendaciones_exito")
        objeto["candidatos"] = Array(try #require(objeto["candidatos"] as? [Any]).prefix(1))
        try Fixture.datos(objeto).write(to: lista, options: .atomic)
        try await esperar {
            #expect(a.cache.fase != .cargando)
            return a.cache.valor?.candidatos.count == 1
        }
    }

    private func esperar(_ condicion: () -> Bool) async throws {
        _ = await esperarConPlazo(cada: .milliseconds(100)) { condicion() }
        #expect(condicion())
    }

    @Test("«Actualizar» no pregunta nada")
    func actualizarNoPregunta() throws {
        let vista = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/GestorModelos/VistaRecomendados.swift")
        #expect(try !String(contentsOf: vista, encoding: .utf8).contains(".dialogoBrida("))
    }

    @Test("El lector de una ranura usa solo su caché propia")
    func cacheAisladaDeRanura() async throws {
        let raiz = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BRIDA_TMP"]
            ?? FileManager.default.temporaryDirectory.path)
            .appendingPathComponent("r407-recomendados-\(UUID().uuidString)", isDirectory: true)
        let directorio = raiz.appendingPathComponent(".local/state/modelos-motores", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        try Fixture.datos("recomendaciones_exito").write(
            to: directorio.appendingPathComponent("recomendaciones.json"), options: .atomic
        )

        let cache = try LectorRecomendacionesEnAlmacen(directorio: directorio).caché()

        #expect(cache.candidatos.count == 3)
    }

    @Test("El plan de `planificar` desde una entrada de X usa el destino tipado y no descarga nada")
    func planB2DesdeXSinRed() async throws {
        let destino = try JSONDecoder().decode(DestinoNovedadX.self, from: Data("""
        {"proveedor": "hf", "identificador": "org/modelo", "version": null, "url": "https://huggingface.co/org/modelo"}
        """.utf8))
        let entrada = try #require(destino.entradaPlan)
        #expect(entrada == .hf(repo: "org/modelo", revision: nil, archivo: nil))
        let destinoGitHub = try JSONDecoder().decode(DestinoNovedadX.self, from: Data("""
        {"proveedor": "github", "identificador": "org/motor", "version": null, "url": "https://github.com/org/motor"}
        """.utf8))
        #expect(destinoGitHub.entradaPlan == nil)
        let registro = RegistroRecomendados()
        let datosPlan = try Fixture.datos("plan_exito")
        let a = almacen(registro: registro) { orden in
            RecomendadosDoble.respuesta(orden: orden, datos: datosPlan)
        }
        await a.abrirPlan(entrada, titulo: "modelo", modalidadClave: nil)
        #expect(a.planEstado == .listo)
        #expect(registro.snapshot().ordenes.count == 1)
        guard case .planificar = registro.snapshot().ordenes.first else {
            Issue.record("Se esperaba solo la orden planificar")
            return
        }
    }

    @Test("El catálogo de motores no se borra si X falla o no lo trae; un catálogo nuevo lo sustituye")
    func catalogoNoSeBorraPorX() throws {
        let motor = try fichaCatalogo(id: "diffusionkit", nombre: "DiffusionKit")
        let nuevo = try fichaCatalogo(id: "omlx", nombre: "oMLX")
        let a = almacen()
        a.catalogoMotores = [motor]
        a.catalogoVersion = 1

        a.fusionarCatalogo(version: nil, fichas: nil)
        #expect(a.catalogoMotores == [motor])
        #expect(a.catalogoVersion == 1)

        a.fusionarCatalogo(version: 2, fichas: [nuevo])
        #expect(a.catalogoMotores == [nuevo])
        #expect(a.catalogoVersion == 2)
    }

    @Test("Un fallo al leer señales deja causa visible y conserva el catálogo")
    func falloSenalesConCausa() async throws {
        struct LectorRoto: LectorSenalesRecomendaciones {
            func leer() async throws -> CacheRecomendaciones { throw ErrorLocal.archivoNoLegible("senales") }
        }
        let a = almacen(senales: LectorRoto())
        a.catalogoMotores = [try fichaCatalogo(id: "omlx", nombre: "oMLX")]
        await a.cargarSenales()
        #expect(a.errorSenales != nil)
        #expect(a.senalesDisponibles == false)
        #expect(a.catalogoMotores.count == 1)
    }

    private func fichaCatalogo(id: String, nombre: String) throws -> FichaCatalogoMotor {
        try JSONDecoder().decode(FichaCatalogoMotor.self, from: Fixture.datos([
            "id": id, "tipo": "motor", "nombre": nombre, "repo": "org/\(id)",
            "enlace": "https://github.com/org/\(id)", "madurez": "Activo", "licencia": "MIT",
            "modalidades": ["texto"], "requisitos": "", "archivado": false, "alerta_archivado": false,
        ]))
    }

    @Test("Caché obsoleta conserva los datos y avisa")
    func obsoleto() async throws {
        let fecha = try #require(try RecomendadosDoble.cache().fechaParsed)
        let a = almacen(ahora: fecha.addingTimeInterval(16 * 60))
        await a.cargarCache()
        #expect(a.cache.fase == .obsoleto)
        #expect(a.cache.valor?.candidatos.count == 3)
    }

    @Test("Refresco `trabajo`: stdin correcto, job, progreso y coste de red visibles")
    func refrescoB10() async throws {
        let registro = RegistroRecomendados()
        let datos = try RecomendadosDoble.trabajo(estado: "aceptado")
        let a = almacen(registro: registro) { orden in
            RecomendadosDoble.respuesta(orden: orden, datos: datos)
        }
        await a.iniciarRefresco()
        a.detenerObservador()

        #expect(a.trabajo?.jobId == "ref-7c1e")
        #expect(a.trabajo?.estado == "aceptado")
        #expect(a.trabajo?.red?.peticionesEstimadas == 55)
        #expect(a.trabajo?.red?.costeConocido?.contains("sin coste de API") == true)
        #expect(a.trabajo?.progreso?.unidad == "peticiones")
        #expect(a.errorRefresco == nil)
        #expect(registro.snapshot().ordenes == [.trabajoIniciar])

        let stdin = try #require(registro.snapshot().stdin.first)
        let objeto = try #require(try JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(objeto["tipo"] as? String == "refrescar_recomendaciones")
    }

    @Test("Estado y cancelación del trabajo usan las órdenes `trabajo` correctas")
    func estadoYCancelacion() async throws {
        let datosInicio = try RecomendadosDoble.trabajo(estado: "aceptado")
        let datosEstado = try RecomendadosDoble.trabajo(estado: "ejecutando")
        let datosCancelado = try RecomendadosDoble.trabajo(estado: "cancelado")
        let registro = RegistroRecomendados()
        let a = almacen(registro: registro) { orden in
            switch orden {
            case .trabajoIniciar:
                return RecomendadosDoble.respuesta(orden: orden, datos: datosInicio)
            case .trabajoEstado:
                return RecomendadosDoble.respuesta(orden: orden, datos: datosEstado)
            case .trabajoCancelar:
                return RecomendadosDoble.respuesta(orden: orden, datos: datosCancelado)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        await a.iniciarRefresco()
        await a.consultarTrabajo()
        #expect(a.trabajo?.estado == "ejecutando")
        await a.cancelarTrabajo()
        #expect(a.trabajo?.estado == "cancelado")
        a.detenerObservador()
        #expect(registro.snapshot().ordenes == [
            .trabajoIniciar, .trabajoEstado("ref-7c1e"), .trabajoCancelar("ref-7c1e")
        ])
    }

    @Test("Planificar descarga abre el plan sin ejecutar ninguna orden de descarga")
    func planificarSinEjecutar() async throws {
        let registro = RegistroRecomendados()
        let datosPlan = try Fixture.datos("plan_exito")
        let candidato = try #require(try RecomendadosDoble.cache().candidatos.first)
        let a = almacen(registro: registro) { orden in
            RecomendadosDoble.respuesta(orden: orden, datos: datosPlan)
        }
        await a.abrirPlan(candidato)
        #expect(a.planEstado == .listo)
        #expect(a.plan?.planId == "plan-4d21")
        #expect(a.planCandidato?.repo == candidato.repo)
        #expect(registro.snapshot().ordenes.count == 1)
        guard case .planificar = registro.snapshot().ordenes.first else {
            Issue.record("Se esperaba la orden planificar")
            return
        }
        a.cerrarPlan()
        #expect(a.planEstado == .inactivo)
        #expect(a.plan == nil)
    }

    @Test("El plan de `planificar` acepta una ficha Civitai del radar sin ejecutar descargas")
    func planCivitaiDelRadar() async throws {
        let registro = RegistroRecomendados()
        let entrada = EntradaPlanCatalogo.civitai(modelo: "91234", version: "56789", archivo: nil)
        let a = almacen(registro: registro) { orden in
            RecomendadosDoble.respuesta(orden: orden, datos: try Fixture.datos("plan_exito"))
        }

        await a.abrirPlan(entrada, titulo: "LoRA ilustrativa", modalidadClave: "imagen")

        #expect(a.planEstado == .listo)
        #expect(a.planTitulo == "LoRA ilustrativa")
        #expect(a.planModalidadClave == "imagen")
        #expect(registro.snapshot().ordenes == [.planificar(entrada: entrada.json)])
        a.cerrarPlan()
        #expect(a.planTitulo == nil)
    }

    @Test("Recomendados deja vacío, carga y error a su vista y conserva el obsoleto genérico")
    func vacioForzadoRecomendadosNoTapaSuModulo() {
        for estado in ["vacio", "cargando", "error"] {
            #expect(SeccionesVistas.resuelveSuFase("recomendados", en: ["--seccion=recomendados", "--estado=\(estado)"]))
        }
        #expect(!SeccionesVistas.resuelveSuFase("recomendados", en: ["--seccion=recomendados", "--estado=obsoleto"]))
        #expect(!SeccionesVistas.resuelveSuFase("estudio", en: ["--seccion=estudio", "--estado=vacio"]))
    }

    @Test("La ficha de X ofrece plan de `planificar` solo con destino HF o Civitai y modalidad canónica")
    func planB2DecisionDeVistaX() throws {
        func ficha(_ json: String) throws -> ItemNovedadX {
            try JSONDecoder().decode(ItemNovedadX.self, from: Data(json.utf8))
        }
        let hf = try ficha("""
        {"tipo": "modelo", "nombre": "org/modelo", "modalidad": "texto",
         "destino": {"proveedor": "hf", "identificador": "org/modelo", "version": null,
                     "url": "https://huggingface.co/org/modelo"}}
        """)
        let civitai = try ficha("""
        {"tipo": "modelo", "nombre": "LoRA ilustrativa", "modalidad": "imagen",
         "destino": {"proveedor": "civitai", "identificador": "91234", "version": "56789",
                     "url": "https://civitai.com/models/91234"}}
        """)
        let github = try ficha("""
        {"tipo": "motor", "nombre": "motor", "modalidad": "texto",
         "destino": {"proveedor": "github", "identificador": "org/motor", "version": null,
                     "url": "https://github.com/org/motor"}}
        """)
        let tipoComoModalidad = try ficha("""
        {"tipo": "modelo", "nombre": "org/modelo", "modalidad": "modelo",
         "destino": {"proveedor": "hf", "identificador": "org/modelo", "version": null,
                     "url": "https://huggingface.co/org/modelo"}}
        """)

        let planHF = try #require(VistaNovedadesX.planB2(para: hf))
        #expect(planHF.entrada == .hf(repo: "org/modelo", revision: nil, archivo: nil))
        #expect(planHF.modalidad == "texto")
        let planCivitai = try #require(VistaNovedadesX.planB2(para: civitai))
        #expect(planCivitai.entrada == .civitai(modelo: "91234", version: "56789", archivo: nil))
        #expect(planCivitai.modalidad == "imagen")
        #expect(VistaNovedadesX.planB2(para: github) == nil)
        #expect(VistaNovedadesX.planB2(para: tipoComoModalidad) == nil)
    }

    @Test("El cuerpo del refresco declara versión y tipo sin campos inventados")
    func cuerpoRefresco() throws {
        let datos = try #require(AlmacenRecomendados.stdinRefresco())
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto.count == 3)
        #expect(objeto["tipo"] as? String == TipoMantenimiento.refrescarRecomendaciones.rawValue)
        #expect(objeto["incluir_radar_loras"] as? Bool == true)
    }

    @Test("X solo ofrece Plan de `planificar` con una modalidad reconocida, nunca con el tipo de entrada")
    func modalidadPlanB2DesdeX() {
        #expect(VistaNovedadesX.modalidadPlanB2("texto") == "texto")
        #expect(VistaNovedadesX.modalidadPlanB2("audio") == "audio_voz")
        #expect(VistaNovedadesX.modalidadPlanB2("sfx") == nil)
        #expect(VistaNovedadesX.modalidadPlanB2("modelo") == nil)
        #expect(VistaNovedadesX.modalidadPlanB2("motor") == nil)
        #expect(VistaNovedadesX.modalidadPlanB2(nil) == nil)
    }
}

private struct SenalesRecomendadosDoble: LectorSenalesRecomendaciones {
    let valor: CacheRecomendaciones

    func leer() async throws -> CacheRecomendaciones { valor }
}
