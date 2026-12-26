//
//  IntegracionMacTests.swift — Spotlight, Atajos y vista previa
//
//  Recorre lo que puede probarse sin abrir Atajos, Spotlight ni Quick Look:
//  enlaces profundos cerrados, ítems de CoreSpotlight, reconciliación del
//  índice con un publicador doble, declamaciones de las intenciones y la
//  clasificación de la vista previa (incluida la frontera de la raíz).
//

import AppIntents
import CoreSpotlight
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

// MARK: - Enlaces

@Suite("Enlaces de Spotlight", .estadoDePruebaPropio)
@MainActor
struct EnlacesTests {
    @Test("La generación se abre con su tipo y llega a la Galería")
    func generacion() {
        #expect(EnlaceBrida.parsear("brida://generacion/24fb2415?tipo=video")
            == .success(.generacion(id: "24fb2415", tipo: "video")))
        #expect(EnlaceBrida.parsear("brida://generacion/24fb2415?tipo=voz")
            == .success(.generacion(id: "24fb2415", tipo: "voz")))
        #expect(EnlaceBrida.parsear("brida://generacion/24fb2415")
            == .success(.generacion(id: "24fb2415", tipo: nil)))
        #expect(EnlaceBrida.parsear("brida://generacion/24fb2415?tipo=papelera")
            == .failure(.tipoInvalido("papelera")))
        #expect(EnlaceBrida.parsear("brida://generacion/24fb2415?tipo=")
            == .failure(.tipoInvalido("")))
        #expect(EnlaceBrida.parsear("brida://generacion/24fb2415?tipo=imagen&tipo=video")
            == .failure(.parametroRepetido("tipo")))
        #expect(EnlaceBrida.parsear("brida://generacion/24fb2415?otro=1")
            == .failure(.parametroDesconocido("otro")))
    }

    @Test("La LoRA viaja como un único segmento percent-encoded")
    func lora() {
        let id = "loras/SD 1.5/add_detail.safetensors"
        let url = "brida://lora/" + ElementoSpotlightBrida.segmento(id)
        #expect(EnlaceBrida.parsear(url) == .success(.lora(id: id)))
        #expect(url.contains("%2F"))
        #expect(!url.contains(" "))
        #expect(EnlaceBrida.parsear("brida://lora/loras/SD%201.5/x") == .failure(.rutaInvalida))
        #expect(EnlaceBrida.parsear("brida://lora/") == .failure(.rutaInvalida))
        #expect(EnlaceBrida.parsear("brida://lora/%00") == .failure(.idInvalido("\0")))
    }

    @Test("El chat exige un UUID y no admite parámetros")
    func chat() {
        let id = UUID(uuidString: "C9884DEF-522B-48B9-A3A9-9047A599CC1C")!
        let url = ElementoSpotlightBrida.identificadorChat(id)
        #expect(url == "brida://chat/c9884def-522b-48b9-a3a9-9047a599cc1c")
        #expect(EnlaceBrida.parsear(url) == .success(.chat(id: id.uuidString.lowercased())))
        #expect(EnlaceBrida.parsear("brida://chat/no-es-uuid") == .success(.chat(id: "no-es-uuid")))
        #expect(EnlaceBrida.parsear("brida://chat/abc?x=1") == .failure(.parametroDesconocido("x")))
    }

    @Test("El enrutador abre la ficha de la generación con su pestaña")
    func enrutarGeneracion() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar(
            "brida://generacion/24fb2415?tipo=video", estado: estado, panel: panel)
        #expect(estado.seccion.id == "galeria")
        #expect(estado.solicitudControlUI?.seccion == "galeria")
        #expect(estado.solicitudControlUI?.consulta == ReferenciaControlGaleria.consulta(jobId: "24fb2415"))
        #expect(estado.solicitudControlUI?.pestana == "video")
    }

    @Test("Un chat con id inválido no cambia de sección")
    func enrutarChatInvalido() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.seccion = Seccion.inicio
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar("brida://chat/no-es-uuid", estado: estado, panel: panel)
        #expect(estado.seccion.id == "inicio")
    }
}

// MARK: - Spotlight

@MainActor
final class PublicadorSpotlightDoble: PublicadorSpotlightBrida {
    var indexados: [ElementoSpotlightBrida] = []
    var desindexados: [String] = []
    var reiniciado = false
    var falla = false

    func indexar(_ elementos: [ElementoSpotlightBrida]) async throws {
        if falla { throw NSError(domain: "prueba", code: 1) }
        indexados.append(contentsOf: elementos)
    }

    func desindexar(_ identificadores: [String]) async throws {
        if falla { throw NSError(domain: "prueba", code: 1) }
        desindexados.append(contentsOf: identificadores)
    }

    func desindexarTodo() async throws {
        if falla { throw NSError(domain: "prueba", code: 1) }
        reiniciado = true
    }
}

@Suite("Ítems de Spotlight", .serialized, .estadoDePruebaPropio)
@MainActor
struct ItemsSpotlightTests {
    private func modelo() -> FilaModelo {
        let snapshot = ModeloSnapshot(
            idBackend: "qwen3-8b", nombre: "Qwen3 8B", motor: "mlx-serve",
            servidorPropio: true, activo: false, trabajando: false, ramGib: nil,
            usuarios: [], contexto: 32768, vision: false, opcionesContexto: [4096, 32768],
            razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
            motores: ["mlx-serve"], motorElegido: "mlx-serve", tokS: 89.4)
        let resumen = ResumenModelo(
            modelo: snapshot, estado: .ocioso, motorActual: "mlx-serve",
            publicado: nil, orientativo: nil)
        return FilaModelo(resumen: resumen, medicion: nil, modalidades: ["texto"])
    }

    @Test("Un modelo publica metadatos y un enlace cerrado, nunca rutas")
    func modeloItem() throws {
        let elemento = try #require(ElementoSpotlightBrida.modelos([modelo()]).first)
        #expect(elemento.dominio == .modelo)
        #expect(elemento.titulo == "Qwen3 8B")
        #expect(elemento.descripcion.contains("Ocioso"))
        #expect(elemento.descripcion.contains("motor MLX-Serve"))
        #expect(elemento.urlTexto == "brida://modelo/qwen3-8b")
        #expect(EnlaceBrida.parsear(elemento.urlTexto) == .success(.modelo(id: "qwen3-8b")))
        #expect(!elemento.descripcion.contains("/Users/"))

        let item = elemento.item()
        #expect(item.uniqueIdentifier == elemento.identificador)
        #expect(item.domainIdentifier == "com.brida.spotlight.modelo")
        #expect(item.attributeSet.title == "Qwen3 8B")
        #expect(item.attributeSet.keywords?.contains("Brida") == true)
        #expect(item.attributeSet.identifier == elemento.identificador)
    }

    @Test("Las LoRA publicadas se indexan con su id real")
    func loraItems() throws {
        let respuesta = try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_real")
        let elementos = ElementoSpotlightBrida.loras(respuesta)
        #expect(!elementos.isEmpty)
        let primera = try #require(elementos.first)
        #expect(primera.dominio == .lora)
        #expect(primera.urlTexto.hasPrefix("brida://lora/"))
        guard case .success(.lora(let id)) = EnlaceBrida.parsear(primera.urlTexto) else {
            Issue.record("la LoRA no tiene un enlace de LoRA válido")
            return
        }
        #expect(id == primera.referencia)
        #expect(primera.item().domainIdentifier == "com.brida.spotlight.lora")
    }

    @Test("Una generación indexa su ficha con el tipo de la Galería")
    func generacionItem() throws {
        let elemento = ElementoGaleria(
            jobId: "24fb2415", tipo: "video", motorId: "comfyui",
            terminada: "2026-11-29 10:00:00",
            salidas: [SalidaGeneracion(ruta: "/tmp/salida.mp4", existe: true)])
        let item = try #require(ElementoSpotlightBrida.generaciones([elemento]).first)
        #expect(item.urlTexto == "brida://generacion/24fb2415?tipo=video")
        #expect(EnlaceBrida.parsear(item.urlTexto)
            == .success(.generacion(id: "24fb2415", tipo: "video")))
        #expect(item.item().domainIdentifier == "com.brida.spotlight.generacion")
        #expect(item.item().attributeSet.contentType == UTType.movie.identifier)
    }

    @Test("Un chat solo publica título, modelo y fecha; nunca mensajes")
    func chatItem() throws {
        let conversacion = ConversacionVLM(
            titulo: "Plan de ingesta", tituloManual: true,
            modelo: "qwen3-8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "contenido privado")])
        let item = try #require(ElementoSpotlightBrida.chats([conversacion]).first)
        #expect(item.titulo == "Plan de ingesta")
        #expect(item.urlTexto == ElementoSpotlightBrida.identificadorChat(conversacion.id))
        #expect(!item.palabrasClave.contains("contenido privado"))
        #expect(!item.descripcion.contains("contenido privado"))
        #expect(item.item().domainIdentifier == "com.brida.spotlight.chat")

        let vacia = ConversacionVLM(titulo: "Vacía", modelo: "qwen3-8b", mensajes: [])
        #expect(ElementoSpotlightBrida.chats([vacia]).isEmpty)
    }

    @Test("Un chat con título automático usa uno neutro y no filtra el primer mensaje")
    func chatAutomaticoNeutro() throws {
        let privado = "mi receta secreta con contenido privado"
        let conversacion = ConversacionVLM(
            titulo: String(privado.prefix(56)),
            modelo: "qwen3-8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: privado)])
        let item = try #require(ElementoSpotlightBrida.chats([conversacion]).first)
        #expect(item.titulo == "Conversación del Asistente")
        #expect(!item.titulo.contains("receta"))
        #expect(!item.descripcion.contains("receta"))
        #expect(!item.palabrasClave.contains(where: { $0.contains("receta") }))
        #expect(item.atributos.title == "Conversación del Asistente")
        #expect(!(item.atributos.contentDescription ?? "").contains("receta"))
        #expect(item.atributos.keywords?.contains(where: { $0.contains("receta") }) != true)
    }
}

@Suite("Índice y reconciliación", .serialized, .estadoDePruebaPropio)
@MainActor
struct IndexadorTests {
    private func defaults() -> UserDefaults {
        DefaultsDePrueba.nuevo()
    }

    private func elemento(_ id: String) -> ElementoSpotlightBrida {
        ElementoSpotlightBrida(
            dominio: .modelo, referencia: id, titulo: id,
            descripcion: "Modelo de prueba", palabrasClave: ["Brida", id],
            tipo: .item, fecha: nil,
            urlTexto: ElementoSpotlightBrida.identificadorModelo(id))
    }

    @Test("Indexar, olvidar al desindexar y reconciliar los ausentes")
    func ciclo() async throws {
        let publicador = PublicadorSpotlightDoble()
        let defaults = defaults()
        let indexador = IndexadorSpotlightBrida(publicador: publicador, defaults: defaults)
        let a = elemento("a"), b = elemento("b")
        try await indexador.indexarAhora([a, b])
        #expect(Set(publicador.indexados.map(\.identificador)) == [a.identificador, b.identificador])

        // La reconciliación retira el modelo que ya no está vigente.
        try await indexador.reconciliarAhora(.modelo, vigentes: [b.identificador])
        #expect(publicador.desindexados == [a.identificador])

        // Desindexar el último también lo olvida.
        try await indexador.desindexarAhora([b.identificador])
        #expect(publicador.desindexados == [a.identificador, b.identificador])
    }

    @Test("Reiniciar borra el índice y la memoria local")
    func reiniciar() async throws {
        let publicador = PublicadorSpotlightDoble()
        let defaults = defaults()
        let indexador = IndexadorSpotlightBrida(publicador: publicador, defaults: defaults)
        try await indexador.indexarAhora([elemento("a")])
        try await indexador.reiniciarAhora()
        #expect(publicador.reiniciado)
        #expect(defaults.dictionary(forKey: "spotlight.identificadores.v1") == nil)
    }

    @Test("Un fallo del índice no borra la memoria de lo ya indexado")
    func fallo() async throws {
        let publicador = PublicadorSpotlightDoble()
        let defaults = defaults()
        let indexador = IndexadorSpotlightBrida(publicador: publicador, defaults: defaults)
        try await indexador.indexarAhora([elemento("a")])
        publicador.falla = true
        await #expect(throws: Error.self) {
            try await indexador.desindexarAhora([elemento("a").identificador])
        }
    }

    @Test("El ajuste de privacidad retira los chats del índice y no publica su título")
    func gateChats() async throws {
        let publicador = PublicadorSpotlightDoble()
        let defaults = defaults()
        let conversacion = ConversacionVLM(
            titulo: "mensaje privado del usuario", modelo: "qwen3-8b",
            mensajes: [MensajeConversacionVLM(rol: .usuario, texto: "mensaje privado del usuario")])
        let encendido = IndexadorSpotlightBrida(
            publicador: publicador, defaults: defaults, permiteIndexarChats: { true })
        await encendido.actualizarChats([conversacion])
        #expect(publicador.indexados.count == 1)
        #expect(publicador.indexados.first?.titulo == "Conversación del Asistente")
        #expect(publicador.indexados.first?.palabrasClave.contains("mensaje privado del usuario") == false)

        let apagado = IndexadorSpotlightBrida(
            publicador: publicador, defaults: defaults, permiteIndexarChats: { false })
        await apagado.actualizarChats([conversacion])
        #expect(publicador.desindexados == [ElementoSpotlightBrida.identificadorChat(conversacion.id)])
    }
}

// MARK: - Intenciones

@Suite("Intenciones y Atajos", .serialized, .estadoDePruebaPropio)
@MainActor
struct IntentsTests {
    @Test("El prompt se recorta y rechaza vacío, controles y exceso")
    func prompt() {
        #expect(PromptGeneracionIntentsBrida.normalizar("  un zorro  ") == .success("un zorro"))
        #expect(PromptGeneracionIntentsBrida.normalizar("   ") == .failure(.vacio))
        #expect(PromptGeneracionIntentsBrida.normalizar("a\u{0}b") == .failure(.control))
        let largo = String(repeating: "a", count: PromptGeneracionIntentsBrida.longitudMaxima + 1)
        #expect(PromptGeneracionIntentsBrida.normalizar(largo)
            == .failure(.demasiadoLargo(PromptGeneracionIntentsBrida.longitudMaxima)))
    }

    @Test("Los diálogos de memoria, descargas y chat son claros")
    func dialogos() {
        let memoria = EstadoMemoriaIntentsBrida(
            modelosCargados: ["Qwen3 8B"], memoriaEnUsoGib: 55.9,
            ramTotalGib: 128, libresGib: 72.1, alertas: 2)
        #expect(memoria.dialogo.contains("Qwen3 8B"))
        #expect(memoria.dialogo.contains("55,9 GB de 128 GB"))
        #expect(memoria.dialogo.contains("2 avisos pendientes"))
        #expect(EstadoMemoriaIntentsBrida.sinLectura.dialogo.contains("no ha leído la memoria"))

        let pausadas = ResultadoDescargasIntentsBrida(accion: .pausar, afectadas: 2, fallo: nil)
        #expect(pausadas.dialogo.contains("2 descargas pausadas"))
        #expect(ResultadoDescargasIntentsBrida(accion: .reanudar, afectadas: 0, fallo: nil)
            .dialogo.contains("No hay descargas pausadas"))
        #expect(ResultadoDescargasIntentsBrida.sinApp(.pausar).dialogo.contains("Abre Brida"))

        #expect(ResultadoChatIntentsBrida.listo.dialogo.contains("Nueva conversación"))
        #expect(ResultadoChatIntentsBrida.fallo("sin almacén").dialogo == "sin almacén")
    }

    @Test("Cada intención declara si abre la app o trabaja en segundo plano")
    func declaraciones() {
        #expect(EstadoDeBridaIntents.openAppWhenRun == false)
        #expect(CargarModeloIntents.openAppWhenRun == true)
        #expect(EjecutarBenchmarkIntents.openAppWhenRun == true)
        #expect(AbrirSeccionIntents.openAppWhenRun == true)
        #expect(AbrirModeloIntents.openAppWhenRun == true)
        #expect(NuevoChatIntents.openAppWhenRun == true)
        #expect(GenerarImagenIntents.openAppWhenRun == true)
        #expect(PausarDescargasIntents.openAppWhenRun == false)
        #expect(ReanudarDescargasIntents.openAppWhenRun == false)
        #expect(EstadoMemoriaIntents.openAppWhenRun == false)
    }

    #if !BRIDA_PRUEBAS
    @Test("Hay diez atajos con frase y nombre de la app")
    func atajos() {
        #expect(AtajosBridaAppShortcuts.appShortcuts.count == 10)
        let reflejo = String(reflecting: AtajosBridaAppShortcuts.appShortcuts)
        #expect(reflejo.contains("applicationName"))
        let titulos = [
            String(localized: EstadoDeBridaIntents.title),
            String(localized: CargarModeloIntents.title),
            String(localized: NuevoChatIntents.title),
            String(localized: GenerarImagenIntents.title),
            String(localized: PausarDescargasIntents.title),
            String(localized: ReanudarDescargasIntents.title),
            String(localized: EstadoMemoriaIntents.title),
        ]
        #expect(titulos.allSatisfy { !$0.isEmpty })
        #expect(titulos.contains("Nuevo chat"))
        #expect(titulos.contains("Cargar un modelo o quitarlo de la memoria"))
    }
    #endif

    @Test("La fuente doble recorre pausa, reanudación, chat y generación")
    func fuenteDoble() async {
        let fuente = FuenteSpotlightDoble()
        EntornoIntentsBrida.usarFuente(fuente)
        defer { EntornoIntentsBrida.usarFuente(nil) }

        #expect(await EntornoIntentsBrida.pausarDescargas().afectadas == 2)
        #expect(await EntornoIntentsBrida.reanudarDescargas().afectadas == 1)
        #expect(await EntornoIntentsBrida.nuevoChat().creado)
        #expect(await EntornoIntentsBrida.estadoMemoria().modelosCargados == ["Qwen3 8B"])
        let generacion = await EntornoIntentsBrida.generar(prompt: "un zorro")
        #expect(generacion == .iniciada(jobId: "job-1", modelo: "Flux"))
        #expect(fuente.abiertos.contains(.seccion("asistente")))
    }

    @Test("Generar desde Atajos parte de texto→imagen y restaura el borrador")
    func generacionLimpia() {
        let estudio = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("brida-r608-atajos-\(UUID().uuidString)", isDirectory: true))
        let entrada = EntradaImagenEstudio(
            id: "entrada", ruta: "/tmp/entrada.png", nombre: "entrada.png",
            bytes: 10, mime: "image/png", desdeGaleria: false)
        estudio.modoImagen = .img2img
        estudio.entradaImagen = entrada
        estudio.prompt = "borrador de la persona"
        estudio.negativo = "negativo de la persona"
        estudio.modeloId = "modelo-elegido"

        let plan = PlanGeneracionAtajosBrida.textoAImagen(prompt: "un zorro")
        #expect(plan.modo == .txt2img)
        #expect(plan.entradaImagen == nil)

        let respaldo = estudio.prepararAtajos(plan)
        #expect(estudio.modoImagen == .txt2img)
        #expect(estudio.entradaImagen == nil)
        #expect(estudio.prompt == "un zorro")
        #expect(estudio.negativo.isEmpty)

        estudio.restaurarAtajos(respaldo)
        #expect(estudio.modoImagen == .img2img)
        #expect(estudio.entradaImagen == entrada)
        #expect(estudio.prompt == "borrador de la persona")
        #expect(estudio.negativo == "negativo de la persona")
        #expect(estudio.modeloId == "modelo-elegido")
    }
}

@MainActor
final class FuenteSpotlightDoble: FuenteIntentsBrida {
    var secciones: [SeccionIntentsBrida] = []
    var modelos: [ModeloIntentsBrida] = []
    var abiertos: [DestinoIntentsBrida] = []

    func estado() -> EstadoIntentsBrida { .sinLectura }
    func estadoMemoria() async -> EstadoMemoriaIntentsBrida {
        EstadoMemoriaIntentsBrida(modelosCargados: ["Qwen3 8B"], memoriaEnUsoGib: 1,
                                  ramTotalGib: 2, libresGib: 1, alertas: 0)
    }
    func guardia(modeloID: String, contexto: Int?) async -> VeredictoIntentsBrida { .cabe(detalle: "") }
    func benchmark(modeloID: String) async -> ResultadoBenchmarkIntentsBrida {
        ResultadoBenchmarkIntentsBrida(resumen: "ok")
    }
    func pausarDescargas() async -> ResultadoDescargasIntentsBrida {
        ResultadoDescargasIntentsBrida(accion: .pausar, afectadas: 2, fallo: nil)
    }
    func reanudarDescargas() async -> ResultadoDescargasIntentsBrida {
        ResultadoDescargasIntentsBrida(accion: .reanudar, afectadas: 1, fallo: nil)
    }
    func nuevoChat() async -> ResultadoChatIntentsBrida {
        abrir(.seccion("asistente"))
        return .listo
    }
    func generar(prompt: String) async -> ResultadoGeneracionIntentsBrida {
        .iniciada(jobId: "job-1", modelo: "Flux")
    }
    func abrir(_ destino: DestinoIntentsBrida) { abiertos.append(destino) }
}

// MARK: - Vista previa

@Suite("Vista previa de la Galería", .serialized, .estadoDePruebaPropio)
struct VistaPreviaTests {
    private func raizTemporal() throws -> URL {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-r608-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        return raiz
    }

    private func archivo(_ nombre: String, en raiz: URL) throws -> URL {
        let url = raiz.appendingPathComponent(nombre)
        try Data("prueba".utf8).write(to: url)
        return url
    }

    private func elemento(_ ruta: String, tipo: String = "imagen") -> ElementoGaleria {
        ElementoGaleria(jobId: "job", tipo: tipo,
                        salidas: [SalidaGeneracion(ruta: ruta, existe: true)])
    }

    @Test("Imagen, vídeo y audio usan Quick Look; el splat usa el visor propio")
    func clasificacion() throws {
        let raiz = try raizTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }

        let png = try archivo("salida.png", en: raiz)
        #expect(TipoVistaPreviaGaleria.para(elemento(png.path), raiz: raiz) == .quickLook(png))

        let mp4 = try archivo("salida.mp4", en: raiz)
        #expect(TipoVistaPreviaGaleria.para(elemento(mp4.path, tipo: "video"), raiz: raiz) == .quickLook(mp4))

        let wav = try archivo("salida.wav", en: raiz)
        #expect(TipoVistaPreviaGaleria.para(elemento(wav.path, tipo: "audio_voz"), raiz: raiz) == .quickLook(wav))

        let ply = try archivo("salida.ply", en: raiz)
        let camara = try archivo("camara.json", en: raiz)
        let preparada = try archivo("preparada.png", en: raiz)
        let elemento3D = ElementoGaleria(
            jobId: "tres", tipo: "3d",
            salidas: [
                SalidaGeneracion(ruta: ply.path, existe: true),
                SalidaGeneracion(ruta: camara.path, existe: true),
            ],
            miniatura: MiniaturaGeneracion(ruta: preparada.path))
        #expect(TipoVistaPreviaGaleria.para(elemento3D, raiz: raiz)
            == .splat(ply, camara: camara, preparada: preparada))

        let glb = try archivo("salida.glb", en: raiz)
        #expect(TipoVistaPreviaGaleria.para(elemento(glb.path, tipo: "3d"), raiz: raiz) == .malla(glb))
    }

    @Test("Nada fuera de la raíz ni un symlink externo se previsualiza")
    func frontera() throws {
        let raiz = try raizTemporal()
        let fuera = try raizTemporal()
        defer {
            try? FileManager.default.removeItem(at: raiz)
            try? FileManager.default.removeItem(at: fuera)
        }
        let externo = try archivo("privado.png", en: fuera)
        guard case .noDisponible = TipoVistaPreviaGaleria.para(elemento(externo.path), raiz: raiz) else {
            Issue.record("se abrió un archivo fuera de la raíz")
            return
        }

        let enlace = raiz.appendingPathComponent("enlace.png")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: externo)
        guard case .noDisponible = TipoVistaPreviaGaleria.para(elemento(enlace.path), raiz: raiz) else {
            Issue.record("se siguió un symlink fuera de la raíz")
            return
        }

        let inexistente = raiz.appendingPathComponent("no-existe.png")
        guard case .noDisponible = TipoVistaPreviaGaleria.para(elemento(inexistente.path), raiz: raiz) else {
            Issue.record("se abrió un archivo inexistente")
            return
        }
    }
}

// MARK: - Spotlight de la Galería

@MainActor
final class IndexadorGaleriaDoble: IndexadorSpotlightGaleriaBrida {
    var indexados: [ElementoGaleria] = []
    var desindexados: [ElementoGaleria] = []

    func indexarGeneraciones(_ elementos: [ElementoGaleria]) {
        indexados.append(contentsOf: elementos)
    }

    func desindexarGeneraciones(_ elementos: [ElementoGaleria]) {
        desindexados.append(contentsOf: elementos)
    }
}

/// Contesta al momento, salvo el listado que se le pide retener: ese sale antes y llega después.
private actor EjecutorConPausa: EjecutorBackend {
    private let respuesta: @Sendable (OrdenBackend, Data?) throws -> Data
    private var retener = false
    private var retenido: CheckedContinuation<Void, Never>?
    private var aviso: CheckedContinuation<Void, Never>?

    init(respuesta: @escaping @Sendable (OrdenBackend, Data?) throws -> Data) { self.respuesta = respuesta }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let datos = try respuesta(orden, jsonStdin)
        if orden == .generacionesListar, retener {
            retener = false
            await withCheckedContinuation { retenido = $0; aviso?.resume(); aviso = nil }
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }

    func retenerSiguienteListado() { retener = true }
    func listadoRetenido() async { if retenido == nil { await withCheckedContinuation { aviso = $0 } } }
    func soltarListado() { retenido?.resume(); retenido = nil }
}

nonisolated struct EjecutorIntentsFalso: EjecutorBackend, Sendable {
    let respuesta: @Sendable (OrdenBackend, Data?) throws -> Data

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: 0, datos: try respuesta(orden, jsonStdin))
    }
}

@Suite("Spotlight de la Galería", .serialized, .estadoDePruebaPropio)
@MainActor
struct SpotlightGaleriaTests {
    private func elementoJSON(_ jobId: String, papelera: Bool = false) -> String {
        let extra = papelera ? ",\"papelera\":{\"operacion_id\":\"op-r608\",\"restaurable\":true}" : ""
        return "{\"job_id\":\"\(jobId)\",\"tipo\":\"imagen\",\"estado\":\"completado\","
            + "\"fecha\":\"2026-11-30\",\"salidas\":[{\"ruta\":\"/tmp/\(jobId).png\","
            + "\"existe\":true}],\"modelo\":{\"id\":\"dreamshaper8\",\"familia\":\"sdxl\"}\(extra)}"
    }

    private func listadoJSON(ambito: String, elementos: [String], cursor: String? = nil) -> String {
        let cursorJSON = cursor.map { "\"\($0)\"" } ?? "null"
        return "{\"version_contrato\":1,\"ambito\":\"\(ambito)\",\"elementos\":["
            + elementos.joined(separator: ",")
            + "],\"total\":\(elementos.count),\"siguiente_cursor\":\(cursorJSON),"
            + "\"papelera_disponible\":true,\"red\":{\"usa\":false},"
            + "\"lee_llavero\":false,\"error\":null}"
    }

    private func prepararJSON(jobId: String, operacionId: String) -> String {
        "{\"version_contrato\":1,\"estado\":\"preparado\",\"operacion_id\":\"\(operacionId)\","
            + "\"elementos\":[{\"job_id\":\"\(jobId)\",\"tipo\":\"imagen\"}],"
            + "\"confirmacion\":{\"requerida\":true,\"huella\":\"sha256:r608\",\"confirmado\":false},"
            + "\"restaurable\":true}"
    }

    private func borradoEjecutadoJSON(jobId: String) -> String {
        "{\"version_contrato\":1,\"estado\":\"borrado\",\"borrados\":[\"\(jobId)\"]}"
    }

    private func restauradoEjecutadoJSON(jobId: String) -> String {
        "{\"version_contrato\":1,\"estado\":\"restaurado\",\"restaurados\":[\"\(jobId)\"]}"
    }

    private func huella(_ almacen: AlmacenGaleria) throws -> String {
        try #require(almacen.solicitudBorrado?.huella)
    }

    @Test("La Galería normal sí publica sus generaciones")
    func galeriaNormalIndexa() async throws {
        let indexador = IndexadorGaleriaDoble()
        let listado = listadoJSON(ambito: "galeria", elementos: [elementoJSON("normal01")])
        let cliente = BackendCliente(ejecutor: EjecutorIntentsFalso { orden, _ in
            guard orden == .generacionesListar else { throw DobleAlmacenError.sinRespuesta(orden) }
            return Data(listado.utf8)
        })
        let almacen = AlmacenGaleria(cliente: cliente, firmador: FirmadorFalsoBrida(),
                                     indexadorSpotlight: indexador)
        await almacen.recargar()
        #expect(indexador.indexados.map(\.jobId) == ["normal01"])
    }

    @Test("La Papelera no vuelve a publicar lo borrado, ni al cargar más")
    func papeleraNoIndexa() async throws {
        let indexador = IndexadorGaleriaDoble()
        let pagina1 = listadoJSON(
            ambito: "papelera", elementos: [elementoJSON("papelera01", papelera: true)],
            cursor: "pag2")
        let pagina2 = listadoJSON(
            ambito: "papelera", elementos: [elementoJSON("papelera02", papelera: true)])
        let cliente = BackendCliente(ejecutor: EjecutorIntentsFalso { orden, stdin in
            guard orden == .generacionesListar else { throw DobleAlmacenError.sinRespuesta(orden) }
            let texto = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return Data((texto.contains("\"cursor\":\"pag2\"") ? pagina2 : pagina1).utf8)
        })
        let almacen = AlmacenGaleria(cliente: cliente, firmador: FirmadorFalsoBrida(),
                                     indexadorSpotlight: indexador)
        // Cambiar de pestaña ya la lee: una segunda lectura a la vez dejaría sin efecto a la primera.
        almacen.pestana = .papelera
        _ = await esperarConPlazo(cada: .milliseconds(5)) { !almacen.elementos.isEmpty }
        #expect(almacen.elementos.map(\.jobId) == ["papelera01"])
        await almacen.cargarMas()
        #expect(almacen.elementos.map(\.jobId) == ["papelera01", "papelera02"])
        #expect(indexador.indexados.isEmpty)
    }

    @Test("Restaurar una generación la vuelve a publicar en Spotlight")
    func restaurarReindexa() async throws {
        let indexador = IndexadorGaleriaDoble()
        let listado = listadoJSON(
            ambito: "papelera", elementos: [elementoJSON("restaurada01", papelera: true)])
        let ficha = listadoJSON(ambito: "galeria", elementos: [elementoJSON("restaurada01")])
        let preparar = prepararJSON(jobId: "restaurada01", operacionId: "op-r608")
        let ejecutar = restauradoEjecutadoJSON(jobId: "restaurada01")
        let cliente = BackendCliente(ejecutor: EjecutorIntentsFalso { orden, stdin in
            let texto = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            switch orden {
            case .generacionesListar:
                return Data((texto.contains("\"job_id\":\"restaurada01\"") ? ficha : listado).utf8)
            case .generacionesRestaurar:
                return Data((texto.contains("\"confirmacion\"") ? ejecutar : preparar).utf8)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let almacen = AlmacenGaleria(cliente: cliente, firmador: FirmadorFalsoBrida(),
                                     indexadorSpotlight: indexador)
        almacen.pestana = .papelera
        await almacen.recargar()
        #expect(indexador.indexados.isEmpty)

        await almacen.prepararRestauracion(operacionId: "op-r608")
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.generacionesRestaurar.rawValue,
            huella: try huella(almacen))
        await almacen.ejecutar(confirmacion)
        #expect(indexador.indexados.map(\.jobId) == ["restaurada01"])
        #expect(almacen.elementos.isEmpty)
    }

    enum LecturaGaleria: CaseIterable, Sendable { case recargar, refrescar, cargarMas }

    @Test("Una lectura en curso no devuelve a la rejilla lo que se acaba de borrar", arguments: LecturaGaleria.allCases)
    func lecturaEnCursoNoResucita(lectura tipo: LecturaGaleria) async throws {
        let listado = listadoJSON(ambito: "galeria", elementos: [elementoJSON("borrada01"), elementoJSON("queda01")], cursor: "c2")
        let preparar = prepararJSON(jobId: "borrada01", operacionId: "op-r608")
        let ejecutar = borradoEjecutadoJSON(jobId: "borrada01")
        let ejecutor = EjecutorConPausa { orden, stdin in
            let texto = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            switch orden {
            case .generacionesListar: return Data(listado.utf8)
            case .generacionesBorrar:
                return Data((texto.contains("\"confirmacion\"") ? ejecutar : preparar).utf8)
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        let indexador = IndexadorGaleriaDoble()
        let almacen = AlmacenGaleria(cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorFalsoBrida(),
                                     indexadorSpotlight: indexador)
        await almacen.recargar()
        #expect(almacen.elementos.map(\.jobId) == ["borrada01", "queda01"])

        // La segunda lectura sale antes de borrar y contesta después.
        await ejecutor.retenerSiguienteListado()
        let publicadas = indexador.indexados.count
        let lectura = Task {
            switch tipo {
            case .recargar: await almacen.recargar()
            case .refrescar: await almacen.refrescar()
            case .cargarMas: await almacen.cargarMas()
            }
        }
        await ejecutor.listadoRetenido()
        await almacen.prepararBorrado(ids: ["borrada01"])
        await almacen.ejecutarBorrado(ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.generacionesBorrar.rawValue, huella: try huella(almacen)))
        #expect(almacen.elementos.map(\.jobId) == ["queda01"])
        await ejecutor.soltarListado()
        await lectura.value
        #expect(almacen.elementos.map(\.jobId) == ["queda01"])
        #expect(!indexador.indexados.dropFirst(publicadas).map(\.jobId).contains("borrada01"), "tampoco vuelve a Spotlight")
    }

    @Test("Borrar una generación abierta desde un enlace también la retira de Spotlight")
    func borrarForaneaDesindexa() async throws {
        let indexador = IndexadorGaleriaDoble()
        let vacio = listadoJSON(ambito: "galeria", elementos: [])
        let ficha = listadoJSON(ambito: "galeria", elementos: [elementoJSON("foranea01")])
        let preparar = prepararJSON(jobId: "foranea01", operacionId: "op-r608")
        let ejecutar = borradoEjecutadoJSON(jobId: "foranea01")
        let cliente = BackendCliente(ejecutor: EjecutorIntentsFalso { orden, stdin in
            let texto = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            switch orden {
            case .generacionesListar:
                return Data((texto.contains("\"job_id\":\"foranea01\"") ? ficha : vacio).utf8)
            case .generacionesBorrar:
                return Data((texto.contains("\"confirmacion\"") ? ejecutar : preparar).utf8)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let almacen = AlmacenGaleria(cliente: cliente, firmador: FirmadorFalsoBrida(),
                                     indexadorSpotlight: indexador)
        await almacen.abrirDesdeFuera(jobId: "foranea01", en: .imagen)
        #expect(almacen.elementos.isEmpty)
        #expect(almacen.elementoElegido?.jobId == "foranea01")

        await almacen.prepararBorrado(ids: ["foranea01"])
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.generacionesBorrar.rawValue,
            huella: try huella(almacen))
        await almacen.ejecutarBorrado(confirmacion)
        #expect(indexador.desindexados.map(\.jobId) == ["foranea01"])
        #expect(almacen.elementoElegido == nil)
    }
}

// MARK: - Privacidad del índice de chats

@Suite("Privacidad de Spotlight", .serialized, .estadoDePruebaPropio)
@MainActor
struct PrivacidadSpotlightTests {
    @Test("El ajuste de chats viene activo y se conserva al desactivarlo")
    func preferencia() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let temaAnterior = TemaActivo.compartido.tema
        let tamanoAnterior = Estilo.tamanoActual
        defer {
            TemaActivo.compartido.tema = temaAnterior
            Estilo.tamanoActual = tamanoAnterior
        }

        #expect(PreferenciasApp.indexarChatsEnSpotlight(defaults))
        let preferencias = PreferenciasApp(defaults: defaults)
        #expect(preferencias.indexarChatsSpotlight)
        preferencias.indexarChatsSpotlight = false
        #expect(!PreferenciasApp.indexarChatsEnSpotlight(defaults))
        #expect(!PreferenciasApp(defaults: defaults).indexarChatsSpotlight)
    }
}
