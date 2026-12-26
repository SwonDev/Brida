//
//  ChatEscribirPrimeroTests.swift — la conversación vacía: el cuadro, los ejemplos y lo que queda encima
//
//  Con BRIDA_CAPTURAS_CHAT=<carpeta> fotografía además el chat dentro de la ventana, en cada estado,
//  ancho, idioma y apariencia. Nada llama al backend ni a un modelo.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Transporte y servicio de muestra: el modelo está encendido o se queda cargando, y responde lo que se le diga.
nonisolated final class ChatDeMuestra: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    let encendido: Bool
    let eventos: [EventoChatVLM]
    /// Deja la respuesta abierta tras sus eventos.
    let abierto: Bool
    private(set) var solicitudes: [SolicitudChatVLM] = []
    private var continuacion: AsyncThrowingStream<EventoChatVLM, Error>.Continuation?

    static let modelo = "Qwen/Qwen3.5-9B"
    static let fin = EventoChatVLM.fin(.init(texto: nil, razonamiento: nil, truncado: false, modelo: nil))

    init(encendido: Bool = true, eventos: [EventoChatVLM] = [.texto("Hecho."), fin], abierto: Bool = false) {
        self.encendido = encendido
        self.eventos = eventos
        self.abierto = abierto
    }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        solicitudes.append(solicitud)
        return AsyncThrowingStream { continuacion in
            self.continuacion = continuacion
            for evento in eventos { continuacion.yield(evento) }
            if !abierto { continuacion.finish() }
        }
    }

    func detener() async { continuacion?.finish(throwing: CancellationError()) }
    /// Lo que faltaba de una respuesta abierta.
    func terminar(_ resto: [EventoChatVLM]) {
        for evento in resto { continuacion?.yield(evento) }
        continuacion?.finish()
    }
    /// Algo que pasa mientras se pregunta por el servicio.
    var alConsultarEstado: (@Sendable () async -> Void)?
    func estadoServicio() async throws -> EstadoServicioVLM {
        await alConsultarEstado?()
        try Task.checkCancellation()   // como el de verdad: si quien pregunta se ha ido, la lectura se corta
        return try estado()
    }
    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        try await Task.sleep(for: .seconds(3_600))   // más que la prueba: el modelo sigue cargando
        return try estado()
    }
    private(set) var paradas = 0
    func pararServicio() async throws -> EstadoServicioVLM {
        paradas += 1
        return try estado()
    }

    private func estado() throws -> EstadoServicioVLM {
        let json = """
        {"version_contrato":1,"estado":"\(encendido ? "activo" : "parado")","modelo":\(encendido ? "\"\(Self.modelo)\"" : "null"),
         "url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"muestra","guarda_contenido":false,
         "modelos":[{"id":"\(Self.modelo)","nombre":"Qwen3.5 9B"},{"id":"google/gemma-4-12b","nombre":"Gemma 4 12B"}]}
        """
        return try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(json.utf8))
    }
}

@Suite("Chat · escribir es lo primero", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ChatEscribirPrimeroTests {
    fileprivate static func almacen(_ muestra: ChatDeMuestra = ChatDeMuestra(),
                                buscador: BuscadorDeMuestra = BuscadorDeMuestra(activa: false),
                                deSerie: HarnessChat? = nil, aptos: [HarnessChat] = [.omp],
                                servidos: [String] = [ChatDeMuestra.modelo]) async -> AlmacenChatVLM {
        let almacen = AlmacenChatVLM(transporte: muestra,
                                     repositorio: AsistenteSinModeloPorDefectoTests.RepositorioMemoria(),
                                     harnessesAptos: aptos, modoDeSerie: { deSerie }, transporteHarness: muestra, modelosHarness: servidos,
                                     buscadorInternet: buscador, pararControlMac: {}, centro: NotificationCenter())
        await almacen.cargar()
        almacen.modelo = ChatDeMuestra.modelo
        return almacen
    }

    /// Lo que contesta el servidor de herramientas al pedir permiso para cambiar un prompt guardado.
    fileprivate static func peticion(lineas: Int) throws -> [EventoChatVLM] {
        let texto = (1...lineas).map { "\($0). Escribe el paso con una frase clara" }.joined(separator: "\n")
        let confirmacion: [String: Any] = [
            "id": "p1", "herramienta": "personal_prompt", "huella": String(repeating: "a", count: 64),
            "expira_ms": 1_900_000_000_000, "nivel": "potencialmente_destructiva",
            "impacto": "Pasos\n\nAhora:\nTexto: Hazlo\n\nQuedará:\nTexto: \(texto)\nÚltima línea"]
        let json = try JSONSerialization.data(withJSONObject: ["estado": "pendiente_confirmacion", "confirmacion": confirmacion])
        return [.llamadaHerramienta(nombre: "mcp__brida_personal_prompt", argumentos: "{}"),
                .resultadoHerramienta(nombre: "mcp__brida_personal_prompt", resultado: String(decoding: json, as: UTF8.self)),
                .texto("Te lo enseño antes de cambiarlo."), ChatDeMuestra.fin]
    }

    @Test("La tarjeta de aprobación enseña entero, línea a línea, lo que quedará guardado")
    func aprobacionEntera() async throws {
        func alto(_ lineas: Int) async throws -> CGFloat {
            let almacen = await Self.almacen(ChatDeMuestra(eventos: try Self.peticion(lineas: lineas)))
            await almacen.elegirHarness(.omp)
            almacen.texto = "Cambia el prompt Pasos"
            await almacen.enviar()
            let pendiente = try #require(almacen.confirmaciones.first)
            #expect(pendiente.impacto.hasSuffix("Última línea"))
            let vista = NSHostingController(rootView: VistaHerramientasChatVLM(almacen: almacen).frame(width: 600))
            return vista.sizeThatFits(in: CGSize(width: 600, height: CGFloat.greatestFiniteMagnitude)).height
        }
        let corta = try await alto(1), larga = try await alto(100)
        #expect(larga - corta > 99 * 14, "cada línea ocupa su sitio: ninguna se recorta")
    }

    fileprivate static func esperar(_ condicion: () -> Bool) async {
        _ = await esperarConPlazo(cada: .milliseconds(5)) { condicion() }
    }

    /// La ventana de Brida entera, fuera de pantalla, con el Asistente abierto y este chat.
    @MainActor fileprivate final class Ventana {
        let entorno: CapturasInterfazTests.Entorno
        let host: NSHostingView<AnyView>
        private let ventana: NSWindow
        private let anterior = InstanciaCompartidaChatVLM.valor

        init(_ chat: AlmacenChatVLM, ancho: CGFloat, alto: CGFloat = 800, idioma: SeleccionIdiomaApp = .espanol,
             oscuro: Bool = false) throws {
            _ = NSApplication.shared
            _ = FuentesBrida.registrar()
            entorno = CapturasInterfazTests.Entorno(
                idioma: idioma, carpeta: FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)"))
            entorno.estado.seccion = try #require(Seccion.todasPorId["asistente"])
            InstanciaCompartidaChatVLM.valor = chat
            // Estas pruebas cuentan líneas y píxeles: van con el estilo que dibuja el borde de todos los mandos.
            entorno.defaults.set(TemaBrida.brida.rawValue, forKey: PreferenciasAspecto.claveTema)
            let entorno = entorno
            let raiz = entorno.raiz { ShellView(estado: entorno.estado) }.environment(\.locale, entorno.idioma.locale)
            let marco = NSRect(x: -30_000, y: -30_000, width: ancho, height: alto)
            host = NSHostingView(rootView: AnyView(raiz.frame(width: ancho, height: alto)))
            ventana = NSWindow(contentRect: marco, styleMask: [.borderless], backing: .buffered, defer: false)
            ventana.isReleasedWhenClosed = false
            ventana.contentView = host
            ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
            ventana.orderBack(nil)
        }

        func asentar(_ milisegundos: Int = 700) async throws {
            var quedan = milisegundos / 50
            while quedan > 0 {
                quedan -= 1
                // Otra suite puede soltar archivos a la vez: su aviso es común a todas las ventanas y taparía esta.
                if EstadoSoltarBrida.compartido.aviso != nil {
                    EstadoSoltarBrida.compartido.cerrar()
                    quedan = max(quedan, 10)
                }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        func cerrar() {
            ventana.contentView = nil
            ventana.close()
            InstanciaCompartidaChatVLM.valor = anterior
            RegistroIdiomaActivo.compartido.restablecer()
        }

        var campo: CampoNativoMultilineaBrida? { Self.buscar(en: host) }
        private static func buscar(en vista: NSView) -> CampoNativoMultilineaBrida? {
            if let campo = vista as? CampoNativoMultilineaBrida { return campo }
            for hija in vista.subviews { if let campo = buscar(en: hija) { return campo } }
            return nil
        }

        var desplazables: [NSScrollView] {
            func dentro(_ vista: NSView) -> [NSScrollView] {
                (vista as? NSScrollView).map { [$0] } ?? vista.subviews.flatMap(dentro)
            }
            return dentro(host)
        }

        /// La ventana en grises, un byte por punto y el origen arriba.
        func grises() throws -> (ancho: Int, alto: Int, valores: [UInt8]) {
            let mapa = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: mapa)
            let ancho = Int(host.bounds.width), alto = Int(host.bounds.height)
            var valores = [UInt8](repeating: 0, count: ancho * alto)
            try valores.withUnsafeMutableBytes { bufer in
                let lienzo = try #require(CGContext(
                    data: bufer.baseAddress, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: ancho,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
                lienzo.interpolationQuality = .none
                lienzo.draw(try #require(mapa.cgImage), in: CGRect(x: 0, y: 0, width: ancho, height: alto))
            }
            return (ancho, alto, valores)
        }

        /// El campo con el origen arriba, como los píxeles.
        func marcoCampo() throws -> CGRect {
            let campo = try #require(campo)
            let marco = campo.convert(campo.bounds, to: nil)
            return CGRect(x: marco.minX, y: host.bounds.height - marco.maxY, width: marco.width, height: marco.height)
        }

        /// Las líneas de texto de una columna, de arriba abajo.
        func renglones(x: Range<Int>, y: Range<Int>) throws -> [ClosedRange<Int>] {
            let (ancho, _, gris) = try grises()
            var salida: [ClosedRange<Int>] = []
            for fila in y where x.contains(where: { gris[fila * ancho + $0] < 140 }) {
                if let ultima = salida.last, fila - ultima.upperBound <= 6 {
                    salida[salida.count - 1] = ultima.lowerBound...fila
                } else { salida.append(fila...fila) }
            }
            return salida
        }

        func pulsar(_ punto: CGPoint) throws {
            for tipo in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                ventana.sendEvent(try #require(NSEvent.mouseEvent(
                    with: tipo, location: NSPoint(x: punto.x, y: host.bounds.height - punto.y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: ventana.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: tipo == .leftMouseDown ? 1 : 0)))
            }
        }
    }

    /// Los botones y las pestañas son lo único con borde de control: una línea recta que empieza
    /// más abajo que el alto de un control es de otra fila.
    @Test("Encima del cuadro no hay más de una fila de mandos", arguments: [CGFloat(900), 1_100, 1_352, 1_600])
    func unaFilaDeMandos(ancho: CGFloat) async throws {
        let ventana = try Ventana(await Self.almacen(), ancho: ancho)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        let campo = try ventana.marcoCampo()
        let navegador = Int(ancho < 1_100 ? Estilo.anchoNavegadorCompacto : Estilo.anchoNavegador)
        let (columnas, _, gris) = try ventana.grises()
        var filas: [Int] = []
        // El borde del propio cuadro queda fuera: está a dos separaciones de control del campo.
        for fila in Int(Estilo.altoBarraSuperior) + 4..<Int(campo.minY - 3 * Estilo.espacioControl) {
            var seguidos = 0, mayor = 0
            for x in navegador + 4..<columnas {
                seguidos = gris[fila * columnas + x] < 150 ? seguidos + 1 : 0
                mayor = max(mayor, seguidos)
            }
            if mayor >= 28, filas.last.map({ fila - $0 > Int(Estilo.altoControl) }) ?? true { filas.append(fila) }
        }
        #expect(filas.count == 1, "filas de mandos que empiezan en \(filas)")
    }

    /// Lo que hay bajo el cuadro: qué pasará al enviar y los ejemplos.
    private static func bajoElCuadro(_ ventana: Ventana) throws -> [ClosedRange<Int>] {
        let campo = try ventana.marcoCampo()
        let bajo = Int(campo.maxY + 3 * Estilo.espacioControl + Estilo.altoControl)
        return try ventana.renglones(x: Int(campo.minX)..<Int(campo.minX) + 200, y: bajo..<Int(ventana.host.bounds.height))
    }

    @Test("Pregunta, cuadro y tres ejemplos caben en la ventana más pequeña")
    func cabeEnLaVentanaMinima() async throws {
        // Con el modelo apagado hay una línea más: «se carga al enviar».
        let ventana = try Ventana(await Self.almacen(ChatDeMuestra(encendido: false)), ancho: 900, alto: 600)
        defer { ventana.cerrar() }
        ventana.entorno.almacen.inventario.valor = []   // el de muestra lo tiene ya en memoria
        try await ventana.asentar()
        let renglones = try Self.bajoElCuadro(ventana)
        #expect(renglones.count == 4)
        #expect(try #require(renglones.last).upperBound < 600 - Int(Estilo.espacioControl))
    }

    @Test("Un ejemplo obtiene respuesta con un clic")
    func ejemploConUnClic() async throws {
        let muestra = ChatDeMuestra()
        let almacen = await Self.almacen(muestra)
        let ventana = try Ventana(almacen, ancho: 1_352)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        let renglones = try Self.bajoElCuadro(ventana)
        try #require(renglones.count == 3)
        let segundo = renglones[1]
        try ventana.pulsar(CGPoint(x: try ventana.marcoCampo().minX + 40,
                                   y: CGFloat(segundo.lowerBound + segundo.upperBound) / 2))
        await Self.esperar { almacen.conversacionActiva?.mensajes.count == 2 }
        #expect(almacen.conversacionActiva?.mensajes.map(\.texto) == [EjemplosChatVLM.textos(conHerramientas: false, creaImagenes: false)[1], "Hecho."])
        #expect(muestra.solicitudes.count == 1)
        #expect(almacen.texto.isEmpty)
    }

    /// Llegó de golpe con la ventana en segundo plano y se quedó a medias: había que bajar a mano.
    @Test("Al llegar una respuesta larga la conversación queda en el final, aunque la ventana esté detrás")
    func bajaHastaElFinal() async throws {
        let parrafos = (1...60).map { "Párrafo \($0) de la respuesta." }.joined(separator: "\n\n")
        let almacen = await Self.almacen(ChatDeMuestra(eventos: [.texto(parrafos), ChatDeMuestra.fin]), deSerie: .omp)
        let ventana = try Ventana(almacen, ancho: 1_100)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        func faltan() -> CGFloat {
            func listas(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(listas) }
            return listas(ventana.host).compactMap { lista -> CGFloat? in
                guard let alto = lista.documentView?.frame.height, alto > 900 else { return nil }
                return alto - lista.contentView.bounds.maxY
            }.max() ?? .infinity
        }
        for texto in ["Hola", "Sigue"] {
            almacen.texto = texto
            await almacen.enviar()
            let llega = await esperarConPlazo(cada: .milliseconds(50), plazo: .seconds(20)) {
                ventana.host.layoutSubtreeIfNeeded()
                return faltan() < 4
            }
            #expect(llega, "tras «\(texto)» quedan \(faltan()) puntos por debajo")
        }
    }

    @Test("Al enviar el primer mensaje el campo es el mismo: no se pierde el foco")
    func mismoCampo() async throws {
        let almacen = await Self.almacen()
        let ventana = try Ventana(almacen, ancho: 1_100)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        let antes = try #require(ventana.campo)
        let alturaVacia = antes.convert(antes.bounds, to: nil).midY
        almacen.texto = "Hola"
        await almacen.enviar()
        try await ventana.asentar()
        let despues = try #require(ventana.campo)
        #expect(antes === despues)
        #expect(despues.convert(despues.bounds, to: nil).midY < alturaVacia - 100, "con mensajes, el cuadro baja al pie")
    }

    @Test("Al abrir una conversación larga se ve lo último, no el principio")
    func abreAlFinal() async throws {
        let almacen = await Self.almacen()
        let mensajes = (1...12).flatMap { numero in [
            MensajeConversacionVLM(rol: .usuario, texto: "Pregunta \(numero)"),
            MensajeConversacionVLM(rol: .modelo, texto: String(repeating: "Una respuesta con varias líneas. ", count: 30)),
        ] }
        let larga = ConversacionVLM(modelo: ChatDeMuestra.modelo, mensajes: mensajes)
        almacen.aplicarConversacionesCapturaProyectos([larga], modeloActivo: ChatDeMuestra.modelo)
        let ventana = try Ventana(almacen, ancho: 1_100)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        almacen.abrir(larga.id)
        try await ventana.asentar()
        let hilo = try #require(ventana.desplazables.max {
            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        })
        let alto = try #require(hilo.documentView).frame.height
        #expect(alto > 1_000, "la conversación tiene que ser más alta que la ventana")
        // El margen de abajo y nada más: ni elementos vacíos ni sus separaciones.
        let (ancho, _, gris) = try ventana.grises()
        let cuadro = try ventana.marcoCampo()
        let borde = Int(cuadro.minY) - 3 * Int(Estilo.espacioControl)
        let vacias = (0..<200).prefix { salto in
            !(Int(cuadro.minX)..<Int(cuadro.maxX)).contains { gris[(borde - salto) * ancho + $0] < 200 }
        }.count
        #expect(vacias < 2 * Int(Estilo.espacioSeccion), "\(vacias) puntos vacíos entre el hilo y el cuadro")
        #expect(hilo.documentVisibleRect.maxY > alto - 60, "se ve hasta \(hilo.documentVisibleRect.maxY) de \(alto)")
    }

    @Test("Un nombre largo de modelo enseña el principio y el final")
    func nombreRecortado() {
        let corto = VistaChatVLM.recortado("Qwen3-Coder-Next-80B-A3B-Instruct-MLX-4bit")
        #expect(corto.count == 34 && corto.hasPrefix("Qwen3-Coder") && corto.hasSuffix("MLX-4bit"))
        #expect(VistaChatVLM.recortado("Explora 2 30B sin censura") == "Explora 2 30B sin censura")
        #expect(VistaChatVLM.recortado("Gemma 4 12B") == "Gemma 4 12B")
    }
}

/// Fuera de la suite anterior, que tiene un idioma propio: las vistas se redibujan fuera de la tarea de la prueba y
/// leen el de la app.
@Suite("Chat · capturas dentro de la ventana", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ChatCapturasTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_CHAT"]

    @Test("Capturas del chat dentro de la ventana", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        // Para repartir las capturas entre varios procesos: una escena, un idioma o ambos.
        let solo = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_CHAT_SOLO"]
        let soloIdioma = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_CHAT_IDIOMA"]
        let ajustes = DefaultsDePrueba.nuevo()
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")]
        where soloIdioma == nil || soloIdioma == codigo {
            for oscuro in [false, true] {
                // «Más» se abre en su propia ventana: se fotografía aparte.
                let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: salida)
                let conMas = await ChatEscribirPrimeroTests.almacen(deSerie: .omp)
                for panel in [VistaChatVLM.PanelMas.opciones, .ajustes] {
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz {
                            PanelMasChatVLM(almacen: conMas, panel: .constant(panel),
                                            alAbrirPrompts: {}, alAbrirMemoria: {}, alAbrirManual: {})
                                .frame(maxHeight: .infinity, alignment: .top)
                        }.environment(\.locale, entorno.idioma.locale),
                        ancho: 390, alto: 480, oscuro: oscuro,
                        en: salida.appendingPathComponent("mas-\(panel)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
                try await CapturasInterfazTests.fotografiar(
                    entorno.raiz {
                        PasosAsistenteVista(pasos: [
                            PasoAsistente(herramienta: "disco_ver", estado: .hecho),
                            PasoAsistente(herramienta: "personal_favorito", estado: .hecho),
                            PasoAsistente(herramienta: "personal_alias", estado: .fallo, motivo: ErrorAliasModelo.enUso(por: "Modelo B").mensaje),
                            PasoAsistente(herramienta: "modelo_borrar", estado: .esperaPermiso)], segundos: 3, abierto: true)
                            .padding(Estilo.espacioTarjeta).frame(maxHeight: .infinity, alignment: .top)
                    }.environment(\.locale, entorno.idioma.locale),
                    ancho: 640, alto: 220, oscuro: oscuro,
                    en: salida.appendingPathComponent("pasos-abiertos-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                try await CapturasInterfazTests.fotografiar(
                    entorno.raiz { ConversacionesNuevasAjustesVista(preferencias: PreferenciasApp(defaults: ajustes)).padding(Estilo.espacioTarjeta) }
                        .environment(\.locale, entorno.idioma.locale),
                    ancho: 640, alto: 260, oscuro: oscuro,
                    en: salida.appendingPathComponent("ajustes-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                for ancho: CGFloat in [900, 1_100, 1_352, 1_600] {
                    for escena in Escena.allCases where solo == nil || solo == escena.rawValue {
                        let almacen = try await escena.almacen()
                        let ventana = try ChatEscribirPrimeroTests.Ventana(almacen, ancho: ancho, idioma: idioma, oscuro: oscuro)
                        defer { ventana.cerrar() }
                        try await ventana.asentar()
                        try await escena.poner(almacen)
                        try await ventana.asentar(400)
                        let mapa = try #require(ventana.host.bitmapImageRepForCachingDisplay(in: ventana.host.bounds))
                        ventana.host.cacheDisplay(in: ventana.host.bounds, to: mapa)
                        let png = try #require(mapa.representation(using: .png, properties: [:]))
                        try png.write(to: salida.appendingPathComponent(
                            "\(escena.rawValue)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                    }
                }
            }
        }
    }

    private enum Escena: String, CaseIterable {
        case vacio, conversacion, cargando, error, fuentes, buscando, permiso, aviso, asistente, aprobacion
        case serie, preparando, sinPrograma, noArranca, respondiendo, pasos, sinResponder

        /// Lo que contesta el Asistente cuando ha mirado el Mac.
        private static let conDatos: [EventoChatVLM] = [
            .llamadaHerramienta(nombre: "mcp__brida_estado", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_estado", resultado: #"{"estado":"ejecutada","datos":{}}"#),
            .texto("Tienes un modelo encendido: **Qwen3.5 9B**, con 6,1 GB de memoria. Quedan 82 GB libres.")]

        private static let conPasos: [EventoChatVLM] = [
            .llamadaHerramienta(nombre: "mcp__brida_disco_ver", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_disco_ver", resultado: #"{"estado":"ejecutada","datos":{}}"#),
            .llamadaHerramienta(nombre: "mcp__brida_personal_favorito", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_personal_favorito", resultado: #"{"estado":"ejecutada","datos":{}}"#),
            .texto("Te quedan **412 GB libres**, y Krea 2 Raw ya está en tus favoritos.")]

        @MainActor func almacen() async throws -> AlmacenChatVLM {
            let respuesta = """
            Una lista por comprensión filtra y transforma en una sola línea:

            ```python
            # Cuadrados de los pares
            cuadrados = [n * n for n in range(10) if n % 2 == 0]
            print(cuadrados)
            ```

            - **`if`** al final descarta lo que no cumple.
            - Con dos bucles se lee peor: usa un `for` normal.

            | Forma | Líneas | Cuándo |
            |---|---:|---|
            | Comprensión | 1 | Transformar una lista |
            | `for` | 4 | Varios pasos |
            """
            let metricas = MetricasRespuestaVLM(primerTokenS: 0.42, tokensEntrada: 1_200, tokensSalida: 312,
                                                prefillTokS: 412.7, decodeTokS: 38.2, memoriaModeloGib: 5.1)
            return switch self {
            case .vacio: await ChatEscribirPrimeroTests.almacen(ChatDeMuestra(encendido: false))
            case .conversacion: await ChatEscribirPrimeroTests.almacen(ChatDeMuestra(
                eventos: [.texto(respuesta), .metricas(metricas), ChatDeMuestra.fin]))
            case .fuentes: await ChatEscribirPrimeroTests.almacen(ChatDeMuestra(eventos: [
                .texto("El próximo es el **2 de agosto de 2027** [1]. Se verá entero en Ceuta, Melilla, Cádiz y parte de Málaga [1][2]."),
                .metricas(metricas), ChatDeMuestra.fin]), buscador: Self.buscador)
            case .buscando:
                await {
                    let lento = Self.buscador
                    lento.lenta = true
                    return await ChatEscribirPrimeroTests.almacen(buscador: lento)
                }()
            case .permiso, .asistente: await ChatEscribirPrimeroTests.almacen(buscador: Self.buscador)
            case .aprobacion: await ChatEscribirPrimeroTests.almacen(
                ChatDeMuestra(eventos: try ChatEscribirPrimeroTests.peticion(lineas: 12)), buscador: Self.buscador)
            case .aviso: await ChatEscribirPrimeroTests.almacen(buscador: BuscadorDeMuestra(activa: false, avisado: false))
            case .cargando: await ChatEscribirPrimeroTests.almacen(ChatDeMuestra(encendido: false))
            case .serie, .preparando: await ChatEscribirPrimeroTests.almacen(deSerie: .omp)
            case .sinPrograma: await ChatEscribirPrimeroTests.almacen(deSerie: .omp, aptos: [])
            case .noArranca: await ChatEscribirPrimeroTests.almacen(ChatDeMuestra(eventos: [
                .texto("Ahora no puedo ver tu Mac: las herramientas de Brida no han arrancado. Mientras, en **Inventario** "
                    + "tienes los modelos encendidos y lo que ocupa cada uno."), ChatDeMuestra.fin]), deSerie: .omp)
            case .pasos: await ChatEscribirPrimeroTests.almacen(ChatDeMuestra(eventos: Self.conPasos + [ChatDeMuestra.fin]), deSerie: .omp)
            case .sinResponder: await ChatEscribirPrimeroTests.almacen(deSerie: .omp, servidos: [])
            case .respondiendo: await ChatEscribirPrimeroTests.almacen(ChatDeMuestra(eventos: Self.conDatos, abierto: true), deSerie: .omp)
            case .error: await ChatEscribirPrimeroTests.almacen(ChatDeMuestra(
                eventos: [.texto("Una lista por comprensión"), .error("El modelo dejó de responder.")]))
            }
        }

        private static var buscador: BuscadorDeMuestra {
            BuscadorDeMuestra(resultados: [
                FuenteInternet(titulo: "Eclipses visibles en España: el eclipse total del 2 de agosto de 2027",
                               url: "https://eclipses.ign.es/2027", fragmento: "x"),
                FuenteInternet(titulo: "Total solar eclipse 2 August 2027: map of totality in Spain",
                               url: "https://www.esa.int/es/1", fecha: "2026-05-04", fragmento: "x"),
                FuenteInternet(titulo: "Próximo eclipse solar total", url: "https://www.tutiempo.net/e",
                               fragmento: "x"),
            ])
        }

        @MainActor func poner(_ almacen: AlmacenChatVLM) async throws {
            guard self != .vacio else { return }
            if self == .aviso { return almacen.pedirInternet(true) }
            if [.serie, .sinPrograma, .sinResponder].contains(self) { return await almacen.prepararHerramientas(yaMismo: true) }
            if self == .pasos {
                almacen.texto = "Mira cuánto me queda libre y pon Krea en favoritos"
                return await almacen.enviar()
            }
            if self == .preparando { return almacen.herramientas.mostrarPreparando() }
            if self == .noArranca || self == .respondiendo {
                almacen.texto = "¿Qué modelos tengo encendidos y cuánta memoria usan?"
                let envio = Task { await almacen.enviar() }
                if self == .respondiendo { return await ChatEscribirPrimeroTests.esperar { !almacen.respuestaEnCurso.isEmpty } }
                await envio.value
                return almacen.herramientas.anotarFallo()
            }
            if self == .asistente { return await almacen.elegirHarness(.omp) }
            if self == .aprobacion { await almacen.elegirHarness(.omp) }
            let pideInternet = [.fuentes, .buscando, .permiso].contains(self)
            almacen.texto = pideInternet ? "¿Cuándo es el próximo eclipse solar total en España?"
                                         : "¿Cómo filtro una lista en Python en una sola línea?"
            if self == .permiso {
                almacen.agregarDocumentos([AdjuntoDocumentoConversacionVLM(nombre: "viaje.pdf", tipo: .pdf, contenido: "x")])
            }
            let envio = Task { await almacen.enviar() }
            if self == .cargando {
                await ChatEscribirPrimeroTests.esperar { almacen.estado == .iniciando }
            } else if self == .buscando {
                await ChatEscribirPrimeroTests.esperar { almacen.buscandoEnInternet != nil }
            } else {
                await envio.value
            }
        }
    }
}
