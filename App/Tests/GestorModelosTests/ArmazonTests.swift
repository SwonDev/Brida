//
//  ArmazonTests.swift — cabecera de cada sección, grupos de la barra lateral e interlineado
//

import AppKit
@testable import GestorModelosCore
import os
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Armazón", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ArmazonTests {
    /// La ventana entera fuera de pantalla, sin backend.
    private final class Escena {
        let estado: EstadoSecciones
        let fichas: GestorVentanasFicha
        let explorador: AlmacenExplorador
        /// El menú de la app, sobre los mismos objetos que la ventana.
        let menu: ComandosBrida
        let estadoMenu = EstadoVivoDelMenu()
        let almacen: AlmacenApp
        let host: NSHostingView<AnyView>
        let ventana: NSWindow

        init(seccion: String, tamano: NSSize = NSSize(width: 1200, height: 700), tema: TemaBrida? = nil,
             contenido: (@MainActor () -> AnyView)? = nil) throws {
            let defaults = DefaultsDePrueba.nuevo()
            let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("armazon-\(UUID().uuidString)")
            let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                     lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                                     ahora: Date.init, firmador: FirmadorFalsoBrida())
            self.almacen = almacen
            let estado = EstadoSecciones(defaults: defaults)
            estado.seccion = try #require(Seccion.todasPorId[seccion])
            self.estado = estado
            EstadoPrimeraEjecucion(defaults: defaults).ocultar()
            let fichas = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))
            let preferencias = PreferenciasApp(defaults: defaults)
            if let tema { preferencias.aspecto = AspectoBrida(tema: tema) }
            let panel = PanelGlobal()
            let explorador = AlmacenExplorador()
            self.fichas = fichas
            self.explorador = explorador
            menu = ComandosBrida(estado: estado, almacen: almacen, explorador: explorador, fichas: fichas,
                                 preferencias: preferencias, panel: panel, deshacer: PilaDeshacer(),
                                 menu: estadoMenu, ayudaAbierta: .constant(false))
            let raiz = RaizConEntorno(
                almacen: almacen, primeraEjecucion: EstadoPrimeraEjecucion(defaults: defaults),
                descargas: AlmacenDescargas(cliente: almacen.cliente, firmador: FirmadorFalsoBrida()),
                estado: estado, preferencias: preferencias, panel: panel,
                favoritos: AlmacenFavoritos(directorio: carpeta, semillaCaptura: false),
                comparador: ComparadorModelosAlmacen(defaults: defaults),
                gestorFichas: fichas,
                explorador: explorador, superposiciones: SuperposicionesBrida(),
                idioma: IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: false),
                menu: estadoMenu) {
                    if let contenido { contenido() } else { ShellView(estado: estado) }
                }
                .environment(AlmacenActualizaciones(cliente: almacen.cliente, firmador: FirmadorFalsoBrida()))
                .environment(AlmacenServicios())
                .defaultAppStorage(defaults)
            let marco = NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: tamano)
            host = NSHostingView(rootView: AnyView(raiz.frame(width: tamano.width, height: tamano.height)))
            ventana = NSWindow(contentRect: marco, styleMask: [.borderless], backing: .buffered, defer: false)
            ventana.isReleasedWhenClosed = false
            ventana.contentView = host
            ventana.orderBack(nil)
        }

        func cerrar() { ventana.contentView = nil; ventana.close() }

        func asentar(_ milisegundos: Int = 500) async throws {
            for _ in 0..<(milisegundos / 50) {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        /// Solo el título y el subtítulo de la sección, sin el fondo animado: los píxeles oscuros.
        func cabecera() throws -> [Bool] {
            try tinta(NSRect(x: Estilo.anchoNavegador + 8, y: 48, width: 700, height: 80))
        }

        func tinta(_ zona: NSRect) throws -> [Bool] {
            let mapa = try #require(host.bitmapImageRepForCachingDisplay(in: zona))
            host.cacheDisplay(in: zona, to: mapa)
            var tinta: [Bool] = []
            for y in stride(from: 0, to: mapa.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: mapa.pixelsWide, by: 2) {
                    let color = mapa.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                    tinta.append((color?.brightnessComponent ?? 1) < 0.7)
                }
            }
            return tinta
        }
    }

    private func distintos(_ a: [Bool], _ b: [Bool]) -> Int { zip(a, b).count { $0 != $1 } }

    @Test("Al cambiar de sección con el ratón, la cabecera es la de la sección abierta")
    func cabeceraDeLaSeccionAbierta() async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        var referencias: [String: [Bool]] = [:]
        for id in ["cuentas", "x", "favoritos"] {
            let directa = try Escena(seccion: id)
            defer { directa.cerrar() }
            directa.host.appearance = NSAppearance(named: .aqua)
            try await directa.asentar()
            referencias[id] = try directa.cabecera()
            #expect(try #require(referencias[id]).contains(true), "la cabecera de \(id) no se pintó")
        }
        let escena = try Escena(seccion: "favoritos")
        defer { escena.cerrar() }
        escena.host.appearance = NSAppearance(named: .aqua)
        try await escena.asentar()
        for id in ["cuentas", "x", "cuentas", "favoritos", "x", "favoritos"] {
            let destino = try #require(Seccion.todasPorId[id])
            withAnimation(MovimientoBrida.muelle(.estandar)) { escena.estado.seleccionar(destino) }
            try await escena.asentar()
            let diferencia = distintos(try escena.cabecera(), try #require(referencias[id]))
            #expect(diferencia < 40, "\(id): \(diferencia) puntos distintos; lleva el subtítulo de otra sección")
        }
    }

    @Test("En la ventana de fábrica, las 21 secciones de la barra lateral caben enteras con todos los grupos abiertos")
    func barraLateralEntera() async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let escena = try Escena(seccion: "inicio", tamano: NSSize(width: 1280, height: 800), tema: .vidrio)
        defer { escena.cerrar() }
        for grupo in GrupoSeccion.allCases where escena.estado.gruposPlegados.contains(grupo) { escena.estado.alternarGrupo(grupo) }
        try await escena.asentar(300)
        func todos(_ vista: NSView) -> [NSScrollView] { ((vista as? NSScrollView).map { [$0] } ?? []) + vista.subviews.flatMap(todos) }
        let barra = try #require(todos(escena.host).first { $0.convert($0.bounds, to: escena.host).maxX <= Estilo.anchoNavegador + 1 })
        let contenido = try #require(barra.documentView).frame.height
        #expect(contenido > 600, "no están las 21 filas")
        #expect(contenido <= barra.contentView.bounds.height, "sobran \(contenido - barra.contentView.bounds.height) pt: la última fila sale cortada")
    }

    @Observable fileprivate final class Lectura { var texto = "Lo primero" }

    private struct SeccionQueLee: View {
        let lectura: Lectura
        var body: some View { Color.clear.cabeceraBrida(subtitulo: lectura.texto) }
    }

    @Test("Con dos secciones vivas a la vez, la que recibe datos no escribe en la cabecera de la otra")
    func cabecerasIndependientes() async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let sale = Lectura(), entra = Lectura()
        entra.texto = "Preferencias"
        let escena = try Escena(seccion: "inicio") {
            AnyView(HStack(spacing: 0) {
                MarcoSeccion(titulo: "Cuentas") { EmptyView() } contenido: { SeccionQueLee(lectura: sale) }.frame(width: 600)
                MarcoSeccion(titulo: "Ajustes") { EmptyView() } contenido: { SeccionQueLee(lectura: entra) }.frame(width: 600)
            }.background(Color.white))
        }
        defer { escena.cerrar() }
        escena.host.appearance = NSAppearance(named: .aqua)
        let zonas = [NSRect(x: 0, y: 0, width: 590, height: 120), NSRect(x: 600, y: 0, width: 590, height: 120)]
        try await escena.asentar()
        let antes = try zonas.map(escena.tinta)
        sale.texto = "Una cuenta solo se vincula con su token"
        try await escena.asentar()
        let despues = try zonas.map(escena.tinta)
        #expect(distintos(antes[0], despues[0]) > 40, "la sección que lee tiene que enseñar su texto nuevo")
        #expect(distintos(antes[1], despues[1]) == 0, "la otra lleva el subtítulo de la que lee")
    }

    @Test("El armazón no guarda la cabecera: la lleva cada sección")
    func elArmazonNoComparteLaCabecera() throws {
        let fuente = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/GestorModelos/ShellView.swift"), encoding: .utf8)
        #expect(fuente.contains("MarcoSeccion(titulo:"))
        #expect(!fuente.contains("DatosCabecera()") && !fuente.contains("ClaveCabecera"))
    }

    // MARK: - Lo que abre el menú

    /// Cuánto se ha bajado en Ajustes, de 0 (arriba) a 1 (abajo del todo).
    private func recorrido(_ vista: NSView) -> CGFloat {
        func desplazables(_ vista: NSView) -> [NSScrollView] {
            (vista as? NSScrollView).map { [$0] } ?? vista.subviews.flatMap(desplazables)
        }
        let largo = desplazables(vista).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        guard let largo, let documento = largo.documentView else { return 0 }
        let sobra = documento.frame.height - largo.contentView.bounds.height
        return sobra > 0 ? largo.contentView.bounds.origin.y / sobra : 0
    }

    @Test("«Acerca de» y las copias llevan a su ficha de Ajustes, también con Ajustes ya abierto",
          arguments: ["favoritos", "ajustes"])
    func elMenuLlevaALaFicha(desde: String) async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let escena = try Escena(seccion: desde)
        defer { escena.cerrar() }
        try await escena.asentar()
        escena.menu.ejecutar(.exportar)
        try await escena.asentar(2500)
        // Con el equipo cargado, Ajustes tarda más en montarse y en bajar hasta la ficha.
        for _ in 0..<60 where recorrido(escena.host) <= 0.9 { try await escena.asentar(300) }
        #expect(escena.estado.seccion.id == "ajustes")
        #expect(escena.estado.solicitudControlUI == nil, "Ajustes no atendió lo que pidió el menú")
        let copia = recorrido(escena.host)
        #expect(copia > 0.9, "la ficha de copias es la última: \(copia)")
        escena.menu.ejecutar(.acercarAcercaDe)
        try await escena.asentar(1500)
        for _ in 0..<60 where recorrido(escena.host) >= copia - 0.02 { try await escena.asentar(300) }
        let acerca = recorrido(escena.host)
        #expect(acerca > 0.3 && acerca < copia - 0.02, "«Acerca de» está por encima: \(acerca)")
    }

    @Test("«Nueva ventana de ficha» saca la ficha que se está viendo, y deja de hacerlo al cerrarla", arguments: [
        ("hf_buscar_exito", IdFichaModelo.Origen.hf), ("civitai_buscar_exito", .civitai),
    ])
    func elMenuSacaLaFichaALaVista(fixture: String, origen: IdFichaModelo.Origen) async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let item = try #require(try Fixture.decodificar(RespuestaExplorar.self, fixture).items.first)
        let escena = try Escena(seccion: "inicio") {
            origen == .hf ? AnyView(FichaHF(cerrar: {})) : AnyView(FichaCivitai(cerrar: {}))
        }
        defer { escena.cerrar() }
        try await escena.asentar(200)
        escena.menu.ejecutar(.nuevaVentanaFicha)
        #expect(escena.fichas.solicitud == nil)
        escena.explorador.ficha = EstadoFicha(fase: .listo, item: item)
        try await escena.asentar()
        escena.menu.ejecutar(.nuevaVentanaFicha)
        let pedida = try #require(escena.fichas.solicitud)
        #expect(pedida.valido)
        #expect(pedida.origen == origen)
        #expect(pedida.referencia == item.id)
        escena.explorador.cerrarFicha()
        try await escena.asentar()
        #expect(escena.fichas.fichaALaVista == nil)
    }

    @Test("El menú sigue lo que enseña y no se rehace porque una sección empiece a leer")
    func elMenuSigueALaApp() async throws {
        let escena = try Escena(seccion: "favoritos")
        defer { escena.cerrar() }
        try await escena.asentar(200)
        #expect(escena.estadoMenu.valor.hayModelos, "sin leer el Inventario no se dice que no haya modelos")
        #expect(escena.estadoMenu.valor.modoVista == ModoVistaCivitai.valorInicial)

        let cambio = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking { _ = escena.estadoMenu.valor } onChange: { cambio.withLock { $0 = true } }
        for _ in 0..<5 {
            escena.almacen.uso.refrescando.toggle()
            escena.almacen.motoresCatalogo.fase = .listo
            try await escena.asentar(50)
        }
        let rehecho = cambio.withLock { $0 }
        #expect(!rehecho, "una lectura ha rehecho el menú")

        escena.almacen.inventario.valor = []
        let otra: ModoVistaCivitai = ModoVistaCivitai.valorInicial == .lista ? .rejilla : .lista
        escena.estado.persistirModoVistaCivitai(otra)
        escena.estado.seleccionarColumnas(.detailOnly)
        try await escena.asentar(200)
        #expect(!escena.estadoMenu.valor.hayModelos)
        #expect(escena.estadoMenu.valor.modoVista == otra)
        #expect(escena.estadoMenu.valor.columnas == .detailOnly)
    }

    @Test("«Borrar tablero» pregunta en un diálogo y solo borra al confirmarlo")
    func borrarTableroPregunta() async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        ClienteAccesibilidadPrueba.declarar(true)
        defer { ClienteAccesibilidadPrueba.declarar(false) }
        let organizacion = AlmacenOrganizacionGaleria(almacenamiento: DefaultsDePrueba.nuevo())
        let galeria = AlmacenGaleria(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }), organizacion: organizacion)
        let id = try #require(organizacion.crearTablero(nombre: "Retratos"))
        let escena = try Escena(seccion: "galeria") {
            AnyView(VistaGaleria(estado: EstadoSecciones(defaults: DefaultsDePrueba.nuevo()), almacen: galeria)
                .overlay { CapaSuperposiciones() })
        }
        defer { escena.cerrar() }
        try await escena.asentar()
        galeria.filtroOrganizacion = .tablero(id)
        try await escena.asentar()
        let borrar = TextosZona02b.texto("zona02b.galeriavistagaleriaswift.067")
        let deLaBarra = try #require(botones(borrar, en: escena.host).first)
        let marco = Self.marco(deLaBarra)
        _ = deLaBarra.perform(Self.pulsacion)
        try await escena.asentar()
        #expect(organizacion.estado.tableros.map(\.id) == [id], "el primer clic no borra")
        _ = try #require(botones(borrar, en: escena.host).first { Self.marco($0) != marco }, "no se abrió el diálogo")
            .perform(Self.pulsacion)
        try await escena.asentar()
        #expect(organizacion.estado.tableros.isEmpty)
        #expect(galeria.tableroPendienteBorrar == nil)
    }

    private static let pulsacion = NSSelectorFromString("accessibilityPerformPress")

    private static func marco(_ nodo: NSObject) -> NSRect { nodo.value(forKey: "accessibilityFrame") as? NSRect ?? .zero }

    private func botones(_ etiqueta: String, en nodo: NSObject, profundidad: Int = 0) -> [NSObject] {
        guard profundidad < 40 else { return [] }
        if EscenaArbol.texto(nodo, "accessibilityLabel") == etiqueta,
           EscenaArbol.texto(nodo, "accessibilityRole") == NSAccessibility.Role.button.rawValue { return [nodo] }
        guard nodo.responds(to: NSSelectorFromString("accessibilityChildren")) else { return [] }
        return (nodo.value(forKey: "accessibilityChildren") as? [NSObject] ?? [])
            .flatMap { botones(etiqueta, en: $0, profundidad: profundidad + 1) }
    }

    // MARK: - Grupos de la barra lateral

    @Test("Crear empieza a la vista y se recuerda lo que la persona pliega")
    func gruposRecordados() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let primera = EstadoSecciones(defaults: defaults)
        #expect(primera.gruposPlegados == [.modelos, .sistema, .cuenta, .buscar])
        primera.alternarGrupo(.crear)
        primera.alternarGrupo(.sistema)

        let segunda = EstadoSecciones(defaults: defaults)
        #expect(segunda.gruposPlegados == [.crear, .modelos, .cuenta, .buscar])
        // Abrir una sección enseña su grupo, pero no cambia lo que la persona dejó plegado.
        segunda.seccion = try #require(Seccion.todasPorId["estudio"])
        #expect(!segunda.gruposPlegados.contains(.crear))
        segunda.seccion = .inicio
        defaults.set("inicio", forKey: "seccionSeleccionada")
        #expect(EstadoSecciones(defaults: defaults).gruposPlegados.contains(.crear))
    }

    @Test("El bloque de la selección solo se desliza entre filas seguidas del mismo grupo")
    func filasContiguas() throws {
        func seccion(_ id: String) throws -> Seccion { try #require(Seccion.todasPorId[id]) }
        #expect(Seccion.sonContiguas(try seccion("estudio"), try seccion("galeria")))
        #expect(!Seccion.sonContiguas(try seccion("estudio"), try seccion("asistente")))
        #expect(!Seccion.sonContiguas(.inicio, try seccion("estudio")))
    }

    // MARK: - Interlineado

    @Test("Los textos de lectura llevan línea y media, y los de una línea miden lo de siempre")
    func interlineado() throws {
        _ = FuentesBrida.registrar()
        // El tamaño de letra es global y otra suite puede tenerlo en grande a la vez.
        let tamano = Estilo.tamanoActual
        Estilo.tamanoActual = .estandar
        defer { Estilo.tamanoActual = tamano }
        let frase = "Una explicación que ocupa varias líneas para medir el salto entre ellas. "
        func alto(_ texto: String, _ rol: Estilo.TextoLectura?, _ fuente: Font) -> CGFloat {
            let base = Text(texto)
            let vista = rol.map { AnyView(base.font($0)) } ?? AnyView(base.font(fuente))
            return NSHostingView(rootView: vista.frame(width: 240, alignment: .leading)).fittingSize.height
        }
        for (rol, token, puntos) in [(Estilo.RolTexto.cuerpo, Estilo.cuerpo, 13.0), (.descripcion, Estilo.descripcion, 12),
                                     (.ayuda, Estilo.ayuda, 11)] {
            let fuente = Estilo.fuente(rol)
            #expect(alto("Una", token, fuente) == alto("Una", nil, fuente))
            let largo = String(repeating: frase, count: 6)
            let lineas = (alto(largo, nil, fuente) / alto("Una", nil, fuente)).rounded()
            let porLinea = alto(largo, token, fuente) / lineas
            #expect((1.4...1.56).contains(porLinea / puntos), "\(rol): \(porLinea) pt por línea a \(puntos) pt")
        }
    }
}
