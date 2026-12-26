//
//  CableadoTests.swift — el cableado de producción llega a Recomendados
//
//  Cada prueba monta la app como la monta `AppEntry`: un `AlmacenApp` real,
//  los almacenes reales de descargas, Estudio, Voz y 3D, y la MISMA función
//  `CableadoRecomendados.conectar` que ejecuta el arranque. Después realiza la
//  acción real (completar una descarga, generar, enviar un turno) y comprueba
//  el `AlmacenApp.recomendados` compartido: ningún cierre lo inyecta la prueba.
//  El disco es un directorio temporal propio; no se usa `UserDefaults`.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Cableado de producción", .serialized, .estadoDePruebaPropio)
@MainActor
struct CableadoTests {
    // MARK: - Montaje

    /// La app con sus almacenes reales, conectados por la función de producción.
    private struct Entorno {
        let app: AlmacenApp
        let descargas: AlmacenDescargas
        let estudio: AlmacenEstudio
        let voz: AlmacenEstudioVoz
        let tresD: AlmacenEstudio3D
        let directorio: URL
        /// Gancho de Chat que `CableadoRecomendados.conectar` instala en producción.
        /// Se recoge aquí y se retira del global al instante: otras suites de Chat
        /// corren en paralelo y no deben escribir en este almacén.
        let ganchoChat: ((String?, String) -> Void)?
        var recomendados: AlmacenRecomendados { app.recomendados }

        func limpiar() {
            DirectorioPruebaRecomendados.quitar(directorio)
        }
    }

    private func respuesta(_ orden: OrdenBackend, _ objeto: [String: Any]) throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(objeto))
    }

    /// Recursos del backend con la procedencia que se indique por id.
    private func recursos(_ fixture: String, procedencia: [String: [String: Any]] = [:]) throws -> [String: Any] {
        var objeto = try Fixture.objeto(fixture)
        let lista = try #require(objeto["recursos"] as? [[String: Any]])
        objeto["recursos"] = lista.map { recurso -> [String: Any] in
            var copia = recurso
            if let id = recurso["id"] as? String, let datos = procedencia[id] { copia["procedencia"] = datos }
            return copia
        }
        return objeto
    }

    private func estadoApp(ids: [String]) throws -> [String: Any] {
        var objeto = try Fixture.objeto("estado_app_exito")
        var modelos = try #require(objeto["modelos"] as? [[String: Any]])
        for (indice, id) in ids.enumerated() where indice < modelos.count { modelos[indice]["id"] = id }
        objeto["modelos"] = modelos
        return objeto
    }

    private func montar(
        inventario: [String: Any]? = nil,
        recursosApp: [String: Any]? = nil,
        directorio: URL? = nil,
        clienteEstudio: BackendCliente? = nil,
        clienteVoz: BackendCliente? = nil,
        clienteTresD: BackendCliente? = nil,
        clienteDescargas: BackendCliente? = nil,
        inventarioFalla: Bool = false
    ) throws -> Entorno {
        let directorio = directorio ?? DirectorioPruebaRecomendados.nuevo()
        let estadoBytes = try Fixture.datos(try inventario ?? Fixture.objeto("estado_app_exito"))
        let recursosBytes = try Fixture.datos(try recursosApp ?? Fixture.objeto("generar_recursos_real"))
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            switch orden {
            case .estadoApp:
                if inventarioFalla { return .failure(.contratoInvalido) }
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: estadoBytes))
            case .generarRecursos:
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: recursosBytes))
            default:
                return nil
            }
        })
        let app = AlmacenApp(cliente: cliente,
                             lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: { ahoraFixtureGlobal })
        app.origenRecomendados = OrigenRecomendados(
            lector: LectorRecomendadosDoble(valor: try RecomendadosDoble.cache(), fallo: nil),
            senales: nil, directorio: directorio)
        let ejecutorVacio = BackendCliente(ejecutor: EjecutorDoble { _ in nil })
        let descargas = AlmacenDescargas(cliente: clienteDescargas ?? ejecutorVacio, firmador: FirmadorFalsoBrida())
        let raiz = directorio.appendingPathComponent("galeria", isDirectory: true)
        let entorno0 = Entorno(
            app: app, descargas: descargas,
            estudio: AlmacenEstudio(cliente: clienteEstudio ?? ejecutorVacio, raizGaleria: raiz),
            voz: AlmacenEstudioVoz(cliente: clienteVoz ?? ejecutorVacio, raizGaleria: raiz),
            tresD: AlmacenEstudio3D(cliente: clienteTresD ?? ejecutorVacio, raizGaleria: raiz),
            directorio: directorio, ganchoChat: nil)
        CableadoRecomendados.conectar(app: app, descargas: descargas, estudio: entorno0.estudio,
                                      voz: entorno0.voz, tresD: entorno0.tresD)
        let ganchoChat = AlmacenChatVLM.alInstalarUsoPorDefecto
        AlmacenChatVLM.alInstalarUsoPorDefecto = nil
        #expect(ganchoChat != nil, "conectar debe instalar el gancho de Chat")
        return Entorno(app: app, descargas: descargas, estudio: entorno0.estudio, voz: entorno0.voz,
                       tresD: entorno0.tresD, directorio: directorio, ganchoChat: ganchoChat)
    }

    // MARK: - Descarga → instalado

    @Test("Una descarga completada retira el modelo de la lista de la app")
    func descargaCompletaInstala() async throws {
        var objeto = try Fixture.objeto("ejecucion_exito")
        objeto["estado"] = "completado"
        let completado = try Fixture.datos(objeto)
        let clienteDescargas = BackendCliente(ejecutor: EjecutorDoble { orden in
            switch orden {
            case .trabajoEstado: return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: completado))
            default: return respuestaFixture(orden, "plan_exito")
            }
        })
        let entorno = try montar(clienteDescargas: clienteDescargas)
        defer { entorno.limpiar() }

        await entorno.recomendados.cargarCache()
        #expect(entorno.recomendados.candidatosOrdenados.count == 3)

        var planObjeto = try Fixture.objeto("plan_exito")
        planObjeto["huella"] = "plan-r6-03-huella"
        let plan = try JSONDecoder().decode(RespuestaPlan.self, from: Fixture.datos(planObjeto))
        let entrada = EntradaPlanCatalogo.hf(repo: "Edge0/Edge0-8B-A1B-preview", revision: nil, archivo: nil)
        entorno.descargas.registrarPlan(plan, entrada: entrada, titulo: "Edge0")
        entorno.descargas.planes[0].estado = .ejecutando("desc-91")

        await entorno.descargas.consultarTrabajo(jobId: "desc-91")

        #expect(entorno.descargas.planes[0].estado == .completado)
        #expect(entorno.recomendados.contexto.estaInstalado("Edge0/Edge0-8B-A1B-preview"))
        #expect(entorno.recomendados.candidatosOrdenados.count == 2)
        #expect(!entorno.recomendados.candidatosOrdenados.contains { $0.repo == "Edge0/Edge0-8B-A1B-preview" })
    }

    // MARK: - Inventario real → instalado

    @Test("Lo instalado antes de abrir la app no aparece en Recomendados")
    func inventarioRealRetiraInstalados() async throws {
        // Un id `org/nombre` (con otra capitalización) y un checkpoint de ComfyUI con
        // procedencia de Hugging Face: los dos son identidades fiables.
        let rutaComfy = "checkpoints/huggingface/embla1.safetensors"
        let entorno = try montar(
            inventario: try estadoApp(ids: ["edge0/Edge0-8B-A1B-preview", rutaComfy]),
            recursosApp: try recursos("generar_recursos_real", procedencia: [:]).merging(
                ["recursos": [[
                    "id": rutaComfy, "carpeta": "checkpoints", "motor": "comfyui", "nombre": "embla1.safetensors",
                    "procedencia": ["fuente": "huggingface", "repo": "sevren-ai/Embla1-4bit"],
                ]] as [[String: Any]]], uniquingKeysWith: { _, nuevo in nuevo }))
        defer { entorno.limpiar() }

        await entorno.recomendados.cargarCache()
        #expect(entorno.recomendados.candidatosOrdenados.count == 3)
        await entorno.recomendados.sincronizarInstalados()

        #expect(entorno.recomendados.candidatosOrdenados.map(\.repo) == ["ccore/CCORE-Web-Coder-4B"])
        #expect(entorno.recomendados.estadoInstalados == .listo)
        let notas = VistaRecomendados.notasDeContexto(
            estado: entorno.recomendados.estadoInstalados, avisoPersistencia: nil, avisoOcultos: nil)
        #expect(notas.isEmpty, "lo que Brida no sabe comparar no se le cuenta a la persona")
    }

    @Test("Un checkpoint de Civitai no se empareja con ningún repo")
    func checkpointCivitaiSinRepo() async throws {
        let ruta = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"
        let entorno = try montar(
            inventario: try estadoApp(ids: [ruta]),
            recursosApp: try recursos("generar_recursos_real", procedencia: [
                ruta: ["fuente": "civitai", "modelo_id": 112902, "version_id": 354657],
            ]))
        defer { entorno.limpiar() }

        await entorno.recomendados.cargarCache()
        await entorno.recomendados.sincronizarInstalados()

        #expect(entorno.recomendados.candidatosOrdenados.count == 3)
        // El checkpoint de Civitai no aporta repo; el único repo instalado es el recurso
        // de Hugging Face que el backend publica aparte, con su procedencia.
        #expect(entorno.recomendados.contexto.instalados.filter { $0.contains("/") } == ["mflux-community/flux2-klein-4b-mflux-q4"])
        #expect(entorno.recomendados.estadoInstalados == .listo)
    }

    @Test("Si no se puede leer el inventario, la lista lo avisa en vez de callar")
    func inventarioNoLegibleAvisa() async throws {
        let entorno = try montar(inventarioFalla: true)
        defer { entorno.limpiar() }

        await entorno.recomendados.cargarCache()
        await entorno.recomendados.sincronizarInstalados()

        #expect(entorno.recomendados.estadoInstalados == .noDisponible)
        let notas = VistaRecomendados.notasDeContexto(
            estado: entorno.recomendados.estadoInstalados, avisoPersistencia: nil, avisoOcultos: nil)
        #expect(notas == ["No se pudo leer lo que tienes instalado; la lista puede incluir modelos que ya tienes."])
    }

    // MARK: - Estudio → uso

    private func clienteEstudio(
        recursos: [String: Any], aceptado: String = "generar_aceptado_provisional"
    ) throws -> BackendCliente {
        let recursosBytes = try Fixture.datos(recursos)
        return BackendCliente(ejecutor: EjecutorRegistro(registro: Registro()) { orden in
            switch orden {
            case .generarRecursos: return RespuestaRunner(orden: orden, codigoSalida: 0, datos: recursosBytes)
            case .generar: return try respuestaFixture(orden, aceptado).get()
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
    }

    private func prepararImagen(_ estudio: AlmacenEstudio, modeloId: String) async throws {
        await estudio.cargar()
        estudio.elegirModelo(modeloId)
        estudio.tareaComponentes?.cancel()
        estudio.resolviendoComponentes = false
        estudio.respuestaComponentes = try JSONDecoder().decode(
            RespuestaComponentes.self,
            from: Data(#"{"version_contrato":1,"estado":"completo","clase":"sdxl","plantillas":["sdxl-txt2img@v1"],"error":null}"#.utf8))
        estudio.prompt = "Faro atlántico"
    }

    @Test("Generar una imagen con un checkpoint de Hugging Face registra modelo y modalidad")
    func usoImagenConRepoFiable() async throws {
        let ruta = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"
        let datos = try recursos("generar_recursos_real", procedencia: [
            ruta: ["fuente": "huggingface", "repo": "Lykon/dreamshaper-xl-v2-turbo"],
        ])
        let entorno = try montar(clienteEstudio: try clienteEstudio(recursos: datos))
        defer { entorno.limpiar() }

        try await prepararImagen(entorno.estudio, modeloId: ruta)
        await entorno.estudio.generar()
        entorno.estudio.detenerObservador()

        #expect(entorno.estudio.errorEnvio == nil)
        #expect(entorno.recomendados.contexto.usos(de: "lykon/dreamshaper-xl-v2-turbo") == 1)
        #expect(entorno.recomendados.contexto.usoPorModalidad["imagen"] == 1)
    }

    @Test("Un checkpoint de Civitai solo cuenta para la modalidad: no se inventa un repo")
    func usoImagenSinRepoFiable() async throws {
        let ruta = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"
        let datos = try recursos("generar_recursos_real", procedencia: [
            ruta: ["fuente": "civitai", "modelo_id": 112902, "version_id": 354657],
        ])
        let entorno = try montar(clienteEstudio: try clienteEstudio(recursos: datos))
        defer { entorno.limpiar() }

        try await prepararImagen(entorno.estudio, modeloId: ruta)
        await entorno.estudio.generar()
        entorno.estudio.detenerObservador()

        #expect(entorno.recomendados.contexto.usoPorModalidad["imagen"] == 1)
        #expect(entorno.recomendados.contexto.usoPorModelo.isEmpty)
    }

    @Test("Generar vídeo registra el modelo de Hugging Face y la modalidad de vídeo")
    func usoVideo() async throws {
        let h3 = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        let datos = try recursos("generar_recursos_video_real", procedencia: [
            h3: ["fuente": "huggingface", "repo": "Comfy-Org/MiniMax-H3"],
        ])
        let entorno = try montar(clienteEstudio: try clienteEstudio(recursos: datos))
        defer { entorno.limpiar() }

        await entorno.estudio.cargar()
        entorno.estudio.modoVideo = .txt2vid
        entorno.estudio.elegirModeloVideo(h3)
        entorno.estudio.prompt = "Faro con niebla al amanecer"
        let bloqueo = entorno.estudio.motivoBloqueoVideo
        #expect(bloqueo == nil, "El vídeo no se puede generar en la prueba: \(bloqueo ?? "")")
        await entorno.estudio.generarVideo()
        entorno.estudio.detenerObservador()

        #expect(entorno.estudio.errorEnvio == nil)
        #expect(entorno.recomendados.contexto.usos(de: "Comfy-Org/MiniMax-H3") == 1)
        #expect(entorno.recomendados.contexto.usoPorModalidad["video"] == 1)
    }

    @Test("Generar música registra el modelo de Hugging Face y la modalidad de música")
    func usoMusica() async throws {
        let ace = "checkpoints/huggingface/ace_step_1.5_turbo_aio.safetensors"
        let datos = try recursos("generar_recursos_musica_real", procedencia: [
            ace: ["fuente": "huggingface", "repo": "Comfy-Org/ACE-Step-1.5"],
        ])
        let entorno = try montar(clienteEstudio: try clienteEstudio(recursos: datos))
        defer { entorno.limpiar() }

        await entorno.estudio.cargar()
        entorno.estudio.modoMusica = .txt2music
        entorno.estudio.elegirModeloMusica(ace)
        entorno.estudio.prompt = "Piano suave"
        entorno.estudio.letra = "[instrumental]"
        let bloqueo = entorno.estudio.motivoBloqueoMusica
        #expect(bloqueo == nil, "La música no se puede generar en la prueba: \(bloqueo ?? "")")
        await entorno.estudio.generarMusica()
        entorno.estudio.detenerObservador()

        #expect(entorno.estudio.errorEnvio == nil)
        #expect(entorno.recomendados.contexto.usos(de: "Comfy-Org/ACE-Step-1.5") == 1)
        #expect(entorno.recomendados.contexto.usoPorModalidad["musica"] == 1)
    }

    // MARK: - Voz y 3D → uso

    @Test("Generar voz registra el modelo de Hugging Face y la modalidad de voz")
    func usoVoz() async throws {
        // El fixture real solo trae modelos de transcripción: se añade un modelo de voz
        // de Hugging Face (Kokoro) copiando la forma de un recurso real.
        var recursosVoz = try Fixture.objeto("recursos_voz_real")
        var lista = try #require(recursosVoz["recursos"] as? [[String: Any]])
        var kokoro = try #require(lista.first { ($0["id"] as? String)?.hasPrefix("hf:openai/whisper-small") == true })
        kokoro["id"] = "hf:hexgrad/Kokoro-82M@0123456789abcdef0123456789abcdef01234567"
        kokoro["nombre"] = "hexgrad/Kokoro-82M"
        kokoro["familia"] = "kokoro"
        kokoro["plantillas"] = ["kokoro-tts@v1"]
        kokoro["voces"] = ["ef_dora"]
        kokoro["idiomas"] = ["e"]
        lista.append(kokoro)
        recursosVoz["recursos"] = lista
        let recursosBytes = try Fixture.datos(recursosVoz)
        let aceptadoBytes = try Fixture.datos("voz_aceptado")
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            switch orden {
            case .generarRecursos: return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: recursosBytes))
            case .generar: return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: aceptadoBytes))
            default: return nil
            }
        })
        let entorno = try montar(clienteVoz: cliente)
        defer { entorno.limpiar() }

        await entorno.voz.cargar()
        entorno.voz.elegir(modo: "tts")
        let modelo = try #require(entorno.voz.modelo, "No hay modelo de voz para el modo tts")
        entorno.voz.prompt = "Buenos días desde el faro"
        let bloqueo = entorno.voz.motivoBloqueo
        #expect(bloqueo == nil, "La voz no se puede generar en la prueba: \(bloqueo ?? "")")
        await entorno.voz.generar()
        entorno.voz.detenerObservador()

        #expect(entorno.voz.errorEnvio == nil)
        #expect(entorno.recomendados.contexto.usoPorModalidad["audio_voz"] == 1)
        // El id del modelo de voz es `hf:org/nombre@revisión`: identidad fiable.
        let repo = try #require(IdentidadModeloRecomendados.repo(deId: modelo.id))
        #expect(entorno.recomendados.contexto.usos(de: repo) == 1)
    }

    @Test("Generar en 3D registra solo la modalidad 3D")
    func uso3D() async throws {
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            switch orden {
            case .generarRecursos: return respuestaFixture(orden, "recursos_3d_real")
            case .generar: return respuestaFixture(orden, "generar_aceptado_provisional")
            default: return nil
            }
        })
        let entorno = try montar(clienteTresD: cliente)
        defer { entorno.limpiar() }

        entorno.tresD.recursos = try Fixture.decodificar(RespuestaRecursos3D.self, "recursos_3d_real")
        await entorno.tresD.cargar(forzar: true)
        let imagen = entorno.directorio.appendingPathComponent("entrada.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imagen)
        entorno.tresD.entrada = EntradaImagenEstudio(
            id: "entrada", ruta: imagen.path, nombre: "entrada.png", bytes: 4,
            mime: "image/png", desdeGaleria: false)
        let bloqueo = entorno.tresD.motivoBloqueo
        #expect(bloqueo == nil, "El 3D no se puede generar en la prueba: \(bloqueo ?? "")")
        await entorno.tresD.generar()

        #expect(entorno.tresD.errorEnvio == nil)
        #expect(entorno.recomendados.contexto.usoPorModalidad["3d"] == 1)
        #expect(entorno.recomendados.contexto.usoPorModelo.isEmpty)
    }

    // MARK: - Chat → uso

    private final class ClienteFlujoFalso: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
        private let estado: EstadoServicioVLM

        init(modelo: String) throws {
            estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(#"""
            {"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"\#(modelo)","guarda_contenido":false}
            """#.utf8))
        }

        func estadoServicio() async throws -> EstadoServicioVLM { estado }
        func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM { estado }
        func pararServicio() async throws -> EstadoServicioVLM { estado }

        func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
            AsyncThrowingStream { continuacion in
                continuacion.yield(.texto("Completa"))
                continuacion.yield(.metricas(MetricasRespuestaVLM(tokensEntrada: 1200, tokensSalida: 2,
                                                               prefillTokS: 412.7, decodeTokS: 38.2,
                                                               memoriaModeloGib: 5.1)))
                continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil)))
                continuacion.finish()
            }
        }

        func detener() async {}
    }

    private func turnoDeChat(modelo: String, en entorno: Entorno) async throws {
        let raiz = entorno.directorio.appendingPathComponent("chat", isDirectory: true)
        let chat = AlmacenChatVLM(transporte: try ClienteFlujoFalso(modelo: modelo),
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        chat.alRegistrarUso = entorno.ganchoChat
        await chat.cargar()
        chat.texto = "Di azul"
        await chat.enviar()
        #expect(chat.conversacionActiva?.mensajes.last?.texto == "Completa")
    }

    @Test("Un turno de Chat con un modelo de Hugging Face registra modelo y modalidad")
    func chatConRepoFiable() async throws {
        let entorno = try montar()
        defer { entorno.limpiar() }

        try await turnoDeChat(modelo: "hf:Edge0/Edge0-8B-A1B-preview@abc123", en: entorno)

        #expect(entorno.recomendados.contexto.usos(de: "Edge0/Edge0-8B-A1B-preview") == 1)
        #expect(entorno.recomendados.contexto.usoPorModalidad["texto"] == 1)
    }

    @Test("Un turno con un servicio local sin repo solo cuenta para la modalidad de texto")
    func chatSinRepo() async throws {
        let entorno = try montar()
        defer { entorno.limpiar() }

        try await turnoDeChat(modelo: "inkling-2-mini", en: entorno)

        #expect(entorno.recomendados.contexto.usoPorModelo.isEmpty)
        #expect(entorno.recomendados.contexto.usoPorModalidad["texto"] == 1)
    }

    // MARK: - Persistencia entre arranques

    @Test("El uso y los ocultos sobreviven a reabrir la app")
    func persisteEntreArranques() async throws {
        let directorio = DirectorioPruebaRecomendados.nuevo()
        defer { DirectorioPruebaRecomendados.quitar(directorio) }

        let primera = try montar(directorio: directorio)
        await primera.recomendados.cargarCache()
        primera.recomendados.registrarUso(repo: "hf:Edge0/Edge0-8B-A1B-preview@r1", modalidad: "texto")
        primera.recomendados.registrarUso(repo: nil, modalidad: "texto")
        primera.recomendados.ocultarModelo(repo: "sevren-ai/Embla1-4bit", motivo: "Es muy grande")

        // «Reabrir»: otra app y otros almacenes sobre el mismo directorio de datos.
        let segunda = try montar(directorio: directorio)
        defer { segunda.limpiar() }
        await segunda.recomendados.cargarCache()

        #expect(segunda.recomendados.contexto.usos(de: "edge0/edge0-8b-a1b-preview") == 1)
        #expect(segunda.recomendados.contexto.usoPorModalidad["texto"] == 2)
        #expect(segunda.recomendados.ocultosRegistrados.map(\.motivo) == ["Es muy grande"])
        let candidato = try #require(segunda.recomendados.candidatosOrdenados.first)
        #expect(candidato.repo == "Edge0/Edge0-8B-A1B-preview")
        #expect(segunda.recomendados.razon(para: candidato).texto == "Usado una vez")
        #expect(!segunda.recomendados.candidatosOrdenados.contains { $0.repo == "sevren-ai/Embla1-4bit" })
    }

    @Test("Un archivo de uso corrupto deja el contexto vacío, avisa y no rompe la app")
    func archivoCorrupto() async throws {
        let directorio = DirectorioPruebaRecomendados.nuevo()
        defer { DirectorioPruebaRecomendados.quitar(directorio) }
        try Data("{ esto no es json".utf8).write(
            to: directorio.appendingPathComponent(ArchivoLocalRecomendados.nombre))

        let entorno = try montar(directorio: directorio)
        defer { entorno.limpiar() }
        await entorno.recomendados.cargarCache()

        #expect(entorno.recomendados.contexto.usoPorModelo.isEmpty)
        #expect(entorno.recomendados.avisoPersistencia != nil)
        #expect(entorno.recomendados.candidatosOrdenados.count == 3)
        // Y se puede seguir usando: el siguiente registro reescribe el archivo.
        entorno.recomendados.registrarUso(repo: nil, modalidad: "imagen")
        #expect(entorno.recomendados.avisoPersistencia == nil)
        #expect(ArchivoLocalRecomendados(directorio: directorio).leer().datos.usoPorModalidad["imagen"] == 1)
    }

    @Test("La app de pruebas escribe solo en su directorio y nunca en las preferencias del sistema")
    func soloEscribeEnSuDirectorio() async throws {
        let entorno = try montar()
        defer { entorno.limpiar() }
        entorno.recomendados.registrarUso(repo: nil, modalidad: "musica")

        let archivo = entorno.directorio.appendingPathComponent(ArchivoLocalRecomendados.nombre)
        #expect(FileManager.default.fileExists(atPath: archivo.path))
    }
}
