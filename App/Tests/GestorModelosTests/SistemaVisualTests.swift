//
//  SistemaVisualTests — fuentes incluidas, rejilla sin solapes y argumentos de
//  captura del armazón propio. Detector de controles nativos prohibidos, con
//  excepciones explícitas solo para los componentes que los implementan y para
//  los paneles de archivo del sistema.
//

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos
import GestorModelosCore

@Suite("Sistema visual Brida", .serialized, .estadoCompartidoEnSerie)
struct SistemaVisualTests {
    /// Toda la raíz de fuentes, no solo `GestorModelos`: la prohibición rige
    /// también para el widget y el núcleo.
    nonisolated static var raizFuentes: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    @Test("Las tres familias del paquete se registran y CoreText las encuentra")
    func fuentesRegistradas() {
        #expect(FuentesBrida.registrar())
        for familia in Estilo.Familia.allCases {
            #expect(NSFont(name: familia.rawValue, size: 13) != nil, "\(familia.rawValue) no cargó")
        }
        #expect(RecursosBrida.url("OpenTUIMono-OFL.txt") != nil)
        #expect(RecursosBrida.url("Inter-OFL.txt") != nil)
        #expect(RecursosBrida.url("DepartureMono-OFL.txt") != nil)
        #expect(RecursosBrida.url("default.metallib") != nil)
    }

    /// Anchos de contenido reales: ventana − navegación (232) − regla − márgenes (48),
    /// con y sin inspector (340).
    @Test("La rejilla da columnas exactas que nunca desbordan el ancho", arguments: [
        900.0, 1200, 1440, 1700, 2560,
    ])
    func rejilla(ventana: Double) {
        for inspector in [0.0, 340] {
            let ancho = CGFloat(ventana) - 233 - 48 - CGFloat(inspector)
            let columnas = RejillaFilasIguales.columnas(ancho: ancho, minimo: 340, espacio: 16)
            let columna = RejillaFilasIguales.anchoColumna(ancho: ancho, columnas: columnas, espacio: 16)
            #expect(columnas >= 1)
            #expect(columna >= min(340, ancho))
            #expect(CGFloat(columnas) * columna + CGFloat(columnas - 1) * 16 <= ancho + 0.5)
        }
        #expect(RejillaFilasIguales.columnas(ancho: 0, minimo: 340, espacio: 16) == 1)
        #expect(RejillaFilasIguales.columnas(ancho: .infinity, minimo: 340, espacio: 16) == 1)
        #expect(RejillaFilasIguales.columnas(ancho: 10_000, minimo: 340, espacio: 16) == 6)
    }

    @Test("Argumentos de captura: inspector, barra y desplazamiento")
    func argumentos() {
        let base = ["app", "--seccion=inventario", "--ficha=inkling-2-mini"]
        #expect(ArgumentosCaptura.fichaInicial(en: base) == "inkling-2-mini")
        #expect(ArgumentosCaptura.fichaInicial(en: base + ["--inspector=cerrado"]) == nil)
        #expect(ArgumentosCaptura.inspectorAbierto(en: base + ["--inspector=abierto"]) == true)
        #expect(ArgumentosCaptura.barraPlegada(en: base + ["--barra=plegada"]))
        #expect(!ArgumentosCaptura.barraPlegada(en: base))
        #expect(ArgumentosCaptura.instalacionPedida(en: base + ["--instalar=imagen,tts,otra"]) == [.imagen, .tts])
        #expect(ArgumentosCaptura.instalacionPedida(en: ["Brida", "--instalar=imagen"]) == nil)
        #expect(ArgumentosCaptura.appsHFAbiertas(en: ["app", "--seccion=hf", "--apps-hf=abiertas"]))
        #expect(!ArgumentosCaptura.appsHFAbiertas(en: ["app", "--seccion=estudio", "--apps-hf=abiertas"]))
        #expect(!ArgumentosCaptura.appsHFAbiertas(en: ["app", "--seccion=hf", "--apps-hf=cerradas"]))
        #expect(ArgumentosCaptura.desplazamiento(en: base + ["--desplazar=400"]) == .puntos(400))
        #expect(ArgumentosCaptura.desplazamiento(en: base + ["--desplazar=graficas"]) == .destino("graficas"))
        #expect(ArgumentosCaptura.desplazamiento(en: base + ["--desplazar=../x"]) == .destino("x"))
        #expect(ArgumentosCaptura.desplazamiento(en: base) == nil)
    }

    @Test("El aviso de desplazamiento exige captura y una ruta absoluta segura")
    func marcaDesplazamiento() {
        let base = ["app", "--seccion=estudio"]
        #expect(ArgumentosCaptura.marcaListo(en: base + ["--marca-listo=/tmp/listo"]) == "/tmp/listo")
        #expect(ArgumentosCaptura.marcaListo(en: base + ["--marca-listo=relativo/listo"]) == nil)
        #expect(ArgumentosCaptura.marcaListo(en: base + ["--marca-listo=/tmp/../listo"]) == nil)
        #expect(ArgumentosCaptura.marcaListo(en: ["app", "--marca-listo=/tmp/listo"]) == nil)
        #expect(ArgumentosCaptura.marcaListo(en: base) == nil)
    }

    @Test("Cerrar una ayuda inactiva no hace trabajo de limpieza")
    @MainActor
    func cerrarTooltipInactivoNoHaceTrabajo() {
        let gestor = GestorTooltipBrida()
        #expect(!gestor.cerrar())
        #expect(gestor.textoVisible == nil)
    }

    @Test("Escala tipográfica: mono para títulos, Inter para lectura, mínimo 11 pt")
    func escala() {
        #expect(Estilo.TamanoTexto.estandar.puntos(base: 22) == 22)
        #expect(Estilo.TamanoTexto.estandar.puntos(base: 11) == 11)
        #expect(Estilo.TamanoTexto.amplio.puntos(base: 11) == 12)
        // Quien no lee la letra normal tiene un paso que es, de verdad, la mitad más grande.
        for base in 6...40 {
            let estandar = Estilo.TamanoTexto.estandar.puntos(base: CGFloat(base))
            #expect(Estilo.TamanoTexto.maximo.puntos(base: CGFloat(base)) >= estandar * 1.5, "\(base) pt")
            let pasos = Estilo.TamanoTexto.allCases.map { $0.puntos(base: CGFloat(base)) }
            #expect(zip(pasos, pasos.dropFirst()).allSatisfy { $0 < $1 }, "\(base) pt: \(pasos)")
        }
        for titulo in TituloBrida.allCases {
            #expect(titulo.puntos(.maximo) >= titulo.puntos(.estandar) * 1.5, "\(titulo)")
        }
    }

    @Test("Ningún control ni superposición nativa de macOS en App/Sources")
    nonisolated func sinControlesNativos() throws {
        let raiz = Self.raizFuentes
        let archivos = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!archivos.isEmpty)
        for archivo in archivos {
            let codigo = try String(contentsOf: archivo, encoding: .utf8)
            for infraccion in DetectorNativos.infracciones(codigo: codigo, archivo: archivo.lastPathComponent) {
                Issue.record("\(archivo.lastPathComponent): \(infraccion)")
            }
        }
    }

    /// Prueba de regresión independiente de `sinControlesNativos`. Si reaparece
    /// cualquiera de los controles prohibidos, falla; la única lista de
    /// excepciones es la de los archivos que implementan el control Brida
    /// equivalente. Los paneles de archivo del sistema están permitidos por
    /// DESIGN.md y por eso no aparecen entre los patrones prohibidos.
    @Test("Ningún control nativo prohibido reaparece: excepciones explícitas")
    nonisolated func controlProhibidoNoReaparece() throws {
        let excepciones: [String: Set<String>] = [
            "ControlesBrida.swift": [DetectorNativos.reglaCampo],
            "ComponentesBrida.swift": [".textSelection("],
            "ComandosBrida.swift": [DetectorNativos.reglaMenuNativo],
            "BarrasDesplazamientoBrida.swift": [".scrollIndicators("],
        ]
        #expect(Set(excepciones.keys).isSubset(of: Set([
            "ControlesBrida.swift", "ComponentesBrida.swift", "ComandosBrida.swift", "BarrasDesplazamientoBrida.swift",
        ])))
        let archivos = FileManager.default.enumerator(at: Self.raizFuentes, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!archivos.isEmpty)
        for archivo in archivos {
            let codigo = try String(contentsOf: archivo, encoding: .utf8)
            let permitidas = excepciones[archivo.lastPathComponent] ?? []
            for infraccion in DetectorNativos.infracciones(codigo: codigo, archivo: archivo.lastPathComponent,
                                                           aplicarExenciones: false)
            where !permitidas.contains(where: { infraccion.hasPrefix($0) }) {
                Issue.record("\(archivo.lastPathComponent): reapareció «\(infraccion)»")
            }
        }
        // Excepción documentada: paneles de archivo del sistema (abrir/guardar).
        for panel in [".fileImporter(", ".fileExporter(", "NSOpenPanel(", "NSSavePanel("] {
            #expect(!DetectorNativos.prohibidos.contains { panel.contains($0) },
                    "\(panel) es un panel del sistema permitido")
        }
        #expect(DetectorNativos.infracciones(
            codigo: "Vista().fileImporter(isPresented: $abrir, allowedContentTypes: [.image]) { _ in }",
            archivo: "Ejemplo.swift").isEmpty)
    }

    /// El detector falla con un ejemplo de cada caso y deja pasar la forma
    /// Brida equivalente.
    @Test("El detector de nativos falla con un ejemplo de cada caso", arguments: [
        ("Text(\"a\").help(\"Ayuda\")", ".help("),
        ("Text(ruta).textSelection(.enabled)", ".textSelection("),
        ("TextField(\"Buscar\", text: $q)", DetectorNativos.reglaCampo),
        ("SecureField(\"Clave\", text: $c)", DetectorNativos.reglaCampo),
        ("Text(\"x\").contextMenu { Button(\"Copiar\") {} }", ".contextMenu"),
        ("Toggle(\"Escribir métricas en archivo\", isOn: $b)", DetectorNativos.reglaCasillaMetricas),
        ("Toggle(TextosZona02c.t(\"prometheus.escribir-archivo\"), isOn: $b)", DetectorNativos.reglaCasillaMetricas),
        ("ScrollView { Text(\"a\") }", DetectorNativos.reglaDesplazable),
        ("ScrollView(.horizontal) { Text(\"a\") }", DetectorNativos.reglaDesplazable),
        ("List(filas) { Text($0.nombre) }", DetectorNativos.reglaDesplazable),
        ("TextEditor(text: $t)", DetectorNativos.reglaDesplazable),
        ("ScrollView { x }.scrollIndicators(.never).barrasBrida()", ".scrollIndicators("),
        // Listas desplegables del sistema.
        ("Menu { Button(\"A\") {} } label: { Text(\"x\") }", DetectorNativos.reglaMenuNativo),
        ("Menu(\"Orden\") { Button(\"A\") {} }", DetectorNativos.reglaMenuNativo),
        ("Picker(\"Orden\", selection: $o) { }.pickerStyle(.menu)", DetectorNativos.reglaMenuNativo),
        ("Picker(\"Orden\", selection: $o) { Text(\"A\") }", DetectorNativos.reglaPicker),
        ("Text(\"x\").menuStyle(.button)", DetectorNativos.reglaMenuNativo),
        // El resto de controles nativos que DESIGN.md prohíbe.
        ("ProgressView(\"Cargando\")", "ProgressView("),
        ("Table(filas) { TableColumn(\"Nombre\") { $0.nombre } }", "Table("),
        ("List(filas) { Text($0.nombre) }.listStyle(.inset)", ".listStyle("),
        ("List(filas) { Text($0.nombre) }.tableStyle(.inset)", ".tableStyle("),
        ("Alert(\"Borrar\") { Text(\"¿Seguro?\") }", "Alert("),
    ])
    func detectorFallaConEjemplo(codigo: String, regla: String) {
        let halladas = DetectorNativos.infracciones(codigo: codigo, archivo: "Ejemplo.swift")
        #expect(halladas.contains { $0.hasPrefix(regla) }, "«\(codigo)» debía fallar por «\(regla)»: \(halladas)")
    }

    @Test("El detector deja pasar los equivalentes de Brida", arguments: [
        "Text(\"a\").tooltipBrida(\"Ayuda\")",
        "Text(ruta).seleccionBrida()",
        "TextField(\"Buscar\", text: $q)\n    .menuEdicionBrida { enfocado = true }",
        "InterruptorBrida(\"Escribir métricas en archivo\", activo: $b)",
        "InterruptorBrida(TextosZona02c.t(\"prometheus.escribir-archivo\"), activo: $b)",
        "ScrollView {\n    Text(\"a\")\n}\n.barrasBrida()",
        "ScrollViewReader { lector in Text(\"a\") }",
        "// ScrollView { } .help( en un comentario",
        "MenuBrida(\"Orden\", opciones: o, seleccion: $c)",
        "MenuAccionesBrida(\"Motor\", acciones: a)",
        "CommandMenu(\"Secciones\") { }",
        "let menu = NSMenu(title: \"x\")",
        "let menu = NSSharingServicePicker(items: [])",
    ])
    func detectorDejaPasar(codigo: String) {
        #expect(DetectorNativos.infracciones(codigo: codigo, archivo: "Ejemplo.swift").isEmpty)
    }

    @Test("Los componentes Brida tampoco usan la lista desplegable del sistema")
    nonisolated func componentesSinMenuNativo() throws {
        let visual = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/Visual")
        for nombre in ["ControlesBrida.swift", "SuperposicionesBrida.swift", "MenuDesplegableBrida.swift"] {
            let codigo = try String(contentsOf: visual.appendingPathComponent(nombre), encoding: .utf8)
            let halladas = DetectorNativos.infracciones(codigo: codigo, archivo: nombre)
            #expect(!halladas.contains { $0.hasPrefix(DetectorNativos.reglaMenuNativo) }, "\(nombre): \(halladas)")
        }
        #expect(DetectorNativos.permitidos.filter { $0.value.contains(DetectorNativos.reglaMenuNativo) }.map(\.key)
                == ["ComandosBrida.swift"], "Solo la barra de menús de macOS puede llevar un submenú del sistema")
    }

    @Test("Las exenciones pendientes siguen haciendo falta")
    nonisolated func exencionesVigentes() throws {
        let raiz = Self.raizFuentes
        for (nombre, reglas) in DetectorNativos.exencionesPendientes {
            let ruta = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.first { $0.lastPathComponent == nombre }
            guard let ruta else { continue }
            let codigo = try String(contentsOf: ruta, encoding: .utf8)
            let sinExencion = DetectorNativos.infracciones(codigo: codigo, archivo: nombre, aplicarExenciones: false)
            for regla in reglas where !sinExencion.contains(where: { $0.hasPrefix(regla) }) {
                Issue.record("\(nombre): la exención «\(regla)» ya no hace falta; quítala de exencionesPendientes")
            }
        }
    }

    // MARK: Barras propias

    @Test("`.barrasBrida()` pone ScrollerBrida en el NSScrollView y conserva el rol de VoiceOver, también en el margen",
          arguments: [false, true])
    func barrasInstaladas(enMargen: Bool) async throws {
        let desplazable = ScrollView {
            VStack { ForEach(0..<200, id: \.self) { Text("Fila \($0)") } }
                .frame(maxWidth: .infinity)
        }
        let vista = NSHostingView(rootView: Group {
            if enMargen { desplazable.barrasEnMargenBrida() } else { desplazable.barrasBrida() }
        }.frame(width: 320, height: 240))
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = vista
        // Barrera: se espera a que el ScrollView real exista, no a un plazo.
        var scroll: NSScrollView?
        let limite = Date.now.addingTimeInterval(10)
        while Date.now < limite {
            vista.layoutSubtreeIfNeeded()
            scroll = Self.primerScroll(en: vista)
            // La señal es que el indicador ya sea el de Brida, no solo que
            // exista el NSScrollView (SwiftUI lo crea antes de instalar la barra).
            if scroll?.verticalScroller is ScrollerBrida { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let scrollEncontrado = try #require(scroll)
        let barra = try #require(scrollEncontrado.verticalScroller)
        #expect(barra is ScrollerBrida)
        // Pegada al borde: con margen, por fuera del contenido.
        scrollEncontrado.tile()
        #expect(abs(barra.frame.maxX - scrollEncontrado.bounds.maxX) <= 1, "\(barra.frame) en \(scrollEncontrado.bounds)")
        #expect(barra.accessibilityRole() == .scrollBar)
        #expect(barra.accessibilityLabel() == "Barra de desplazamiento vertical")
        #expect(barra.accessibilityHelp()?.contains("arrastrar") == true)
        // Sigue siendo un NSScroller: arrastre y clic en la pista los resuelve AppKit.
        #expect(ScrollerBrida.isCompatibleWithOverlayScrollers)
        // Al desplazar se recoloca sobre el indicador de AppKit.
        scrollEncontrado.contentView.scroll(to: NSPoint(x: 0, y: 800))
        scrollEncontrado.reflectScrolledClipView(scrollEncontrado.contentView)
        #expect(barra.doubleValue > 0)
        // Por encima del contenido con cualquier ajuste del sistema: no le quita ancho, y el eje que no se desplaza no la tiene.
        #expect(scrollEncontrado.scrollerStyle == .overlay)
        #expect(scrollEncontrado.contentView.frame.width == scrollEncontrado.bounds.width)
        #expect(scrollEncontrado.horizontalScroller?.isHidden != false)
        // Con «Mostrar siempre», la regla separa la barra del contenido; en el margen rozaría los botones de la derecha.
        scrollEncontrado.scrollerStyle = .legacy
        scrollEncontrado.tile()
        scrollEncontrado.contentView.scroll(to: NSPoint(x: 0, y: 400))
        scrollEncontrado.reflectScrolledClipView(scrollEncontrado.contentView)
        let propia = try #require(scrollEncontrado.verticalScroller as? ScrollerBrida)
        #expect(propia.reglaVisible == !enMargen)
        // Y se puede coger sin haber desplazado antes.
        let asa = try #require(scrollEncontrado.subviews.compactMap { $0 as? AsaBarras }.first)
        #expect(asa.hitTest(NSPoint(x: propia.frame.midX, y: propia.frame.midY)) === propia)
        #expect(asa.hitTest(NSPoint(x: propia.frame.minX - 1, y: propia.frame.midY)) == nil)
        ventana.contentView = nil
    }

    @Test("Los colores de la barra son los tokens y cambian entre claro y oscuro")
    func coloresBarra() throws {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        TemaActivo.compartido.aspecto = AspectoBrida(tema: .brida)
        func resolver(_ color: NSColor, _ nombre: NSAppearance.Name) throws -> NSColor {
            var resultado: NSColor?
            try #require(NSAppearance(named: nombre)).performAsCurrentDrawingAppearance {
                resultado = NSColor(cgColor: color.cgColor)?.usingColorSpace(.sRGB)
            }
            return try #require(resultado)
        }
        for color in [ColoresBarraBrida.reposo, ColoresBarraBrida.activa] {
            let claro = try resolver(color, .aqua)
            let oscuro = try resolver(color, .darkAqua)
            #expect(abs(claro.redComponent - oscuro.redComponent) > 0.1)
        }
        // lineaFuerte #D2D2D2 en claro; textoSecundario #8F8F8F en oscuro.
        #expect(abs(try resolver(ColoresBarraBrida.reposo, .aqua).redComponent - 0xD2 / 255.0) < 0.01)
        #expect(abs(try resolver(ColoresBarraBrida.activa, .darkAqua).redComponent - 0x8F / 255.0) < 0.01)
    }

    private static func primerScroll(en vista: NSView) -> NSScrollView? {
        if let scroll = vista as? NSScrollView { return scroll }
        for hija in vista.subviews { if let s = primerScroll(en: hija) { return s } }
        return nil
    }

    // MARK: Ayuda, menú de edición y selección

    @Test("TooltipBrida: debajo del puntero, dentro de la pantalla y con retardo propio")
    func tooltipMarco() {
        let pantalla = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let tamano = CGSize(width: 200, height: 24)
        let normal = GestorTooltipBrida.marco(tamano: tamano, raton: CGPoint(x: 400, y: 500), pantalla: pantalla)
        #expect(normal.maxY < 500)
        #expect(normal.minX >= 400)
        let abajo = GestorTooltipBrida.marco(tamano: tamano, raton: CGPoint(x: 400, y: 10), pantalla: pantalla)
        #expect(abajo.minY > 10)
        let derecha = GestorTooltipBrida.marco(tamano: tamano, raton: CGPoint(x: 1430, y: 500), pantalla: pantalla)
        #expect(derecha.maxX <= pantalla.maxX)
        #expect(GestorTooltipBrida.retardo > GestorTooltipBrida.retardoCalido)
        #expect(GestorTooltipBrida.retardoInmediato < GestorTooltipBrida.retardoCalido)
        #expect(GestorTooltipBrida.compartido.retardoActual(ahora: .distantFuture) == GestorTooltipBrida.retardo)
    }

    @Test("Menú de edición: Cortar, Copiar, Pegar y Seleccionar todo, atenuados cuando no aplican")
    func menuEdicion() {
        let titulos = MenuEdicionBrida.acciones(estado: .init(), seguro: false).map(\.titulo)
        #expect(titulos == ["Cortar", "Copiar", "Pegar", "Seleccionar todo"])
        let sinSeleccion = MenuEdicionBrida.acciones(
            estado: .init(haySeleccion: false, editable: true, hayTextoQuePegar: true), seguro: false)
        #expect(sinSeleccion.map(\.habilitada) == [false, false, true, true])
        let conSeleccion = MenuEdicionBrida.acciones(
            estado: .init(haySeleccion: true, editable: true, hayTextoQuePegar: false), seguro: false)
        #expect(conSeleccion.map(\.habilitada) == [true, true, false, true])
        // En un campo de contraseña nunca se corta ni se copia.
        let seguro = MenuEdicionBrida.acciones(
            estado: .init(haySeleccion: true, editable: true, hayTextoQuePegar: true), seguro: true)
        #expect(seguro.map(\.habilitada) == [false, false, true, true])
    }
}

/// Detector de restos nativos. Función pura para poder probarla con ejemplos
/// sintéticos y aplicarla a todas las fuentes.
nonisolated enum DetectorNativos {
    static let reglaDesplazable = "desplazable sin .barrasBrida()"
    static let reglaCampo = "campo de texto sin .menuEdicionBrida"
    static let reglaCasillaMetricas = "la casilla «Escribir métricas en archivo» no es InterruptorBrida"
    /// Sin exención en ninguna ventana, tampoco en los componentes. `ComandosBrida` describe la barra de
    /// menús de macOS, donde un submenú es siempre del sistema.
    static let reglaMenuNativo = "lista desplegable del sistema (Menu, .pickerStyle(.menu) o .menuStyle)"
    /// `Picker` de SwiftUI, como tipo suelto. El límite de palabra deja pasar
    /// clases de AppKit como `NSSharingServicePicker`, que no son el control.
    static let reglaPicker = "Picker de SwiftUI"

    /// Patrones prohibidos línea a línea (fuera de comentarios).
    static let prohibidos = [
        ".alert(", ".confirmationDialog(", ".sheet(", ".contextMenu", ".popover(",
        ".pickerStyle(.segmented", "Toggle(", "DisclosureGroup(", ".searchable(",
        ".buttonStyle(.bordered", ".buttonStyle(.glass", ".roundedBorder",
        "systemName:", "systemImage:", "Stepper(", "Slider(",
        // Ayuda y selección del sistema, y ocultar barras sin poner las de Brida.
        ".help(", ".textSelection(", ".scrollIndicators(",
        // Indicadores de progreso, tablas, estilos nativos de lista y alertas.
        "ProgressView(", "Table(", ".listStyle(", ".tableStyle(", "Alert(",
    ]

    /// Lo que cada componente puede usar porque lo implementa. Solo el patrón
    /// exacto que cada componente implementa, nunca el conjunto entero de
    /// prohibidos. `ControlesBrida` envuelve `TextField` y `SecureField` con
    /// `.menuEdicionBrida`; `ComponentesBrida` estiliza la selección con el
    /// acento; `SuperposicionesBrida` no necesita ninguna exención porque su
    /// hoja, su diálogo y su menú contextual son propios.
    static let permitidos: [String: Set<String>] = [
        "ControlesBrida.swift": [reglaCampo],
        "ComponentesBrida.swift": [".textSelection("],
        "ComandosBrida.swift": [reglaMenuNativo],
        // Quita las del sistema para poner las de Brida.
        "BarrasDesplazamientoBrida.swift": [".scrollIndicators("],
    ]

    /// Sin exenciones pendientes: ya se aplicaron `.tooltipBrida`,
    /// `.barrasBrida()` y la quita de `.help(` en todo el árbol.
    static let exencionesPendientes: [String: Set<String>] = [:]

    static func infracciones(codigo: String, archivo: String, aplicarExenciones: Bool = true) -> [String] {
        let lineas = codigo.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        let util = lineas.joined(separator: "\n")
        var halladas: [String] = []

        for linea in lineas {
            for patron in prohibidos where linea.contains(patron) {
                halladas.append("\(patron) en «\(linea.trimmingCharacters(in: .whitespaces))»")
            }
            let esCasillaMetricas = linea.contains("\"Escribir métricas en archivo\"")
                || linea.contains("prometheus.escribir-archivo")
            if esCasillaMetricas, !linea.contains("InterruptorBrida(") {
                halladas.append(reglaCasillaMetricas)
            }
        }

        let menus = contar(#"(?<![A-Za-z0-9_])Menu\s*[({]|\.pickerStyle\(\s*\.menu|\.menuStyle\("#, en: util)
        if menus > 0 { halladas.append("\(reglaMenuNativo) (\(menus))") }

        let pickers = contar(#"(?<![A-Za-z0-9_])Picker\s*\("#, en: util)
        if pickers > 0 { halladas.append("\(reglaPicker) (\(pickers))") }

        let desplazables = contar(#"\b(ScrollView|List|TextEditor)\s*[({]"#, en: util)
        if desplazables > contar(#"\.barras(EnMargen)?Brida\("#, en: util) {
            halladas.append("\(reglaDesplazable) (\(desplazables))")
        }
        let campos = contar(#"\b(TextField|SecureField)\s*\("#, en: util)
        if campos > contar(#"\.menuEdicionBrida\b"#, en: util) {
            halladas.append("\(reglaCampo) (\(campos))")
        }

        guard aplicarExenciones else { return halladas }
        let exentas = (permitidos[archivo] ?? []).union(exencionesPendientes[archivo] ?? [])
        return halladas.filter { hallada in !exentas.contains { hallada.hasPrefix($0) } }
    }

    private static func contar(_ patron: String, en texto: String) -> Int {
        (try? NSRegularExpression(pattern: patron))?
            .numberOfMatches(in: texto, range: NSRange(texto.startIndex..., in: texto)) ?? 0
    }
}
