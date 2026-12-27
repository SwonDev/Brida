//
//  RecorridoTecladoTests.swift — hojas que siguen al dato vivo y recorrido de teclado
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Escena fuera de pantalla con árbol de accesibilidad real para pulsar y leer lo que anuncia.
@MainActor
final class EscenaArbol {
    let ventana: NSWindow
    let host: NSHostingView<AnyView>
    private var clienteAccesibilidadActivo = false

    init<V: View>(_ vista: V, ancho: CGFloat = 1100, alto: CGFloat = 800) {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        ClienteAccesibilidadPrueba.declarar(true)
        clienteAccesibilidadActivo = true
        let raiz = vista.frame(width: ancho, height: alto)
        host = NSHostingView(rootView: AnyView(raiz))
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: ancho, height: alto),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        ventana.orderBack(nil)
    }

    func cerrar() {
        ventana.orderOut(nil)
        ventana.contentView = nil
        if clienteAccesibilidadActivo {
            ClienteAccesibilidadPrueba.declarar(false)
            clienteAccesibilidadActivo = false
        }
    }

    private func vuelta(_ ms: Int = 15) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(Double(ms) / 1000))
    }

    func asentar(_ veces: Int = 3) async throws {
        for _ in 0..<veces {
            vuelta()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func texto(_ nodo: NSObject, _ clave: String) -> String? {
        nodo.responds(to: NSSelectorFromString(clave)) ? nodo.value(forKey: clave) as? String : nil
    }

    func descendientes(_ nodo: NSObject? = nil, profundidad: Int = 0) -> [NSObject] {
        guard profundidad < 40 else { return [] }
        let base = nodo ?? host
        let selector = NSSelectorFromString("accessibilityChildren")
        let hijos = base.responds(to: selector) ? base.value(forKey: "accessibilityChildren") as? [NSObject] : nil
        return [base] + (hijos ?? []).flatMap { descendientes($0, profundidad: profundidad + 1) }
    }

    var textos: [String] {
        descendientes().flatMap { [Self.texto($0, "accessibilityLabel"), Self.texto($0, "accessibilityValue")] }.compactMap { $0 }
    }

    func nodo(etiqueta: String) -> NSObject? {
        descendientes().first { Self.texto($0, "accessibilityLabel") == etiqueta }
    }

    @discardableResult
    func pulsar(_ etiqueta: String) -> Bool {
        guard let nodo = nodo(etiqueta: etiqueta) else { return false }
        _ = nodo.perform(NSSelectorFromString("accessibilityPerformPress"))
        return true
    }

    func esperar(_ segundos: Double = 10, hasta condicion: () -> Bool) async -> Bool {
        let limite = ContinuousClock.now + .seconds(segundos)
        while ContinuousClock.now < limite {
            if condicion() { return true }
            try? await asentar(1)
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condicion()
    }
}

/// Cliente de entrenamiento mínimo: solo entrega el estado con un adaptador publicado.
nonisolated final class ClienteEntrenamientoRecorrido: ClienteEntrenamientoLoRA, @unchecked Sendable {
    struct SinUso: Error {}
    let estadoJSON: String

    init(estadoJSON: String) { self.estadoJSON = estadoJSON }

    func estadoEntrenamientoLoRA() async throws -> RespuestaEstadoEntrenamientoLoRA {
        try JSONDecoder().decode(RespuestaEstadoEntrenamientoLoRA.self, from: Data(estadoJSON.utf8))
    }

    func planificarEntrenamientoLoRA(_ entrada: EntradaEntrenamientoLoRA) async throws -> RespuestaPlanEntrenamientoLoRA {
        throw SinUso()
    }

    func lanzarEntrenamientoLoRA(_ entrada: EntradaEntrenamientoLoRA) async throws -> RespuestaTrabajoEntrenamientoLoRA {
        throw SinUso()
    }

    func pausarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA { throw SinUso() }
    func reanudarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA { throw SinUso() }
    func cancelarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA { throw SinUso() }
}

/// Ejecutor doble de Cuentas: entrega las respuestas fijadas de leer y comprobar.
nonisolated final class EjecutorCuentasRecorrido: EjecutorBackend, @unchecked Sendable {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let fixture: String
        switch orden {
        case .cuentas: fixture = "cuentas_exito"
        case .cuentaComprobar: fixture = "cuenta_comprobar_valida"
        default: throw ErrorBackend.datosNoValidos("orden inesperada")
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(fixture))
    }
}

private struct RaizLoRA: View {
    let almacen: AlmacenEstudio
    let entrenamiento: AlmacenEntrenamientoLoRA
    let superposiciones: SuperposicionesBrida

    var body: some View {
        ZStack {
            Color.clear
            LoRAEstudio(almacen: almacen, entrenamiento: entrenamiento)
            CapaSuperposiciones()
        }
        .environment(superposiciones)
        .environment(\.reducirMovimientoBrida, true)
    }
}

private struct RaizCuentas: View {
    let almacen: AlmacenApp
    let superposiciones: SuperposicionesBrida
    let defaults: UserDefaults
    let idioma: IdiomaApp

    var body: some View {
        ZStack {
            VistaCuentas()
            CapaSuperposiciones()
        }
        .environment(almacen)
        .environment(superposiciones)
        .environment(PreferenciasApp(defaults: defaults))
        .environment(idioma)
        .environment(\.locale, idioma.locale)
        .environment(\.reducirMovimientoBrida, true)
        .defaultAppStorage(defaults)
    }
}

@Suite("Recorrido de teclado · hojas vivas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RecorridoTecladoTests {
    private func almacenEstudio(_ recursos: RespuestaRecursosGenerar?) throws -> AlmacenEstudio {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("recorrido-lora-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let almacen = AlmacenEstudio(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                     raizGaleria: carpeta, firmador: FirmadorFalsoBrida())
        almacen.recursos = recursos
        return almacen
    }

    private func estadoConAdaptador(_ id: String) -> String {
        """
        {"version_contrato":1,"estado":"ok","error":null,
         "recetas":[{"id":"krea2-raw-lora","nombre":"Krea 2 Raw · LoRA q8",
           "base":{"repo":"krea/Krea-2-Raw","gated":true,"licencia":"LicenseRef-krea-2-community-license","bytes_aprox":35700000000}}],
         "runtime":{"instalado":true,"version":"0.24.0","entrenador":true,"motivo":null},
         "espacio":{"suficiente":true,"necesario_bytes":63107068493,"disponible_bytes":496265768960,"motivo":null},
         "memoria":{"estado":"sin_dato","medicion":null,"nota":"sin dato en este Mac"},
         "trabajos":[],
         "adaptadores":[{"id":"\(id)","nombre":"fantasma","sha256":"aabbcc","receta":"krea2-raw-lora",
           "base":"krea/Krea-2-Raw","licencia":"LicenseRef-krea-2-community-license","familia":"krea2",
           "publicado":"2026-12-13T00:00:00"}]}
        """
    }

    @Test("La biblioteca de LoRA con la hoja abierta sigue al almacén")
    func bibliotecaDeLoRAViva() async throws {
        let recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_real")
        let nombreVisible = try #require(recursos.recursos.first { $0.esLoRA }?.nombre)
        let almacen = try almacenEstudio(recursos)
        let entrenamiento = AlmacenEntrenamientoLoRA(cliente: ClienteEntrenamientoRecorrido(estadoJSON: estadoConAdaptador("loras/fantasma")))
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let escena = EscenaArbol(RaizLoRA(almacen: almacen, entrenamiento: entrenamiento, superposiciones: superposiciones))
        defer { escena.cerrar() }
        try await escena.asentar()

        let etiquetaBiblioteca = TextosZona02c.t("estudio.lora.abrir-biblioteca")
        let abierta = await escena.esperar { escena.pulsar(etiquetaBiblioteca) }
        #expect(abierta, "La hoja de la biblioteca se abre desde su botón")
        let aparece = await escena.esperar { superposiciones.capas.count == 1 && escena.textos.contains(nombreVisible) }
        #expect(aparece, "La biblioteca abierta muestra la LoRA de la biblioteca: \(escena.textos.prefix(20))")

        almacen.recursos = nil
        let vacia = TextosZona02c.t("estudio.lora.biblioteca-vacia")
        let sigue = await escena.esperar { escena.textos.contains(vacia) && !escena.textos.contains(nombreVisible) }
        #expect(sigue, "Con la hoja abierta, quitar los recursos deja la biblioteca vacía sin cerrarla")
        #expect(superposiciones.capas.count == 1, "La hoja sigue abierta mientras se repinta")
    }

    @Test("El aviso de «Entrenar» aparece con la hoja ya abierta al probar un adaptador ausente")
    func avisoDeEntrenamientoVivo() async throws {
        let recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_real")
        let almacen = try almacenEstudio(recursos)
        let idAdaptador = "loras/fantasma"
        let entrenamiento = AlmacenEntrenamientoLoRA(cliente: ClienteEntrenamientoRecorrido(estadoJSON: estadoConAdaptador(idAdaptador)))
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let escena = EscenaArbol(RaizLoRA(almacen: almacen, entrenamiento: entrenamiento, superposiciones: superposiciones))
        defer { escena.cerrar() }
        try await escena.asentar()

        let etiquetaEntrenar = TextosBrida.texto("lora.etiqueta-entrenar", respaldo: "Train a LoRA with mflux 0.24.0 on Krea 2 Raw")
        let abierta = await escena.esperar { escena.pulsar(etiquetaEntrenar) }
        #expect(abierta, "La hoja de entrenamiento se abre desde su botón")
        let probar = TextosBrida.texto("lora.probar-estudio", respaldo: "Try in Studio")
        let conPanel = await escena.esperar { superposiciones.capas.count == 1 && escena.textos.contains(probar) }
        #expect(conPanel, "El panel carga el adaptador publicado y ofrece probarlo: \(escena.textos.prefix(30))")

        #expect(escena.pulsar(probar), "El botón «Probar en Studio» se pulsa")
        let aviso = TextosZona02c.t("estudio.lora.adaptador-no-biblioteca")
        let visible = await escena.esperar { escena.textos.contains(aviso) }
        #expect(visible, "El aviso se ve en la hoja abierta; sin él, la persona no sabe por qué no se añadió")
        #expect(superposiciones.capas.count == 1, "La hoja sigue abierta para reintentar")
    }

    @Test("La hoja de detalle de una cuenta enseña el resultado de Comprobar sin cerrarse")
    func detalleDeCuentaVivo() async throws {
        let defaults = DefaultsDePrueba.nuevo()
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorCuentasRecorrido()),
                                lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                                ahora: Date.init, firmador: FirmadorFalsoBrida())
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria())
        let escena = EscenaArbol(RaizCuentas(almacen: almacen, superposiciones: superposiciones,
                                            defaults: defaults, idioma: idioma))
        defer { escena.cerrar() }
        try await escena.asentar()

        let menu = PresentadorMenuBrida.compartido
        menu.mostrarEnPantalla = false
        defer { menu.cerrar(animar: false); menu.mostrarEnPantalla = true }
        let etiquetaMas = TextosZona02c.t("cuentas.mas-accesible", Proveedor.hf.etiqueta)
        let listo = await escena.esperar { almacen.cuentas.fase == .listo && escena.nodo(etiqueta: etiquetaMas) != nil }
        #expect(listo, "La cuenta vinculada ofrece «Más»")
        #expect(escena.pulsar(etiquetaMas), "«Más» se pulsa")
        #expect(menu.acciones.map(\.titulo) == ["cuentas.detalle", "cuentas.cambiar-cuenta", "cuentas.desvincular"].map { TextosZona02c.t($0) },
                "Lo que estaba en la fila sigue a un clic")
        let detalle = try #require(menu.acciones.first)
        menu.cerrar(animar: false)
        detalle.accion()

        let comprobar = TextosZona02c.t("cuentas.comprobar-estado")
        let abierta = await escena.esperar { superposiciones.capas.count == 1 && escena.textos.contains(comprobar) }
        #expect(abierta, "La hoja de detalle está abierta y ofrece Comprobar: \(escena.textos.prefix(30))")
        #expect(escena.pulsar(comprobar), "El botón Comprobar de la hoja se pulsa")

        let hayResultado = await escena.esperar { almacen.comprobacionesCuenta[.hf] != nil && almacen.comprobandoCuenta == nil }
        #expect(hayResultado, "El almacén completa la comprobación")
        let resumen = try #require(almacen.comprobacionesCuenta[.hf]?.resumen)
        let visible = await escena.esperar { escena.textos.contains(resumen) }
        #expect(visible, "El resultado de Comprobar aparece en la hoja abierta sin cerrarla")
        #expect(superposiciones.capas.count == 1, "La hoja sigue abierta")
    }

}

// MARK: - Armazón: Tab por las 21 secciones y letra grande

final class VentanaArmazon: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
    /// Con barra de título, macOS la traería a la pantalla: se queda donde se pide, fuera de la vista.
    override func constrainFrameRect(_ marco: NSRect, to pantalla: NSScreen?) -> NSRect { marco }
}

/// Escena del armazón completo con el árbol de accesibilidad activo.
@MainActor
final class EscenaArmazon {
    struct Nodo {
        let rol: String
        let etiqueta: String
        let valor: String
        let marco: NSRect
        /// Parte del marco que queda dentro de la ventana y de sus áreas de desplazamiento.
        let visible: NSRect
        let enScroll: Bool
        var texto: String { etiqueta.isEmpty ? valor : etiqueta }
    }

    let estado: EstadoSecciones
    let ventana: NSWindow
    let host: NSHostingView<AnyView>
    let ancho: CGFloat
    let alto: CGFloat

    /// Todo lo que la escena guarda; se borra al cerrarla.
    private let carpeta: URL

    /// `borrador` es la sesión del Estudio que quedó sin resolver la última vez.
    init(seccion: String, ancho: CGFloat = 1200, alto: CGFloat = 800,
         tamano: Estilo.TamanoTexto = .estandar, codigoIdioma: String = "es", tema: TemaBrida? = nil, conTitulo: Bool = false,
         borrador: SnapshotRecuperacionEstudio? = nil, marcador: Color? = nil, conPaleta: Bool = false, preparar: (AlmacenesEstudio) -> Void = { _ in }) {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        ClienteAccesibilidadPrueba.declarar(true)
        let defaults = DefaultsDePrueba.nuevo()
        if tamano != .estandar { defaults.set(tamano.rawValue, forKey: "tamanoTexto") }
        if let tema { defaults.set(BaseEstilo(tema).rawValue, forKey: PreferenciasAspecto.claveTema) }
        // macOS no deja fotografiar su cristal: con él, la foto de la ventana sale vacía y ningún aro se vería.
        defaults.set(0, forKey: PreferenciasAspecto.claveCristal)
        Estilo.tamanoActual = tamano
        carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("recorrido-armazon-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                             lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: Date.init, firmador: FirmadorFalsoBrida())
        let estudio = AlmacenesEstudio.propios(en: carpeta, cliente: app.cliente)
        if let borrador { estudio.estudio.almacenRecuperacion.guardar(borrador) }
        preparar(estudio)
        let estadoLocal = EstadoSecciones(defaults: defaults)
        estadoLocal.seccion = Seccion.todasPorId[seccion] ?? .inicio
        EstadoPrimeraEjecucion(defaults: defaults).ocultar()
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigoIdioma), activar: true)
        estado = estadoLocal
        self.ancho = ancho
        self.alto = alto
        let raiz = RaizConEntorno(
            almacen: app, primeraEjecucion: EstadoPrimeraEjecucion(defaults: defaults),
            descargas: AlmacenDescargas(cliente: app.cliente, firmador: FirmadorFalsoBrida()),
            estado: estadoLocal, preferencias: PreferenciasApp(defaults: defaults), panel: PanelGlobal(),
            favoritos: AlmacenFavoritos(directorio: carpeta, semillaCaptura: false),
            comparador: ComparadorModelosAlmacen(defaults: defaults),
            gestorFichas: GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults)),
            explorador: AlmacenExplorador(), superposiciones: SuperposicionesBrida(),
            idioma: idioma) {
                ShellView(estado: estadoLocal)
                    .hojaBrida(isPresented: .constant(conPaleta), titulo: "Paleta", animar: false, anchoMaximo: 760, pieFijo: true,
                               velo: SuperposicionesBrida.Capa.veloDePaleta) { PanelBusquedaVista() }
            }
            .environment(AlmacenActualizaciones(cliente: app.cliente, firmador: FirmadorFalsoBrida()))
            .environment(AlmacenServicios())
            .environment(\.almacenesEstudio, estudio)
            .environment(\.fondoMarcador, marcador)
            .environment(\.locale, idioma.locale)
            .defaultAppStorage(defaults)
        host = NSHostingView(rootView: AnyView(raiz.frame(width: ancho, height: alto)))
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        ventana = VentanaArmazon(contentRect: NSRect(x: -30_000, y: -30_000, width: ancho, height: alto),
                                 styleMask: conTitulo ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                                     : [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.titlebarAppearsTransparent = conTitulo
        ventana.titleVisibility = conTitulo ? .hidden : .visible
        ventana.contentView = host
        ventana.orderBack(nil)
    }

    func cerrar() {
        ventana.contentView = nil
        ventana.close()
        RegistroIdiomaActivo.compartido.restablecer()
        ClienteAccesibilidadPrueba.declarar(false)
        Estilo.tamanoActual = .estandar
        try? FileManager.default.removeItem(at: carpeta)
    }

    func asentar(_ ms: Int = 300) async {
        for _ in 0..<max(1, ms / 50) {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
        }
        ventana.recalculateKeyViewLoop()
    }

    func marco(_ v: NSView) -> CGRect { v.convert(v.bounds, to: host) }

    func etiqueta(_ v: NSView) -> String {
        let sel = NSSelectorFromString("accessibilityLabel")
        if v.responds(to: sel), let s = v.value(forKey: "accessibilityLabel") as? String, !s.isEmpty { return s }
        return String(describing: type(of: v))
    }

    private func axValor(_ n: NSObject, _ clave: String) -> Any? {
        let sel = NSSelectorFromString(clave)
        guard n.responds(to: sel) else { return nil }
        return n.value(forKey: clave)
    }

    private func marcoAX(_ n: NSObject) -> NSRect? {
        let sel = NSSelectorFromString("accessibilityFrame")
        guard n.responds(to: sel), let metodo = class_getInstanceMethod(type(of: n), sel) else { return nil }
        typealias Func = @convention(c) (AnyObject, Selector) -> NSRect
        let imp = unsafeBitCast(method_getImplementation(metodo), to: Func.self)
        let r = imp(n, sel)
        guard r.origin.x.isFinite, r.origin.y.isFinite, r.width.isFinite, r.height.isFinite else { return nil }
        return r
    }

    /// Nodos de texto y control del árbol de accesibilidad, con su marco relativo a la ventana.
    func nodos() -> [Nodo] {
        var salida: [Nodo] = []
        var visitados = Set<ObjectIdentifier>()
        var explorados = 0
        let ventanaRect = NSRect(x: 0, y: 0, width: ancho, height: alto)
        func rec(_ n: NSObject, _ prof: Int, _ clip: NSRect, _ enScroll: Bool) {
            guard prof < 40, explorados < 4000 else { return }
            explorados += 1
            if !visitados.insert(ObjectIdentifier(n)).inserted { return }
            let hijos = (axValor(n, "accessibilityChildren") as? [NSObject]) ?? []
            let et = (axValor(n, "accessibilityLabel") as? String) ?? ""
            let val = (axValor(n, "accessibilityValue") as? String) ?? ""
            let rol = (axValor(n, "accessibilityRole") as? String) ?? ""
            var siguienteClip = clip
            var siguienteScroll = enScroll
            if rol == "AXScrollArea", let cuadro = marcoAX(n) {
                let rel = NSRect(x: cuadro.minX - ventana.frame.minX, y: cuadro.minY - ventana.frame.minY,
                                 width: cuadro.width, height: cuadro.height)
                if rel.width > 0 && rel.height > 0 {
                    // El área misma no puede quedarse fuera de la ventana; su contenido sí puede desplazarse.
                    salida.append(Nodo(rol: rol, etiqueta: "", valor: "", marco: rel,
                                       visible: rel.intersection(clip), enScroll: enScroll))
                }
                siguienteClip = clip.intersection(rel)
                siguienteScroll = true
            }
            if hijos.isEmpty, !et.isEmpty || !val.isEmpty, let cuadro = marcoAX(n) {
                let rel = NSRect(x: cuadro.minX - ventana.frame.minX, y: cuadro.minY - ventana.frame.minY,
                                 width: cuadro.width, height: cuadro.height)
                if rel.width > 0 && rel.height > 0 {
                    salida.append(Nodo(rol: rol, etiqueta: et, valor: val, marco: rel,
                                       visible: rel.intersection(siguienteClip), enScroll: enScroll))
                }
            }
            for h in hijos { rec(h, prof + 1, siguienteClip, siguienteScroll) }
        }
        rec(host, 0, ventanaRect, false)
        return salida
    }

    static let rolesTexto: Set<String> = ["AXStaticText", "AXButton", "AXHeading", "AXTextField", "AXCheckBox",
                                          "AXPopUpButton", "AXRadioButton", "AXLink", "AXMenuButton", "AXSlider"]

    /// Lo que no cabe en la ventana o se pisa con otro texto o control.
    func problemasDeEncaje() -> [String] {
        let lista = nodos()
        var salida: [String] = []
        for n in lista {
            let esArea = n.rol == "AXScrollArea"
            guard Self.rolesTexto.contains(n.rol) || esArea else { continue }
            // Lo que vive dentro de un área de desplazamiento puede quedar fuera hasta que se desplaza;
            // el área misma, no.
            if (esArea || !n.enScroll) && (n.marco.maxX > ancho + 1 || n.marco.minX < -1) {
                let nombre = esArea ? "área con desplazamiento" : String(n.texto.prefix(40))
                salida.append("SALE [\(n.rol)] \(nombre) \(n.marco.integral)")
            }
        }
        let visibles = lista.filter { n in
            guard Self.rolesTexto.contains(n.rol), n.visible.width > 1, n.visible.height > 1 else { return false }
            return n.visible.width * n.visible.height >= 0.5 * n.marco.width * n.marco.height
        }
        for i in 0..<visibles.count {
            for j in (i + 1)..<visibles.count {
                let a = visibles[i], b = visibles[j]
                let cruce = a.visible.intersection(b.visible)
                guard !cruce.isNull, cruce.width > 3, cruce.height > 3 else { continue }
                let menor = min(a.visible.width * a.visible.height, b.visible.width * b.visible.height)
                guard cruce.width * cruce.height > 0.3 * menor else { continue }
                // Un botón y su etiqueta interior repetida no son un piso real.
                if a.texto == b.texto && abs(a.marco.width - b.marco.width) < 2 { continue }
                salida.append("PISA [\(a.rol)] \(a.texto.prefix(30)) \(a.visible.integral) x [\(b.rol)] \(b.texto.prefix(30)) \(b.visible.integral)")
            }
        }
        return salida
    }
}

@Suite("Recorrido de teclado · armazón", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RecorridoTecladoArmazonTests {

    @Test("Tab recorre las 21 secciones y el contenido de cada una sin atrapar el foco")
    func tabRecorreLas21Secciones() async throws {
        var fallos: [String] = []
        let anchoNavegador = Estilo.anchoNavegador
        for seccion in Seccion.todas {
            let escena = EscenaArmazon(seccion: seccion.id)
            await escena.asentar(400)
            for grupo in GrupoSeccion.allCases where escena.estado.gruposPlegados.contains(grupo) {
                escena.estado.alternarGrupo(grupo)
            }
            await escena.asentar(250)
            escena.ventana.makeFirstResponder(nil)
            escena.ventana.recalculateKeyViewLoop()
            var marcos: [CGRect] = []
            var barra: [String] = []
            var rechazados = 0
            var cerrado = false
            var vistos = Set<ObjectIdentifier>()
            var cursor: NSView? = escena.host.nextKeyView
            for _ in 0..<600 {
                guard let r = cursor else { break }
                if !vistos.insert(ObjectIdentifier(r)).inserted { cerrado = true; break }
                let aceptado = escena.ventana.makeFirstResponder(r)
                let m = escena.marco(r)
                if m.width < escena.ancho - 1 && m.height < escena.alto - 1 {
                    if aceptado { marcos.append(m) } else { rechazados += 1 }
                    // Tab solo se para en lo que admite el foco del teclado; un área que se desplaza lo acepta sin ser una parada.
                    if aceptado, r.canBecomeKeyView, m.maxX <= anchoNavegador + 1, m.minY >= Estilo.altoBarraSuperior {
                        barra.append("\(type(of: r)) \(m.integral)")
                    }
                }
                cursor = r.nextKeyView ?? escena.host.nextKeyView
            }
            escena.ventana.makeFirstResponder(nil)
            let contenido = marcos.filter { $0.minX >= anchoNavegador + 1 && $0.minY > 70 }
            if !cerrado { fallos.append("\(seccion.id): el recorrido no cierra el ciclo") }
            if rechazados > 0 { fallos.append("\(seccion.id): \(rechazados) controles rechazan el foco") }
            if barra.count != 1 { fallos.append("\(seccion.id): \(barra.count) paradas en la barra lateral en vez de una: \(barra)") }
            if contenido.count < 3 { fallos.append("\(seccion.id): solo \(contenido.count) controles de contenido") }
            escena.cerrar()
        }
        #expect(fallos.isEmpty, "Recorrido de Tab:\n\(fallos.joined(separator: "\n"))")
    }

    @Test("Con la letra más grande, las secciones caben en la ventana mínima y en una grande, en los tres idiomas")
    func letraGrandeCabe() async throws {
        var fallos: [String] = []
        for codigo in ["es", "en", "zh-Hans"] {
            for (ancho, tamano) in [(900, .grande), (1_100, .grande), (1_600, .grande), (900, .maximo), (1_440, .maximo)]
                as [(CGFloat, Estilo.TamanoTexto)] {
                for seccion in Seccion.todas {
                    let escena = EscenaArmazon(seccion: seccion.id, ancho: ancho, tamano: tamano, codigoIdioma: codigo)
                    await escena.asentar(250)
                    let problemas = escena.problemasDeEncaje()
                    escena.cerrar()
                    for problema in problemas {
                        fallos.append("\(seccion.id) \(Int(ancho)) \(tamano) \(codigo): \(problema)")
                    }
                }
            }
        }
        #expect(fallos.isEmpty, "Fallos de encaje con letra grande:\n\(fallos.prefix(40).joined(separator: "\n"))")
    }
}

