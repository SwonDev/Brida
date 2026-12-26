//
//  RemateArmazonTests — lo que envuelve a todas las secciones, para que no vuelva a estropearse
//
//  Semáforos en su sitio, contenido que no pasa por debajo de un pie fijo, bordes que se funden, probar un estilo solo
//  si se mueve el puntero y un único error con su composición.
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Remate del armazón", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RemateArmazonTests {
    // MARK: - Semáforos

    private func ventanaConSemaforos() -> (NSWindow, AjusteSemaforos.Vista) {
        _ = NSApplication.shared
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 900, height: 600),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.titlebarAppearsTransparent = true
        let vista = AjusteSemaforos.Vista(frame: NSRect(x: 0, y: 560, width: 900, height: 40))
        ventana.contentView?.addSubview(vista)
        return (ventana, vista)
    }

    private func origenes(_ ventana: NSWindow) -> [NSPoint] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { ventana.standardWindowButton($0)?.frame.origin }
    }

    @Test("Si AppKit recoloca los semáforos, vuelven a su sitio en el acto, sin esperar a un cambio de tamaño ni de foco")
    func semaforosEnSuSitio() throws {
        let (ventana, _) = ventanaConSemaforos()
        defer { ventana.close() }
        let bien = origenes(ventana)
        #expect(bien.map(\.x) == [14, 34, 54])
        for tipo in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let boton = try #require(ventana.standardWindowButton(tipo))
            boton.setFrameOrigin(NSPoint(x: boton.frame.minX + 1, y: boton.frame.minY + 4))
            #expect(origenes(ventana) == bien)
        }
        // La barra de título que cambia de alto deja los botones donde no toca sin moverlos.
        let barra = try #require(ventana.standardWindowButton(.closeButton)?.superview)
        barra.setFrameSize(NSSize(width: barra.frame.width, height: barra.frame.height + 9))
        let boton = try #require(ventana.standardWindowButton(.closeButton))
        #expect(boton.frame.origin == AjusteSemaforos.origen(indice: 0, alto: boton.frame.height, altoBarra: 40,
                                                             altoContenedor: barra.bounds.height, volteado: barra.isFlipped))
    }

    @Test("Aunque el botón de zoom se mueva sin avisar, vuelve a su sitio en la misma vuelta")
    func semaforoQueNoAvisa() async throws {
        let (ventana, _) = ventanaConSemaforos()
        defer { ventana.close() }
        try await Task.sleep(for: .milliseconds(30))
        let bien = origenes(ventana)
        let cerrar = try #require(ventana.standardWindowButton(.closeButton)), zoom = try #require(ventana.standardWindowButton(.zoomButton))
        zoom.postsFrameChangedNotifications = false
        cerrar.setFrameOrigin(NSPoint(x: 9, y: cerrar.frame.minY + 4))
        zoom.setFrameOrigin(NSPoint(x: 55, y: zoom.frame.minY + 4))
        try await Task.sleep(for: .milliseconds(30))
        #expect(origenes(ventana) == bien)
    }

    @Test("El título de cada sección no mueve los semáforos")
    func semaforosAlCambiarDeTitulo() async throws {
        let (ventana, _) = ventanaConSemaforos()
        defer { ventana.close() }
        let bien = origenes(ventana)
        for seccion in Seccion.todas {
            ventana.title = seccion.titulo
            ventana.layoutIfNeeded()
            await Task.yield()
            #expect(origenes(ventana) == bien, "se han movido al pasar a \(seccion.titulo)")
        }
    }

    // MARK: - Probar un estilo

    @Test("Lo que llega debajo de un puntero quieto no se mira; lo que se señala moviéndolo, sí")
    func soloMiraSiSeMueve() {
        var puntero = PunteroQueMira<String>()
        // Se abre Ajustes con «laca» debajo, y al desplazar la galería llega «tinta».
        let quieto = [puntero.entra(en: "laca", a: 10), puntero.entra(en: "tinta", a: 11)]
        #expect(quieto == [nil, nil])
        // El ratón se mueve sobre «tinta» y pasa a «cielo».
        let movido = [puntero.seMueve(a: 12), puntero.entra(en: "cielo", a: 12.02)]
        #expect(movido == ["tinta", "cielo"])
        // La salida de «tinta» llega después de haber entrado en «cielo»: no suelta nada.
        let salidas = [puntero.sale(de: "tinta"), puntero.sale(de: "cielo")]
        #expect(salidas == [false, true])
        // La ventana se recoloca al probarse un estilo (130 ms después de moverse) y otra muestra llega debajo.
        _ = puntero.seMueve(a: 20)
        let recolocada = puntero.entra(en: "hormigon", a: 20.13)
        #expect(recolocada == nil, "si contara, la ventana saltaría de un estilo a otro sin parar")
    }

    @Test("Probar cualquier estilo no mueve ninguna muestra de la galería", arguments: [900, 1280, 1440, 1920] as [CGFloat])
    func galeriaQuieta(_ anchoVentana: CGFloat) async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        final class Apunte { var marcos: [String: CGRect] = [:] }
        let defaults = DefaultsDePrueba.nuevo()
        let preferencias = PreferenciasApp(defaults: defaults)
        preferencias.aspecto = AspectoBrida(tema: .vidrio)
        let tema = TemaActivo.compartido
        defer { tema.enPrueba = nil }
        tema.aspecto = preferencias.aspecto
        // Lo que queda para la galería: la ventana sin la barra lateral ni los márgenes de la sección.
        let ancho = anchoVentana - (anchoVentana < 1100 ? Estilo.anchoNavegadorCompacto : Estilo.anchoNavegador) - 2 * Estilo.espacioMargen
        let apunte = Apunte()
        let raiz = AjustesEstilosVista(preferencias: preferencias)
            .environment(\.apuntaMuestras) { apunte.marcos[$0] = $1 }
            .environment(preferencias)
            .frame(width: ancho).frame(height: 2400, alignment: .top)
        let host = NSHostingView(rootView: raiz)
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: ancho, height: 2400),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        ventana.orderBack(nil)
        defer { ventana.contentView = nil; ventana.close() }
        func asentar() async throws {
            for _ in 0..<3 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        }
        try await asentar()
        try await asentar()
        let quietas = apunte.marcos
        #expect(quietas.count == TemaBrida.allCases.count)
        for probado in TemaBrida.allCases {
            tema.enPrueba = AspectoBrida(tema: probado)
            try await asentar()
            let movidas = quietas.filter { id, marco in
                guard let ahora = apunte.marcos[id] else { return true }
                return abs(ahora.minX - marco.minX) + abs(ahora.minY - marco.minY) + abs(ahora.width - marco.width) + abs(ahora.height - marco.height) > 0.5
            }
            #expect(movidas.isEmpty, "a \(Int(anchoVentana)), probar \(probado.rawValue) mueve \(movidas.keys.sorted())")
        }
    }

    @Test("Los quince estilos llenan sus filas: tres o cinco columnas, nunca una muestra suelta")
    func columnasDeLaGaleria() {
        for ancho in stride(from: CGFloat(500), through: 2400, by: 50) {
            let columnas = AjustesEstilosVista.columnas(ancho: ancho)
            #expect(TemaBrida.allCases.count % columnas == 0)
            #expect((ancho - CGFloat(columnas - 1) * 14) / CGFloat(columnas) >= 148)
        }
    }

    @Test("Antes de probar un estilo ya están sus iconos, y los cinco juegos caben a la vez en la memoria reservada")
    func iconosDeTodosLosJuegos() async throws {
        let almacen = AlmacenIconoRaster()
        for escala: CGFloat in [2, 3] {
            await almacen.precargarTodos(escala: escala)
            var faltan: [String] = []
            for estilo in EstiloIconos.allCases {
                for icono in IconoBrida.allCases {
                    for lado in IconoRaster.lados(estilo, escala: escala)
                    where almacen.imagen(IconoRaster.Clave(icono: icono, lado: lado, estilo: estilo)) == nil {
                        faltan.append("\(estilo.rawValue)/\(icono.rawValue)@\(lado)")
                    }
                }
            }
            #expect(faltan.isEmpty, "\(faltan.count) sin preparar a \(escala)x: \(faltan.prefix(5))")
        }
    }

    // MARK: - Menús por grupos

    @Test("Las reglas entre grupos cuentan en el alto del menú, y cada clic cae en la fila que se ve")
    func menuPorGrupos() throws {
        _ = NSApplication.shared
        let ventana = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 900, height: 700), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        defer { ventana.close() }
        let menu = PresentadorMenuBrida()
        menu.mostrarEnPantalla = false
        let acciones = (0..<6).map { AccionMenuBrida(titulo: "Opción \($0)", abreGrupo: $0 == 2 || $0 == 4) {} }
        menu.abrir(dueno: UUID(), titulo: "Más", acciones: acciones, ancla: CGRect(x: 300, y: 600, width: 80, height: 28), ventana: ventana)
        defer { menu.cerrar(animar: false) }
        let (fila, regla, borde) = (PresentadorMenuBrida.altoFila, PresentadorMenuBrida.altoSeparador, PresentadorMenuBrida.relleno)
        let marco = try #require(menu.panel).frame
        #expect(marco.height == 6 * fila + 2 * regla + 2 * borde)
        #expect(menu.fila(en: CGPoint(x: 10, y: borde + fila * 1.5)) == 1)
        #expect(menu.fila(en: CGPoint(x: 10, y: borde + fila * 2 + regla / 2)) == nil, "una regla no se pulsa")
        #expect(menu.fila(en: CGPoint(x: 10, y: borde + fila * 2.5 + regla)) == 2)
        #expect(menu.fila(en: CGPoint(x: 10, y: borde + fila * 5.5 + 2 * regla)) == 5)
        for indice in 0..<6 {
            let suya = menu.marcoPantalla(fila: indice)
            #expect(menu.fila(en: CGPoint(x: 10, y: marco.maxY - suya.midY)) == indice, "VoiceOver y el ratón tienen que coincidir")
        }
    }

    // MARK: - La fila elegida

    @Test("La fila elegida queda entera y fuera de la franja que se funde; la primera, con la lista arriba del todo")
    func filaElegidaALaVista() async throws {
        struct Lista: View {
            let destino: ElegidaALaVista
            let elegida: Int
            var body: some View {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(0..<20, id: \.self) { Color.gray.frame(height: 28).fila($0, elegida: $0 == elegida, en: destino) }
                    }
                    .padding(.vertical, 12)
                }
            }
        }
        func desplazamiento(en vista: NSView) -> NSScrollView? {
            (vista as? NSScrollView) ?? vista.subviews.lazy.compactMap { desplazamiento(en: $0) }.first
        }
        let destino = ElegidaALaVista()
        let vista = NSHostingView(rootView: Lista(destino: destino, elegida: 0))
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 200, height: 300),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        defer { ventana.close() }
        ventana.contentView = vista
        ventana.orderBack(nil)
        for elegida in [19, 0, 11, 5, 0] {
            vista.rootView = Lista(destino: destino, elegida: elegida)
            // Antes de que la lista se entere: tiene que esperar a la fila nueva y no enseñar la de antes.
            destino.ensenar(elegida)
            try await Task.sleep(for: .milliseconds(120))
            let scroll = try #require(desplazamiento(en: vista)), visible = scroll.documentVisibleRect
            let arriba = 12 + CGFloat(elegida) * 28, total = try #require(scroll.documentView).frame.height
            #expect(arriba - visible.minY >= min(FundidoBordesBrida.largo, arriba) - 0.5, "fila \(elegida)")
            #expect(visible.maxY - arriba - 28 >= min(FundidoBordesBrida.largo, total - arriba - 28) - 0.5, "fila \(elegida)")
            if elegida == 0 { #expect(visible.minY == 0) }
        }
    }

    // MARK: - Campos

    /// Un campo de verdad en una ventana fuera de la pantalla.
    private func campo(_ texto: String = "", coordinador: CampoTextoNativoBrida.Coordinador? = nil) -> (NSWindow, CampoNativoBrida) {
        final class Ventana: NSWindow { override var canBecomeKey: Bool { true } }
        _ = NSApplication.shared
        let ventana = Ventana(contentRect: NSRect(x: -30_000, y: -30_000, width: 240, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let campo = CampoNativoBrida()
        CampoTextoNativoBrida.preparar(campo)
        campo.delegate = coordinador
        campo.stringValue = texto
        ventana.contentView?.addSubview(campo)
        return (ventana, campo)
    }

    @Test("Lo que se pinta en un campo queda centrado, en todas las letras y tamaños, se edite o no", arguments: LetraBrida.allCases)
    func textoDelCampoCentrado(_ letra: LetraBrida) throws {
        let (ventana, campo) = campo("HHH")
        defer { ventana.close() }
        for puntos: CGFloat in [13, 15, 17, 21] {
            campo.font = Estilo.letras.fuente(letra.rotulo(.normal), puntos: puntos) as NSFont
            campo.textColor = .black
            campo.frame = NSRect(x: 0, y: 0, width: 200, height: ceil(campo.intrinsicContentSize.height))
            for editando in [false, true] {
                ventana.makeFirstResponder(editando ? campo : nil)
                (campo.currentEditor() as? NSTextView)?.insertionPointColor = .clear
                campo.currentEditor()?.selectedRange = NSRange(location: 3, length: 0)
                // A cuatro píxeles por punto se mide el centro de las mayúsculas pintadas.
                let mapa = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: Int(campo.frame.height) * 4, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                mapa.size = campo.frame.size
                campo.cacheDisplay(in: campo.bounds, to: mapa)
                let filas = (0..<mapa.pixelsHigh).filter { y in
                    stride(from: 0, to: 200, by: 1).contains { (mapa.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }
                }
                let centro = CGFloat(try #require(filas.first) + (try #require(filas.last)) + 1) / 8
                #expect(abs(centro - campo.frame.height / 2) <= 1, "\(letra.rawValue) a \(puntos), editando=\(editando)")
            }
        }
    }

    @Test("Lo pegado con saltos de línea se queda en una sola, con el cursor en su sitio")
    func campoDeUnaLinea() throws {
        #expect(textoEnUnaLinea("una línea") == nil)
        #expect(textoEnUnaLinea("qwen\n4\u{2028}ñ") == "qwen 4 ñ")
        var escrito = ""
        let coordinador = CampoTextoNativoBrida.Coordinador(texto: Binding(get: { escrito }, set: { escrito = $0 }))
        let (ventana, campo) = campo(coordinador: coordinador)
        defer { ventana.close() }
        ventana.makeFirstResponder(campo)
        let editor = try #require(campo.currentEditor() as? NSTextView)
        editor.insertText("qwen\n4 mini", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(campo.stringValue == "qwen 4 mini" && escrito == "qwen 4 mini")
        #expect(editor.selectedRange().location == 11)
    }

    @Test("El cuadro del Asistente nunca deja una línea más baja que su letra", arguments: Estilo.TamanoTexto.allCases)
    func cuadroDelAsistente(_ tamano: Estilo.TamanoTexto) throws {
        func campo(en vista: NSView) -> CampoNativoMultilineaBrida? {
            (vista as? CampoNativoMultilineaBrida) ?? vista.subviews.lazy.compactMap { campo(en: $0) }.first
        }
        let previo = Estilo.tamanoActual
        Estilo.tamanoActual = tamano
        defer { Estilo.tamanoActual = previo }
        let vista = NSHostingView(rootView: VStack(spacing: 0) {
            CampoMultilineaBrida("Pregunta o pide lo que quieras", texto: .constant("")) {}
            Color.clear.frame(minHeight: 400)
        })
        vista.frame = NSRect(x: 0, y: 0, width: 500, height: 200)
        vista.layoutSubtreeIfNeeded()
        let cuadro = try #require(campo(en: vista)), letra = try #require(cuadro.font)
        #expect(cuadro.frame.height >= ceil(letra.ascender - letra.descender), "\(tamano)")
    }

    // MARK: - Bordes que se funden

    @Test("El borde se desvanece solo por donde queda contenido, y tanto como falte por ver")
    func fuerzaDelFundido() {
        func fuerza(_ antes: CGFloat, _ despues: CGFloat, _ visible: CGFloat = 400) -> [CGFloat] {
            let f = FundidoBordesBrida.fuerza(antes: antes, despues: despues, visible: visible)
            return [f.antes, f.despues]
        }
        #expect(fuerza(0, 500) == [0, 1])
        #expect(fuerza(8, 500) == [0.5, 1])
        #expect(fuerza(500, 0) == [1, 0])
        #expect(fuerza(-30, 500) == [0, 1], "el rebote de arriba no desvanece nada")
        #expect(fuerza(0.4, 0.4) == [0, 0], "un redondeo no es contenido")
        #expect(fuerza(50, 50, 40) == [0, 0], "en una lista de dos filas se comería el contenido")
    }

    @Test("La máscara está mientras hay algo por ver, sigue al desplazamiento y no toca los editores de texto")
    func mascaraDelFundido() throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scroll.wantsLayer = true
        final class Documento: NSView { override var isFlipped: Bool { true } }
        let documento = Documento(frame: NSRect(x: 0, y: 0, width: 300, height: 900))
        scroll.documentView = documento
        FundidoBordesBrida.aplicar(a: scroll)
        func alfas() throws -> (arriba: CGFloat, abajo: CGFloat) {
            let mascara = try #require(scroll.layer?.mask as? CAGradientLayer)
            let colores = try #require(mascara.colors as? [CGColor])
            return (colores[2].alpha, colores[5].alpha)
        }
        #expect(try alfas() == (1, 0))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        #expect(try alfas() == (0, 0))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 700))
        #expect(try alfas() == (0, 1))
        documento.setFrameSize(NSSize(width: 300, height: 150))
        #expect(scroll.layer?.mask == nil, "si cabe todo no hay nada que fundir")

        let editor = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        editor.wantsLayer = true
        editor.documentView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 900))
        FundidoBordesBrida.aplicar(a: editor)
        #expect(editor.layer?.mask == nil)
    }

    // MARK: - Pie fijo y lienzo del Asistente

    @Test("Con un pie fijo, lo que se desplaza acaba donde empieza él")
    func nadaPasaPorDebajoDelPie() throws {
        let raiz = ScrollView { Color.clear.frame(height: 2000) }.pieFijo { Color.clear.frame(height: 120) }
            .frame(width: 400, height: 500)
        let host = NSHostingView(rootView: raiz)
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 500)
        host.layoutSubtreeIfNeeded()
        func buscar(_ vista: NSView) -> NSScrollView? { (vista as? NSScrollView) ?? vista.subviews.lazy.compactMap(buscar).first }
        let scroll = try #require(buscar(host))
        let marco = scroll.convert(scroll.bounds, to: host)
        #expect(marco.height == 380 && scroll.contentInsets.bottom == 0)
        #expect(host.isFlipped ? marco.maxY == 380 : marco.minY == 120)
    }

    @Test("Ningún pie se pone encima de lo que se desplaza, y ninguna sección tapa el lienzo con el color del fondo")
    func sinPlanosQueTapan() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelos")
        let archivos = try #require(FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(archivos.count > 200)
        // Lo que sí tiene que ser opaco: visores y editores a ventana completa, y la capa que tapa al crecer.
        let opacos: Set<String> = ["TransicionTarjetaFicha.swift", "NavegadorLicenciasVista.swift", "EditorVideoGaleria.swift",
                                   "MovimientoBrida.swift", "VistaMedicion.swift"]
        for archivo in archivos {
            let texto = try String(contentsOf: archivo, encoding: .utf8)
            #expect(!texto.contains(".safeAreaInset(edge: .bottom"), "\(archivo.lastPathComponent): usa .pieFijo")
            if !opacos.contains(archivo.lastPathComponent) {
                #expect(!texto.contains(".background(Estilo.fondo)") && !texto.contains(": Estilo.fondo)\n        .task"),
                        "\(archivo.lastPathComponent): tapa el cristal y el dibujo; usa .planoDeLectura()")
            }
        }
    }

    // MARK: - Un único error

    @Test("Un error que ocupa la sección va centrado; dentro de una caja o de una hoja, en línea")
    func composicionDelError() {
        func centrado(_ pedido: Bool? = nil, error: Bool = true, caja: Bool = false, area: CGFloat = 600) -> Bool {
            EstadoSinDatos.vaCentrado(pedido: pedido, esError: error, dentroDeCaja: caja, alturaArea: area)
        }
        #expect(centrado())
        #expect(!centrado(caja: true))
        #expect(!centrado(area: 0), "una hoja no tiene sección que ocupar")
        #expect(!centrado(error: false), "un vacío lo pide su sección")
        #expect(centrado(true, error: false) && !centrado(false))
    }

    // MARK: - Plegar la barra

    @Test("La sección mide lo que deja libre la barra y pasa de un ancho al otro de una vez", arguments: [0, 248])
    func sitioDeLaSeccion(_ barra: CGFloat) throws {
        final class Testigo { weak var vista: NSView? }
        struct Contenido: NSViewRepresentable {
            let testigo: Testigo
            func makeNSView(context: Context) -> NSView { let vista = NSView(); testigo.vista = vista; return vista }
            func updateNSView(_ vista: NSView, context: Context) {}
        }
        let testigo = Testigo()
        let vista = NSHostingView(rootView: SitioDeSeccion(barra: barra) { Contenido(testigo: testigo) })
        vista.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        vista.layoutSubtreeIfNeeded()
        let contenido = try #require(testigo.vista)
        let marco = contenido.convert(contenido.bounds, to: vista)
        #expect(marco.minX == 0 && marco.width == 900 - barra && marco.height == 600)
        // Si se interpolara, plegar volvería a recolocar la sección entera en cada fotograma.
        #expect(SitioDeSeccion.AnimatableData.self == EmptyAnimatableData.self)
    }

    @Test("Ningún borde se pinta con un degradado directo: macOS lo repinta en la CPU en cada fotograma")
    func bordesSinDegradadoDirecto() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        let archivos = try #require(FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil))
        var hallazgos: [String] = []
        for case let archivo as URL in archivos where archivo.pathExtension == "swift" {
            let codigo = try String(contentsOf: archivo, encoding: .utf8).split(separator: "\n")
                .filter { !$0.drop(while: \.isWhitespace).hasPrefix("//") }.joined(separator: "\n")
            if codigo.contains(/stroke(Border)?\(\s*(Linear|Radial|Angular)Gradient/) { hallazgos.append(archivo.lastPathComponent) }
        }
        #expect(hallazgos.isEmpty)
    }

    // MARK: - Color de los iconos y teclas

    @Test("Los iconos con color se leen en todos los estilos, claros y oscuros", arguments: BaseEstilo.allCases)
    func tintasLegibles(_ base: BaseEstilo) {
        for oscuro in [false, true] {
            let paleta = base.ficha.paletas[oscuro: oscuro]
            for familia in FamiliaColor.allCases {
                let tinta = base.tinta(familia, oscuro: oscuro)
                #expect(tinta.icono.contraste(con: tinta.placa) >= 3, "\(base.rawValue) \(familia) oscuro=\(oscuro)")
                if base.ficha.seleccion == .bloque { #expect(tinta.placa.contraste(con: paleta.superficie) >= 3) }
            }
            // Una tinta quiere decir una; en los demás, cada familia se distingue.
            let distintas = Set(FamiliaColor.allCases.map { base.tinta($0, oscuro: oscuro).placa }).count
            #expect(base.tema.esDeUnaTinta ? distintas == 1 : distintas >= 5)
        }
    }
}
