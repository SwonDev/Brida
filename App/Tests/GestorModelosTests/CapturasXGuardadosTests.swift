import AppKit
import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

/// La lista de guardados de X y una ficha abierta. Las capturas, solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Capturas de lo guardado de X", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasXGuardadosTests {
    nonisolated private static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]
    nonisolated private static let momento = Date(timeIntervalSince1970: 1_797_238_800)
    nonisolated private static let imagen = URL(string: "https://pbs.twimg.com/media/prueba-brida?format=jpg&name=small")!

    private struct SinRed: TransporteInvestigadorX {
        func obtener(_ url: URL) async throws -> RespuestaInvestigadorX {
            guard url.path.contains("Clip-9B") else { return RespuestaInvestigadorX(datos: Data(), codigo: 404, urlFinal: url) }
            let ficha = #"{"id":"org-prueba/Clip-9B","tags":["license:apache-2.0","mlx"],"lastModified":"2026-12-01T10:00:00Z"}"#
            return RespuestaInvestigadorX(datos: Data(ficha.utf8), codigo: 200, urlFinal: url)
        }
    }

    private static func publicacion(_ n: Int, _ autor: String, _ texto: String, conImagen: Bool = false) -> CapturaX {
        CapturaX(raiz: PublicacionX(usuario: autor, identificador: "\(n)", urlCanonica: "https://x.com/\(autor)/status/\(n)", texto: texto,
                                    fecha: momento.addingTimeInterval(-86_400), medios: conImagen ? [imagen] : [], enlaces: []),
                 respuestas: [], paginaOrigen: "https://x.com", versionSelectores: "prueba")
    }

    /// Contesta a cualquier imagen con un degradado propio, sin salir a la red.
    private nonisolated final class ImagenPropia: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            guard let url = request.url, let png = Self.degradado,
                  let respuesta = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"]) else { return }
            client?.urlProtocol(self, didReceive: respuesta, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: png)
            client?.urlProtocolDidFinishLoading(self)
        }

        private static let degradado: Data? = {
            guard let mapa = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 320, bitsPerSample: 8, samplesPerPixel: 4,
                                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: mapa)
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: NSRect(x: 0, y: 0, width: 480, height: 320), angle: 35)
            NSGraphicsContext.restoreGraphicsState()
            return mapa.representation(using: .png, properties: [:])
        }()
    }

    private static let cargador: CargadorImagenes = {
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.protocolClasses = [ImagenPropia.self]
        return CargadorImagenes(configuracion: configuracion, disco: nil)
    }()

    private static func escena(conModelo: Bool, averiado: Bool = false) async throws -> (modelo: ModeloX, analizador: AnalizadorGuardadosX, carpeta: URL) {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("x-capturas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let almacen = AlmacenColeccionesX(archivo: carpeta.appendingPathComponent("x.json"))
        let publicaciones = [
            publicacion(1, "estudio_prueba", "Clip-9B hace vídeo de 10 segundos en un Mac con 48 GB y va con Splash. Pesos abiertos: https://huggingface.co/org-prueba/Clip-9B", conImagen: true),
            publicacion(2, "ana_prueba", "Text-to-image con la LoRA Lluvia de Neón: https://civitai.com/models/42/lluvia-de-neon", conImagen: true),
            publicacion(3, "luis_prueba", "mlx sube a 80 tok/s con la última versión. Medido tres veces en un M5."),
            publicacion(4, "marta_prueba", ""),
        ]
        for (indice, captura) in publicaciones.enumerated() {
            _ = try await almacen.guardar(captura, origen: indice == 3 ? .hojaCompartir : .botonBrida, ahora: momento.addingTimeInterval(Double(-indice) * 7_200))
        }
        let analizador = AnalizadorGuardadosX(almacen: almacen, investigador: InvestigadorX(transporte: SinRed()), generar: { _, _, prompt in
            if averiado {
                return try JSONDecoder().decode(RespuestaTextoEstudio.self, from: Data(
                    #"{"version_contrato":1,"estado":"error","error":{"codigo":"motor","mensaje":"prueba"}}"#.utf8))
            }
            let texto = prompt.contains("Clip-9B")
                ? #"{"tema":"video","resumen":"Presenta un modelo abierto que genera clips de diez segundos en un Mac con 48 GB.","entidades":[{"tipo":"modelo","nombre":"Clip-9B"},{"tipo":"motor","nombre":"Splash"}]}"#
                : #"{"tema":"imagen","resumen":"Enseña una LoRA de escenas de lluvia con luces de neón.","entidades":[{"tipo":"lora","nombre":"Lluvia de Neón"}]}"#
            let ocupado = prompt.contains("tok/s")
            let sobre: [String: Any] = ocupado
                ? ["version_contrato": 1, "estado": "error", "error": ["codigo": "sin-modelo", "mensaje": "prueba"]]
                : ["version_contrato": 1, "estado": "ok", "texto": texto]
            return try JSONDecoder().decode(RespuestaTextoEstudio.self, from: JSONSerialization.data(withJSONObject: sobre))
        }, ahora: { momento })
        if conModelo {
            analizador.modelos(ModelosEnMarcha(capturado: momento, modelos: [ModeloEnMarcha(
                id: "gemma", nombre: "Gemma", motor: "splash", memoriaGib: 20, contexto: nil, desde: nil, trabajando: false, instancias: [], puerto: 8790)]))
            await analizador.analizar()
        }
        if !averiado {
            analizador.modelos(ModelosEnMarcha(capturado: momento, modelos: []))
            await analizador.analizar()
        }
        let modelo = ModeloX(almacen: almacen)
        await modelo.cargar()
        return (modelo, analizador, carpeta)
    }

    private static func vista(_ modelo: ModeloX, _ analizador: AnalizadorGuardadosX) -> some View {
        VistaXGuardados(modelo: modelo, analizador: analizador) {}
            .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo()))
            .environment(SuperposicionesBrida())
            .environment(\.cargadorImagenes, cargador)
    }

    /// Da el paso que se le pide y se queda esperando, para fotografiar a medias.
    @MainActor
    private final class PaginaFija: PaginaMarcadoresX {
        var vaciada = false
        var fallo: String?
        var pasos: [Data] = []
        func abrirMarcadores() {}
        func paso() async -> Data? { pasos.isEmpty ? nil : pasos.removeFirst() }
        func pideEntrar() async -> Bool { false }
    }

    @Test("El navegador: una fila de mandos y X de borde a borde", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func navegador(codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            let (modelo, _, temporal) = try await Self.escena(conModelo: true)
            defer { try? FileManager.default.removeItem(at: temporal) }
            let quieto = ImportadorMarcadoresX(pagina: PaginaFija(), almacen: AlmacenColeccionesX(archivo: temporal.appendingPathComponent("n.json")),
                                               defaults: DefaultsDePrueba.nuevo())
            for (ancho, oscuro) in [(1100, true), (1100, false), (620, true)] as [(CGFloat, Bool)] {
                try await CapturasInterfazTests.fotografiar(
                    MarcoSeccion(titulo: "X") { EmptyView() } contenido: { VistaX(modelo: modelo, importador: quieto, modo: .navegador) }
                        .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo()))
                        .environment(SuperposicionesBrida())
                        .background(Estilo.fondo),
                    ancho: ancho, alto: 620, oscuro: oscuro,
                    en: salida.appending(path: "xn-\(codigo)-\(Int(ancho))-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Traer los marcadores: la sección entera y cada situación", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func marcadores(codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            let (modelo, _, temporal) = try await Self.escena(conModelo: true)
            defer { try? FileManager.default.removeItem(at: temporal) }
            let vacio = ModeloX(almacen: AlmacenColeccionesX(archivo: temporal.appendingPathComponent("vacio.json")))
            await vacio.cargar()
            let pagina = PaginaFija()
            pagina.pasos = [Data(#"{"version":"x","paginaOrigen":"https://x.com/i/bookmarks","diagnostico":{"articulos":2,"conPermalink":2},"publicaciones":[{"url":"https://x.com/a/status/91","usuario":"a","texto":"Uno"},{"url":"https://x.com/a/status/92","usuario":"a","texto":""}],"alFinal":false,"cargando":true}"#.utf8)]
            let importador = ImportadorMarcadoresX(
                pagina: pagina, almacen: AlmacenColeccionesX(archivo: temporal.appendingPathComponent("importa.json")),
                defaults: DefaultsDePrueba.nuevo(), pausa: .milliseconds(20))
            importador.empezar()
            while importador.estado != .trayendo { try await Task.sleep(for: .milliseconds(20)) }
            let quieto = ImportadorMarcadoresX(pagina: PaginaFija(), almacen: AlmacenColeccionesX(archivo: temporal.appendingPathComponent("n.json")),
                                               defaults: DefaultsDePrueba.nuevo())
            @MainActor func seccion(_ modelo: ModeloX, _ importador: ImportadorMarcadoresX) -> some View {
                VistaX(modelo: modelo, importador: importador)
                    .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo()))
                    .environment(SuperposicionesBrida())
                    .environment(\.cargadorImagenes, Self.cargador)
                    .background(Estilo.fondo)
            }
            let finales: [ImportadorMarcadoresX.Final] = [.completa, .parada, .interrumpida, .salio, .sinSesion, .vacia, .estructura, .sinRespuesta]
            for oscuro in [false, true] {
                let tono = oscuro ? "oscuro" : "claro"
                for (nombre, vista, ancho) in [("lista", seccion(modelo, quieto), 980), ("lista", seccion(modelo, quieto), 560),
                                               ("vacia", seccion(vacio, quieto), 980), ("trayendo", seccion(modelo, importador), 980)] as [(String, _, CGFloat)] {
                    try await CapturasInterfazTests.fotografiar(vista, ancho: ancho, alto: 620, oscuro: oscuro,
                                                                en: salida.appending(path: "xm-\(nombre)-\(codigo)-\(Int(ancho))-\(tono).png"))
                }
                try await CapturasInterfazTests.fotografiar(
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(finales.enumerated()), id: \.offset) { _, final in
                            let lectura = VistaImportacionX.lectura(final)
                            VStack(alignment: .leading, spacing: 4) {
                                InsigniaBrida(lectura.titulo, tono: lectura.tono)
                                if let ayuda = lectura.ayuda { Text(ayuda).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo) }
                            }
                        }
                    }.padding(24).background(Estilo.fondo), ancho: 700, alto: 640, oscuro: oscuro,
                    en: salida.appending(path: "xm-finales-\(codigo)-\(tono).png"))
            }
            importador.parar()
        }
    }

    @Test("Categorías, enlaces y el Asistente al lado", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func categoriasEnlacesYChat(codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            let temporal = FileManager.default.temporaryDirectory.appending(path: "x-cat-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporal) }
            let almacen = AlmacenColeccionesX(archivo: temporal.appending(path: "guardados.json"))
            let textos: [(String, String, [String])] = [
                ("ana_prueba", "Blood 1.2: compila el doble de rápido y trae un gestor de paquetes", ["https://github.com/anomalyco/blood"]),
                ("luis_prueba", "He escrito un servidor web en Blood en una tarde. Anomaly lo ha vuelto a hacer", ["https://github.com/luis-prueba/servidor-blood"]),
                ("marta_prueba", "Un editor de notas built with Rune, nativo y sin Electron", ["https://github.com/marta-prueba/notas-rune", "https://youtu.be/prueba"]),
                ("ana_prueba", "Guía para aprender Blood viniendo de Rust", ["https://github.com/anomalyco/blood/tree/main/docs", "https://blog.example/blood-desde-rust"]),
                ("estudio_prueba", "Clip-9B: pesos abiertos para vídeo", ["https://huggingface.co/org-prueba/Clip-9B", "https://arxiv.org/abs/2601.00001"]),
            ]
            for (n, dato) in textos.enumerated() {
                _ = try await almacen.guardar(CapturaX(
                    raiz: PublicacionX(usuario: dato.0, identificador: "\(n + 1)", urlCanonica: "https://x.com/\(dato.0)/status/\(n + 1)", texto: dato.1, fecha: nil,
                                       medios: [], enlaces: dato.2.map { EnlaceX(url: URL(string: $0)!, acortado: false) }),
                    respuestas: [], paginaOrigen: "https://x.com", versionSelectores: "prueba"), origen: .marcadorX,
                    ahora: Self.momento.addingTimeInterval(Double(-n) * 3_600))
            }
            let modelo = ModeloX(almacen: almacen, categorias: AlmacenCategoriasX(archivo: temporal.appending(path: "categorias.json")))
            await modelo.cargar()
            let analizador = AnalizadorGuardadosX(almacen: almacen, investigador: InvestigadorX(transporte: SinRed()), generar: { _, _, _ in throw CancellationError() })
            let quieto = ImportadorMarcadoresX(pagina: PaginaFija(), almacen: almacen, defaults: DefaultsDePrueba.nuevo())
            let conGuardado = DescubridorX()
            conGuardado.semillar(DescubiertoX(hallazgos: [
                .init(id: "g", clase: .repositorio, titulo: "prueba/blood-http", enlace: URL(string: "https://github.com/prueba/blood-http")!, fuente: "GitHub",
                      interes: "Blood", nuevo: false, decision: "guardado")]))
            let chat = ChatGuardadosX { AlmacenChatVLM(repositorio: DirectorioConversacionesVLM(directorio: temporal.appending(path: "chat"))) }
            chat.abrir(sobre: modelo)
            chat.almacen?.prepararCaptura(rutaImagen: nil, modelo: nil)
            chat.almacen?.modelo = "org-prueba/qwen4-35b"
            @MainActor func con(_ vista: some View) -> some View {
                vista.environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo())).environment(SuperposicionesBrida())
                    .environment(\.cargadorImagenes, Self.cargador).background(Estilo.fondo)
            }
            for oscuro in [false, true] {
                let tono = oscuro ? "oscuro" : "claro"
                for ancho in [980, 1_280] as [CGFloat] {
                    try await CapturasInterfazTests.fotografiar(con(VistaX(modelo: modelo, importador: quieto, chat: chat)), ancho: ancho, alto: 760, oscuro: oscuro,
                                                                en: salida.appending(path: "xc-chat-\(codigo)-\(Int(ancho))-\(tono).png"))
                }
                try await CapturasInterfazTests.fotografiar(con(VistaXGuardados(modelo: modelo, analizador: analizador) {}.padding(24)), ancho: 900, alto: 720,
                                                            oscuro: oscuro, en: salida.appending(path: "xc-lista-\(codigo)-\(tono).png"))
                try await CapturasInterfazTests.fotografiar(con(VistaEnlacesX(modelo: modelo, descubridor: conGuardado) { _ in }.padding(24)), ancho: 900, alto: 760, oscuro: oscuro,
                                                            en: salida.appending(path: "xc-enlaces-\(codigo)-\(tono).png"))
                try await CapturasInterfazTests.fotografiar(con(HojaCategoriasX(modelo: modelo).padding(24)), ancho: 640, alto: 360, oscuro: oscuro,
                                                            en: salida.appending(path: "xc-categorias-\(codigo)-\(tono).png"))
                try await CapturasInterfazTests.fotografiar(con(HojaCategoriasX(modelo: modelo, enEdicion: modelo.categorias[0].id).padding(24)),
                                                            ancho: 640, alto: 620, oscuro: oscuro, en: salida.appending(path: "xc-editor-\(codigo)-\(tono).png"))
            }
        }
    }

    /// Con el estilo de fábrica y con el de la suite: lo marcado, los filtros, la ficha de un repositorio y las esperas.
    @Test("La biblioteca en uso", .enabled(if: Self.carpeta != nil), arguments: [TemaBrida.brida, .vidrio])
    func enUso(tema: TemaBrida) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(.espanol)
        let anterior = TemaActivo.compartido.aspecto
        TemaActivo.compartido.aspecto = AspectoBrida(tema: tema)
        defer { TemaActivo.compartido.aspecto = anterior }
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            let temporal = FileManager.default.temporaryDirectory.appending(path: "x-uso-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporal) }
            let almacen = AlmacenColeccionesX(archivo: temporal.appending(path: "guardados.json"))
            let textos = ["Blood 1.2: compila el doble de rápido y trae un gestor de paquetes. Lo hemos medido en tres proyectos.", "Un editor de notas built with Rune, nativo",
                          "Receta de pan", "Pan de centeno", "Más pan"]
            for (n, texto) in textos.enumerated() {
                var raiz = PublicacionX(usuario: "ana_prueba", identificador: "\(n + 1)", urlCanonica: "https://x.com/ana_prueba/status/\(n + 1)", texto: texto,
                                        fecha: Self.momento, medios: n == 0 ? [Self.imagen, URL(string: "https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/v.jpg")!] : [],
                                        enlaces: n == 0 ? [EnlaceX(url: URL(string: "https://github.com/anomalyco/blood")!, acortado: false)] : [])
                if n == 0 { raiz.cita = CitaX(url: "https://x.com/anomaly_prueba/status/99", texto: "Hoy sale la 1.2, con el gestor de paquetes que nos pedíais.") }
                _ = try await almacen.guardarLote([CapturaX(raiz: raiz, respuestas: [], paginaOrigen: "https://x.com", versionSelectores: "prueba")], origen: .marcadorX,
                                                  ahora: Self.momento.addingTimeInterval(Double(-n)))
            }
            var primera = try #require(try await almacen.todos().first { $0.raiz.identificador == "1" })
            var ficha = FichaInvestigadaX(repositorio: DatoInvestigadoX(instante: "2026-12-14T09:00:00Z", valor: "anomalyco/blood", fuente: "https://github.com/anomalyco/blood"),
                                          licenciaSpdx: DatoInvestigadoX(instante: "2026-12-14T09:00:00Z", valor: "MIT", fuente: "https://github.com/anomalyco/blood"))
            (ficha.descripcion, ficha.estrellas, ficha.lenguaje) = ("Un lenguaje de programación compilado, pequeño y rápido.", 12_430, "Zig")
            var marcador = MarcadorBridaX.nuevo(ahora: Self.momento)
            marcador.investigacion = .completa
            marcador.tema = .codigo
            marcador.favorita = true
            marcador.nota = "Probar el gestor de paquetes en el proyecto del servidor."
            marcador.entidades = [EntidadX(tipo: .herramienta, nombre: "Blood", canonicalId: "anomalyco/blood", urlsFuente: ["https://github.com/anomalyco/blood"],
                                           evidencia: [EvidenciaX(texto: "Blood 1.2: compila el doble de rápido", url: primera.raiz.urlCanonica)],
                                           confianza: 1, investigacion: ficha)]
            primera.marcador = marcador
            try await almacen.marcar(primera.id, marcador)
            let modelo = ModeloX(almacen: almacen, categorias: AlmacenCategoriasX(archivo: temporal.appending(path: "categorias.json")), deshacer: PilaDeshacer())
            await modelo.cargar()
            let quieto = ImportadorMarcadoresX(pagina: PaginaFija(), almacen: almacen, defaults: DefaultsDePrueba.nuevo())
            let analizador = AnalizadorGuardadosX(almacen: almacen, investigador: InvestigadorX(transporte: SinRed()), generar: { _, _, _ in throw CancellationError() })
            let nombre = tema.rawValue
            @MainActor func foto(_ vista: some View, _ que: String, _ ancho: CGFloat, _ alto: CGFloat) async throws {
                for oscuro in [false, true] {
                    try await CapturasInterfazTests.fotografiar(
                        vista.environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo())).environment(SuperposicionesBrida())
                            .environment(\.cargadorImagenes, Self.cargador).background(Estilo.fondo),
                        ancho: ancho, alto: alto, oscuro: oscuro, en: salida.appending(path: "xu-\(que)-\(nombre)-\(oscuro ? "oscuro" : "claro").png"))
                }
            }
            try await foto(VistaX(modelo: modelo, importador: quieto), "lista", 1_180, 760)
            try await foto(ScrollView { FiltrosPanelX(modelo: modelo) }, "filtros", 320, 900)
            modelo.seleccion = Set(modelo.elementos.prefix(2).map(\.id))
            try await foto(VistaX(modelo: modelo, importador: quieto), "marcadas", 1_180, 760)
            modelo.seleccion = []
            _ = try await almacen.contrastar(con: ["1", "2", "4", "5"])
            await modelo.cargar()
            modelo.filtros.soloFueraDeX = true
            try await foto(VistaX(modelo: modelo, importador: quieto), "fuera", 1_180, 420)
            modelo.filtros = FiltrosX()
            modelo.abrir(primera.id)
            try await foto(VistaXGuardados(modelo: modelo, analizador: analizador) {}.padding(24), "ficha", 980, 1_000)
            try await foto(VistaXGuardados(modelo: modelo, analizador: analizador) {}.padding(24), "ficha-estrecha", 600, 1_300)
            modelo.cerrarFicha()
            await modelo.quitar([modelo.elementos[1].id])
            let corta = PaginaFija()
            corta.pasos = [Data(#"{"version":"x","paginaOrigen":"https://x.com/i/bookmarks","diagnostico":{"articulos":1,"conPermalink":1},"publicaciones":[{"url":"https://x.com/a/status/91","usuario":"a","texto":"Uno"}],"alFinal":false,"cargando":true}"#.utf8)]
            let esperando = ImportadorMarcadoresX(pagina: corta, almacen: AlmacenColeccionesX(archivo: temporal.appending(path: "otro.json")),
                                                  defaults: DefaultsDePrueba.nuevo(), pausa: .milliseconds(5), plazo: .milliseconds(200))
            esperando.empezar()
            while true { if case .esperando = esperando.estado { break }; try await Task.sleep(for: .milliseconds(20)) }
            try await foto(VistaX(modelo: modelo, importador: esperando), "esperando", 980, 620)
            esperando.parar()
        }
    }

    @Test("Descubrir: novedades, resultados de X, un perfil y cada espera", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func descubrir(codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        let anterior = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = anterior }
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            let temporal = FileManager.default.temporaryDirectory.appending(path: "x-desc-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporal) }
            let almacen = AlmacenColeccionesX(archivo: temporal.appending(path: "guardados.json"))
            _ = try await almacen.guardarLote([Self.publicacion(31, "ana_prueba", "Ya guardada")], origen: .marcadorX)
            let modelo = ModeloX(almacen: almacen, categorias: AlmacenCategoriasX(archivo: temporal.appending(path: "categorias.json")), deshacer: PilaDeshacer())
            await modelo.cargar()
            func h(_ id: String, _ clase: DescubiertoX.Clase, _ titulo: String, _ descripcion: String?, _ fuente: String, _ interes: String,
                   _ datos: DescubiertoX.Datos? = nil, nuevo: Bool = false, decision: String? = nil) -> DescubiertoX.Hallazgo {
                .init(id: id, clase: clase, titulo: titulo, descripcion: descripcion, enlace: URL(string: "https://example.com/\(id)")!, fuente: fuente,
                      fecha: "2026-12-14T09:00:00Z", datos: datos, interes: interes, nuevo: nuevo, decision: decision)
            }
            let intereses = ["Blood", "Rune", "Rust", "MLX", "Agentes"].enumerated().map { DescubiertoX.Interes(nombre: $1, peso: 1 - Double($0) * 0.15, fijado: $0 < 2) }
            let novedades = DescubiertoX(actualizado: "2026-12-14T09:00:00Z", intereses: intereses, silenciados: ["Cripto"], hallazgos: [
                h("a", .repositorio, "prueba/blood-http", "Servidor web pequeño escrito en Blood, con rutas, plantillas y pruebas.", "GitHub", "Blood",
                  .init(estrellas: 1_240, lenguaje: "Blood"), nuevo: true),
                h("b", .noticia, "Blood 1.3 trae macros y un depurador", nil, "Hacker News", "Blood", nuevo: true),
                h("c", .repositorio, "prueba/rune-graficas", "Componentes de gráficas para Rune.", "GitHub", "Rune", .init(estrellas: 88, lenguaje: "Rust")),
                h("d", .modelo, "org-prueba/Coder-30B-MLX", "Modelo de código cuantizado para Mac.", "Hugging Face", "MLX", .init(descargas: 15_300)),
                h("e", .articulo, "Compilar lenguajes pequeños con pasadas incrementales y un nombre de artículo muy largo que ocupa bastante más de una línea entera en la lista", "Propone recompilar solo lo que cambia.", "arXiv", "Rust", decision: "guardado"),
            ], sinRespuesta: ["Hacker News"])
            @MainActor func leida(_ n: Int, _ autor: String, _ texto: String, imagen: Bool = false) -> PublicacionLeidaX {
                PublicacionLeidaX(captura: Self.publicacion(n, autor, texto, conImagen: imagen).raiz, cifras: CifrasX(respuestas: 12, reposts: 340, meGusta: 2_150, vistas: 98_400))
            }
            let perfil = try #require(PerfilX(datos: Data(#"{"usuario":"ana_prueba","nombre":"Ana Prueba","biografia":"Compiladores y lenguajes pequeños. Mantengo un gestor de paquetes para Blood.","lugar":"Vigo","siguiendo":"312","seguidores":"12,4 mil","enlace":"https://ana.example","foto":"https://pbs.twimg.com/profile_images/1/a.jpg"}"#.utf8)))
            let lectura = LecturaX(perfil: perfil, publicaciones: [
                leida(32, "ana_prueba", "Blood 1.3 ya está en beta. Lo más útil: el depurador enseña cada paso de una macro.", imagen: true), leida(31, "ana_prueba", "Ya guardada"),
                leida(33, "ana_prueba", "Hilo: cómo he pasado un servidor de Rust a Blood en un fin de semana, con lo que ha salido bien y lo que no.")])
            let quieto = ImportadorMarcadoresX(pagina: PaginaFija(), almacen: almacen, defaults: DefaultsDePrueba.nuevo())
            let escenas: [(String, DescubiertoX?, DescubridorX.Busqueda, String)] = [
                ("novedades", novedades, .ninguna, ""), ("sin-intereses", DescubiertoX(), .ninguna, ""), ("apagado", DescubiertoX(activo: false, intereses: intereses), .ninguna, ""),
                ("resultados", novedades, .leida(.buscar("blood", recientes: true), LecturaX(publicaciones: lectura.publicaciones)), "blood"),
                ("perfil", novedades, .leida(.publicaciones("ana_prueba"), lectura), "@ana_prueba"),
                ("leyendo", novedades, .leyendo(.buscar("blood", recientes: true)), "blood"), ("sin-sesion", novedades, .fallo(.buscar("blood", recientes: true), .sinSesion), "blood"),
                ("sin-resultados", novedades, .fallo(.buscar("blood", recientes: true), .vacia), "blood"),
            ]
            for tema in codigo == "es" ? [TemaBrida.brida, .vidrio] : [.brida] {
                TemaActivo.compartido.aspecto = AspectoBrida(tema: tema)
                for (nombre, novedades, busqueda, texto) in escenas where codigo == "es" || ["novedades", "perfil"].contains(nombre) {
                    let servicio = DescubridorX.Servicio(ver: { novedades ?? DescubiertoX() }, buscar: { novedades ?? DescubiertoX() }, decidir: { _ in novedades ?? DescubiertoX() })
                    let descubridor = DescubridorX(servicio: servicio, deshacer: PilaDeshacer())
                    descubridor.semillar(novedades, busqueda: busqueda, texto: texto)
                    for (oscuro, ancho) in [(false, 1_180), (true, 1_180), (true, 620)] as [(Bool, CGFloat)] where ancho > 1_000 || nombre == "novedades" || nombre == "perfil" {
                        try await CapturasInterfazTests.fotografiar(
                            VistaX(modelo: modelo, importador: quieto, descubridor: descubridor, modo: .descubrir)
                                .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo())).environment(SuperposicionesBrida())
                                .environment(\.cargadorImagenes, Self.cargador).background(Estilo.fondo),
                            ancho: ancho, alto: 860, oscuro: oscuro,
                            en: salida.appending(path: "xd-\(nombre)-\(codigo)-\(tema.rawValue)-\(Int(ancho))-\(oscuro ? "oscuro" : "claro").png"))
                    }
                    if nombre == "novedades" {
                        for oscuro in [false, true] {
                            try await CapturasInterfazTests.fotografiar(HojaInteresesX(descubridor: descubridor) {}.padding(24).environment(SuperposicionesBrida()).background(Estilo.fondo),
                                                                        ancho: 520, alto: 640, oscuro: oscuro, en: salida.appending(path: "xd-intereses-\(codigo)-\(tema.rawValue)-\(oscuro ? "oscuro" : "claro").png"))
                        }
                    }
                }
            }
        }
    }

    @Test("Capturas", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturar(codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            let (modelo, analizador, temporal) = try await Self.escena(conModelo: true)
            let pendiente = try await Self.escena(conModelo: false)
            let averiada = try await Self.escena(conModelo: true, averiado: true)
            averiada.modelo.abrir(try #require(averiada.modelo.elementos.first { $0.raiz.identificador == "1" }).id)
            for oscuro in [false, true] {
                let tono = oscuro ? "oscuro" : "claro"
                modelo.cerrarFicha()
                for ancho in [620, 980] as [CGFloat] {
                    try await CapturasInterfazTests.fotografiar(
                        Self.vista(modelo, analizador).padding(24).background(Estilo.fondo), ancho: ancho, alto: 760, oscuro: oscuro,
                        en: salida.appending(path: "x-lista-\(codigo)-\(Int(ancho))-\(tono).png"))
                }
                modelo.abrir(try #require(modelo.elementos.first { $0.raiz.identificador == "1" }).id)
                try await CapturasInterfazTests.fotografiar(
                    Self.vista(modelo, analizador).padding(24).background(Estilo.fondo), ancho: 980, alto: 1_200, oscuro: oscuro,
                    en: salida.appending(path: "x-ficha-\(codigo)-\(tono).png"))
                try await CapturasInterfazTests.fotografiar(
                    Self.vista(pendiente.modelo, pendiente.analizador).padding(24).background(Estilo.fondo), ancho: 820, alto: 760, oscuro: oscuro,
                    en: salida.appending(path: "x-pendientes-\(codigo)-\(tono).png"))
                try await CapturasInterfazTests.fotografiar(
                    Self.vista(averiada.modelo, averiada.analizador).padding(24).background(Estilo.fondo), ancho: 820, alto: 1_000, oscuro: oscuro,
                    en: salida.appending(path: "x-averiado-\(codigo)-\(tono).png"))
            }
            for oscuro in [false, true] {
                let tono = oscuro ? "oscuro" : "claro"
                let sinLector = AlmacenNovedadesX(cliente: BackendCliente(ejecutor: SinLectorDeX()))
                try await CapturasInterfazTests.fotografiar(
                    VStack(alignment: .leading, spacing: 24) {
                        BandaRelacion(texto: TextosZona02c.t("shell.relacionado-con", "Presenta un modelo abierto que genera clips de diez segundos."), alQuitar: {}) {
                            Button(TextosZona02e.t("x.volver-al-guardado")) {}
                        }
                        VistaNovedadesX(almacen: sinLector)
                    }
                    .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo())).environment(SuperposicionesBrida())
                    .padding(24).background(Estilo.fondo), ancho: 820, alto: 520, oscuro: oscuro,
                    en: salida.appending(path: "x-volver-y-sin-lector-\(codigo)-\(tono).png"))
            }
            try FileManager.default.removeItem(at: temporal)
            try FileManager.default.removeItem(at: pendiente.carpeta)
            try FileManager.default.removeItem(at: averiada.carpeta)
        }
    }
}

/// El servicio cuando no hay con qué leer X.
struct SinLectorDeX: EjecutorBackend {
    static let mensaje = "Para leer las novedades de X, abre Brida y entra en X. Para guardar una publicación no hace falta: compártela con Brida desde el menú Compartir o guárdala desde la sección X."

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let entera = try respuestaFixture(orden, "novedades_x").get()
        var datos = try #require(try JSONSerialization.jsonObject(with: entera.datos) as? [String: Any])
        datos["estado"] = "no_disponible"
        datos["error"] = ["codigo": "no_disponible", "mensaje": Self.mensaje]
        datos["items"] = [Any]()
        return RespuestaRunner(orden: orden, codigoSalida: 1, datos: try JSONSerialization.data(withJSONObject: datos))
    }
}
