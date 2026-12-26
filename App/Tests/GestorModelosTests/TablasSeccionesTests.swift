//
//  TablasSeccionesTests — tablas de las secciones reales en render
//
//  Hospeda la app completa en una ventana fuera de pantalla, con respuestas reales
//  de fixtures y favoritos en un directorio temporal inyectado, y comprueba que el
//  borde del contenido de cada fila coincide con el de su encabezado (izquierdo o
//  derecho según la alineación), ±1 pt. Los dos paneles de Motores (comparador y dos
//  usuarios) se miden con curvas reales.
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Tablas de las secciones reales", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct TablasSeccionesTests {
    /// Sección y tabla que debe mostrar con los fixtures reales. Recomendados no entra:
    /// su vista crea su almacén con la caché real del equipo y no admite un almacén de prueba.
    private static let casos: [(seccion: String, tabla: String)] = [
        ("inventario", "inventario"),
        ("motores", "motores"),
        ("harnesses", "harnesses"),
        ("cuentas", "cuentas"),
    ]

    private static let fixtures: [(OrdenBackend, String)] = [
        (.estadoApp, "estado_app_exito"),
        (.motores, "motores_exito"),
        (.harnesses, "harnesses_exito"),
        (.actividad, "actividad_exito"),
        (.cuentas, "cuentas_exito"),
    ]

    private static func almacen() -> AlmacenApp {
        let respuestas = fixtures
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            guard let nombre = respuestas.first(where: { $0.0 == orden })?.1 else { return nil }
            return respuestaFixture(orden, nombre)
        })
        return AlmacenApp(
            cliente: cliente,
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal }
        )
    }

    private static func hospedar<V: View>(_ vista: V, ancho: CGFloat) -> NSWindow {
        let ventana = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: ancho, height: 900),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: vista)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: 900)
        ventana.contentView = host
        ventana.orderBack(nil)
        return ventana
    }

    /// Renderiza la sección `seccion` a `ancho` pt y devuelve lo que midieron sus tablas.
    private static func medirSeccion(
        _ seccion: String, ancho: CGFloat, defaults: UserDefaults = DefaultsDePrueba.nuevo()
    ) async throws -> SondaTablaBrida {
        // Favoritos en un directorio temporal inyectado: la prueba no fija variables
        // del proceso y nunca escribe en el almacén real.
        let ruta = URL(fileURLWithPath: AlmacenBrida.prefijoDeRanuras)
            .appendingPathComponent("t39-secciones-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: ruta) }

        let almacen = Self.almacen()
        await almacen.cargarInicio()
        await almacen.cargarInventario()
        await almacen.cargarCuentas()

        let estado = EstadoSecciones(defaults: defaults)
        estado.seccion = try #require(Seccion.todasPorId[seccion])
        let sonda = SondaTablaBrida()
        let descargas = AlmacenDescargas(cliente: almacen.clienteDescargas, firmador: almacen.firmador)
        let raiz = RaizConEntorno(
            almacen: almacen, primeraEjecucion: EstadoPrimeraEjecucion(), descargas: descargas,
            estado: estado, preferencias: PreferenciasApp(defaults: defaults), panel: PanelGlobal(),
            favoritos: AlmacenFavoritos(directorio: ruta), comparador: ComparadorModelosAlmacen(defaults: DefaultsDePrueba.nuevo()),
            gestorFichas: GestorVentanasFicha(), explorador: AlmacenExplorador(),
            superposiciones: SuperposicionesBrida(), idioma: IdiomaApp(almacen: PreferenciasIdiomaEnMemoria())
        ) {
            // Programas abre en «Conectar»; su tabla está en la otra pestaña.
            if seccion == "harnesses" { VistaHarnesses(abre: .instancias) } else { ShellView(estado: estado) }
        }
        .environment(\.sondaTablaBrida, sonda)

        let ventana = Self.hospedar(raiz, ancho: ancho)
        defer { ventana.close() }
        let contenido = try #require(ventana.contentView)
        await Self.asentar(contenido, sonda: sonda, seccion: seccion)
        return sonda
    }

    /// Pulsa el botón de accesibilidad con `titulo` dentro de `raiz`, si existe.
    @MainActor
    private static func pulsarBoton(titulo: String, en raiz: NSObject) -> Bool {
        func buscar(_ nodo: NSObject, _ hondo: Int) -> NSObject? {
            guard hondo < 60 else { return nil }
            let rol = nodo.responds(to: NSSelectorFromString("accessibilityRole"))
                ? (nodo.value(forKey: "accessibilityRole") as? String ?? "") : ""
            if rol == "AXButton" {
                let nombre = ["accessibilityTitle", "accessibilityLabel"].lazy
                    .compactMap { clave in
                        nodo.responds(to: NSSelectorFromString(clave))
                            ? (nodo.value(forKey: clave) as? String) : nil
                    }
                    .first { !$0.isEmpty }
                if nombre == titulo { return nodo }
            }
            let hijos = nodo.responds(to: NSSelectorFromString("accessibilityChildren"))
                ? (nodo.value(forKey: "accessibilityChildren") as? [NSObject] ?? []) : []
            for hijo in hijos {
                if let hallado = buscar(hijo, hondo + 1) { return hallado }
            }
            return nil
        }
        guard let boton = buscar(raiz, 0),
              boton.responds(to: NSSelectorFromString("accessibilityPerformPress")) else { return false }
        _ = boton.perform(NSSelectorFromString("accessibilityPerformPress"))
        return true
    }

    /// Asienta el layout hasta que la sonda deje de recibir medidas. Sustituye
    /// la espera fija de render: bajo carga no hay un plazo que garantice que
    /// SwiftUI haya propagado todas las preferencias. En Motores por debajo de
    /// 900 pt de columna el catálogo arranca plegado; se abre con su botón real.
    @MainActor
    static func asentar(_ contenido: NSView, sonda: SondaTablaBrida, seccion: String = "", techo: Double = 30) async {
        let limite = Date.now.addingTimeInterval(techo)
        var anterior = -1
        var estables = 0
        var catalogoAbierto = false
        let tituloAbrir = TextosZona02d.t("motores.inventario.mostrar-catalogo-accesible")
        if seccion == "motores" { ClienteAccesibilidadPrueba.declarar(true) }
        defer { if seccion == "motores" { ClienteAccesibilidadPrueba.declarar(false) } }
        while Date.now < limite {
            contenido.layoutSubtreeIfNeeded()
            let actual = sonda.ultimos.count
            if actual == 0, seccion == "motores", !catalogoAbierto {
                if pulsarBoton(titulo: tituloAbrir, en: contenido) { catalogoAbierto = true }
            }
            if actual == anterior, actual > 0 {
                estables += 1
                if estables >= 3 { return }
            } else {
                estables = 0
                anterior = actual
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Comprueba que el borde del contenido de cada fila de `tabla` coincide con el de su encabezado.
    static func comprobarBordes(_ sonda: SondaTablaBrida, tabla: String, etiqueta: String, ancho: CGFloat) {
        let contenidos = sonda.ultimos.values.filter { $0.tabla == tabla && $0.contenido }
        let cabeceras = contenidos.filter(\.cabecera)
        #expect(!cabeceras.isEmpty, "\(etiqueta) a \(ancho) pt: la tabla no midió su encabezado")
        for cabecera in cabeceras {
            let filas = contenidos.filter { !$0.cabecera && $0.columna == cabecera.columna }
            #expect(!filas.isEmpty, "\(etiqueta) · \(cabecera.columna): ninguna fila medida")
            for fila in filas {
                switch cabecera.alineacion {
                case .inicio:
                    #expect(abs(cabecera.marco.minX - fila.marco.minX) <= 1,
                            "\(etiqueta) · \(cabecera.columna) a \(ancho) pt: izq. encabezado \(cabecera.marco.minX) frente a fila \(fila.marco.minX)")
                case .fin:
                    #expect(abs(cabecera.marco.maxX - fila.marco.maxX) <= 1,
                            "\(etiqueta) · \(cabecera.columna) a \(ancho) pt: der. encabezado \(cabecera.marco.maxX) frente a fila \(fila.marco.maxX)")
                }
            }
        }
        // Línea base en la sección real: todas las celdas de una fila comparten la de su primer texto,
        // y todas las etiquetas del encabezado comparten una sola.
        let celdasCabecera = cabeceras
        let basesCabecera = celdasCabecera.compactMap { sonda.lineasBase[$0.clave] }
        #expect(basesCabecera.count == celdasCabecera.count, "\(etiqueta) a \(ancho) pt: cabecera sin línea base medida")
        #expect((basesCabecera.max() ?? 0) - (basesCabecera.min() ?? 0) <= 1,
                "\(etiqueta) a \(ancho) pt: etiquetas de cabecera en líneas base distintas \(basesCabecera)")
        for filaId in Set(contenidos.filter { !$0.cabecera }.map(\.fila)) {
            let celdas = contenidos.filter { !$0.cabecera && $0.fila == filaId }
            let bases = celdas.compactMap { sonda.lineasBase[$0.clave] }
            #expect(bases.count == celdas.count, "\(etiqueta) fila \(filaId) a \(ancho) pt: celda sin línea base medida")
            #expect((bases.max() ?? 0) - (bases.min() ?? 0) <= 1,
                    "\(etiqueta) fila \(filaId) a \(ancho) pt: líneas base \(bases)")
        }
    }

    @Test("Cada tabla de una sección real comparte borde con su encabezado",
          arguments: [900.0, 1100.0, 1440.0, 1920.0])
    func tablasDeSeccionesAlineadas(ancho: CGFloat) async throws {
        // Inventario abre en la modalidad guardada: la prueba fija la lista en unas
        // preferencias en memoria que las vistas leen a través del estado; nada llega a disco.
        let defaults = DefaultsDePrueba.nuevo()
        defaults.set(ModoVistaBrida.lista.rawValue, forKey: PreferenciaVista.claveModo("inventario"))

        for caso in Self.casos {
            let sonda = try await Self.medirSeccion(caso.seccion, ancho: ancho, defaults: defaults)
            Self.comprobarBordes(sonda, tabla: caso.tabla, etiqueta: caso.seccion, ancho: ancho)
        }
    }

    @Test("Comparador y dos usuarios de Motores comparten borde con su encabezado, con curvas reales",
          arguments: [900.0, 1100.0, 1440.0, 1920.0])
    func panelesDeMotoresAlineados(ancho: CGFloat) async throws {
        let curvas = try Fixture.decodificar(RespuestaCurvas.self, "medidas_curvas_reales")
        let sonda = SondaTablaBrida()
        let paneles = RejillaFilasIguales(minimo: 420, espacio: Estilo.espacioTarjeta, maximoColumnas: 2) {
            ComparadorABVista(curvas: curvas, modelo: "inkling-2-mini",
                              motorA: "llamacpp", motorB: "mtplx")
            GrupoDosUsuarios(curvas: curvas, modelo: "inkling-2-mini", motores: ["llamacpp", "mtplx"])
        }
        .environment(\.sondaTablaBrida, sonda)

        let ventana = Self.hospedar(paneles, ancho: ancho)
        defer { ventana.close() }
        let contenido = try #require(ventana.contentView)
        await Self.asentar(contenido, sonda: sonda)

        Self.comprobarBordes(sonda, tabla: "comparador-motores", etiqueta: "motores · comparador", ancho: ancho)
        Self.comprobarBordes(sonda, tabla: "dos-usuarios", etiqueta: "motores · dos usuarios", ancho: ancho)
    }
}
