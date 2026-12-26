//
//  LicenciasTercerosTests.swift — «Acerca de» enseña todo lo ajeno con su licencia completa
//
//  Las capturas solo corren con BRIDA_CAPTURAS_LICENCIAS=<carpeta nueva>.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Licencias de terceros", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct LicenciasTercerosTests {
    @Test("Cada componente del inventario trae licencia y texto, y ninguno se repite")
    func inventarioCompleto() throws {
        let inventario = try #require(InventarioTerceros.leer())
        #expect(Set(inventario.componentes.map(\.tipo)) == Set(ComponenteTercero.Tipo.allCases))
        #expect(Set(inventario.componentes.map(\.id)).count == inventario.componentes.count)
        for componente in inventario.componentes {
            let textos = inventario.licencias(de: componente)
            #expect(!componente.licencia.isEmpty && !textos.isEmpty, "\(componente.nombre)")
            #expect(textos.count == componente.textos.count, "\(componente.nombre)")
        }
    }

    @Test("Lo que un paquete lleva compilado dentro se enseña con su licencia, su origen y sus avisos")
    func piezasDeDentro() throws {
        let inventario = try #require(InventarioTerceros.leer())
        let deXet = inventario.componentes.filter { $0.dentroDe == "hf-xet" }
        let xet = try #require(inventario.componentes.first { $0.nombre == "hf-xet" })
        #expect(deXet.count > 200)
        #expect(deXet.allSatisfy { $0.tipo == .crate })
        #expect(deXet.filter { $0.origen == nil }.allSatisfy { $0.nombre.hasPrefix("xet-") })
        #expect(Set(deXet.flatMap(\.textos)).subtracting(xet.textos).count > 100)
        let imagenes = inventario.componentes.filter { $0.dentroDe == "pillow" }
        #expect(imagenes.contains { $0.nombre == "FreeType" && $0.licencia == "FTL" })
        #expect(inventario.buscar("aho-corasick hf-xet").count == 1)
    }

    @Test("Se busca por nombre, licencia o tipo, sin tildes y con todas las palabras")
    func busqueda() throws {
        let inventario = try #require(InventarioTerceros.leer())
        #expect(inventario.buscar("  ").count == inventario.componentes.count)
        #expect(inventario.buscar("PILLOW 13").map(\.nombre).contains("pillow"))
        #expect(inventario.buscar("tipografica").allSatisfy { $0.tipo == .fuente })
        #expect(Set(inventario.buscar("tipografica").map(\.nombre)).isSuperset(of: ["Inter", "Departure Mono", "OpenTUI Mono"]))
        #expect(inventario.buscar("zstandard gltfkit2").map(\.dentroDe) == ["GLTFKit2"])
        #expect(inventario.buscar("no existe este componente").isEmpty)
    }

    @Test("Los tipos y los avisos están en los tres idiomas y sin códigos internos")
    func textos() throws {
        let inventario = try #require(InventarioTerceros.leer())
        for codigo in ["es", "en", "zh-Hans"] {
            let locale = Locale(identifier: codigo)
            for tipo in ComponenteTercero.Tipo.allCases {
                let clave = "acerca.licencias.tipo.\(tipo.rawValue)"
                #expect(TextosZona02c.t(clave, locale: locale) != clave)
            }
        }
        #expect(inventario.componentes.allSatisfy { !$0.licenciaVisible.contains("LicenseRef") })
    }
}

/// Las vistas se dibujan fuera de la tarea de la prueba: el idioma se activa para todo el proceso, así que va solo.
@Suite("Licencias de terceros: capturas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasLicenciasTercerosTests {
    private nonisolated static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_LICENCIAS"]

    @Test(.enabled(if: carpeta != nil, "Requiere BRIDA_CAPTURAS_LICENCIAS"))
    func capturas() async throws {
        let carpeta = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] {
                await AlmacenIconoRaster.compartido.asegurar(IconoRaster.Clave(icono: icono, lado: lado))
            }
        }
        let inventario = try #require(InventarioTerceros.leer())
        let abierto = try #require(inventario.componentes.first { $0.nombre == "adler2" }).id
        let pieza = try #require(inventario.componentes.first { $0.nombre == "aho-corasick" && $0.dentroDe == "hf-xet" }).id
        for (seleccion, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
            for (apariencia, esquema, tema) in [(NSAppearance.Name.aqua, ColorScheme.light, "claro"),
                                                (.darkAqua, .dark, "oscuro")] {
                func guardar(_ nombre: String, _ tamano: CGSize, _ vista: some View) async throws {
                    let preparada = vista.padding(Estilo.margenContenido)
                        .frame(width: tamano.width, height: tamano.height, alignment: .topLeading)
                        .background(Estilo.superficie)
                        .environment(idioma).environment(\.locale, idioma.locale)
                        .environment(\.colorScheme, esquema).environment(\.reducirMovimientoBrida, true)
                        .environment(SuperposicionesBrida()).buttonStyle(.bridaSecundario)
                    try await fotografiarEnVentana(preparada, apariencia, tamano,
                                          carpeta.appendingPathComponent("\(nombre)-\(codigo)-\(tema).png"))
                }
                try await guardar("panel", CGSize(width: 560, height: 420),
                                  AcercaBridaVista(preferencias: PreferenciasApp(defaults: DefaultsDePrueba.nuevo())))
                try await guardar("lista", CGSize(width: 820, height: 640), HojaLicenciasTerceros(abierto: abierto))
                try await guardar("dentro", CGSize(width: 820, height: 640),
                                  HojaLicenciasTerceros(consulta: "hf-xet", abierto: pieza))
                try await guardar("vacio", CGSize(width: 820, height: 360), HojaLicenciasTerceros(consulta: "zzz"))
            }
        }
    }

}

/// Monta la vista en una ventana fuera de la pantalla y guarda su imagen.
@MainActor
func fotografiarEnVentana(_ vista: some View, _ apariencia: NSAppearance.Name, _ tamano: CGSize, _ archivo: URL) async throws {
    let anfitrion = NSHostingView(rootView: vista)
    anfitrion.frame = NSRect(origin: .zero, size: tamano)
    let ventana = NSWindow(contentRect: anfitrion.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    ventana.isReleasedWhenClosed = false
    ventana.appearance = NSAppearance(named: apariencia)
    ventana.contentView = anfitrion
    ventana.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
    ventana.orderBack(nil)
    defer { ventana.orderOut(nil) }
    var pintada: NSBitmapImageRep?
    let pintado = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(10)) {
        anfitrion.layoutSubtreeIfNeeded()
        guard let rep = anfitrion.bitmapImageRepForCachingDisplay(in: anfitrion.bounds) else { return false }
        anfitrion.cacheDisplay(in: anfitrion.bounds, to: rep)
        guard let centro = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2),
              centro.alphaComponent > 0.99 else { return false }
        pintada = rep
        return true
    }
    #expect(pintado, "la vista debe estar pintada antes de guardar la captura")
    let imagen = try #require(pintada)
    let png = try #require(imagen.representation(using: .png, properties: [:]))
    try png.write(to: archivo, options: .withoutOverwriting)
}
