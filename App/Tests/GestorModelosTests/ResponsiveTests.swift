//
//  ResponsiveTests — cabecera que no se recorta y hoja que cabe.
//
//  Miden maquetación real de SwiftUI en memoria (NSHostingView sin mostrarse),
//  no texto de código: el ancho del panel del inspector es de 300–360 pt y ahí
//  se rompían el título y los botones de Civitai, y la hoja superpuesta crecía
//  más que su ventana y dejaba el contenido sin desplazar.
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("U8 · cabecera de la ficha de Civitai", .estadoCompartidoEnSerie)
@MainActor
struct CabeceraCivitaiTests {
    /// Ficha real con un título tan largo como el del caso reportado («WAN
    /// Cinematic - Double/Single/Handheld Dolly…»): con un nombre corto la
    /// cabecera vieja también cabía y la prueba no distinguiría nada.
    private func item() throws -> ItemCatalogo {
        let url = try #require(Bundle.module.url(forResource: "civitai-ficha-4384", withExtension: "json"))
        var objeto = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var items = try #require(objeto["items"] as? [[String: Any]])
        items[0]["nombre"] = "WAN Cinematic - Double/Single/Handheld Dolly (4K)"
        objeto["items"] = items
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self,
                                                 from: try JSONSerialization.data(withJSONObject: objeto))
        let item = try #require(respuesta.items.first)
        #expect((item.nombre ?? "").count > 40)
        return item
    }

    @Test("A 300 y 347 pt el título ocupa el ancho: la cabecera no se dispara de alto")
    func cabeceraEstrecha() throws {
        let favoritos = AlmacenFavoritos(directorio: FileManager.default.temporaryDirectory)
        // Antes de U8, con este título la cabecera medía 408 pt de alto a 347 pt
        // de ancho (y 234 pt solo el título, 68 pt de ancho en la app real):
        // dejaba el contenido de la ficha sin sitio.
        for ancho in [300.0, 347.0] as [CGFloat] {
            let cabecera = CabeceraFichaCivitai(item: try item(), ancho: ancho, cerrar: {})
                .environment(favoritos)
            let medida = try MedidorBrida.medir(cabecera, ancho: ancho)
            #expect(medida.height > 0)
            #expect(medida.height < 300,
                    "cabecera de \(ancho) pt mide \(medida.height) pt de alto")
            #expect(medida.width <= ancho + 1)
        }
    }

    @Test("La regla elige apilada en el panel y en fila solo con ancho de sobra")
    func reglaDisposicion() {
        #expect(DisposicionCabeceraCivitai.para(ancho: 300) == .apilada)
        #expect(DisposicionCabeceraCivitai.para(ancho: 360) == .apilada)
        #expect(DisposicionCabeceraCivitai.para(ancho: 659) == .apilada)
        #expect(DisposicionCabeceraCivitai.para(ancho: 660) == .enFila)
        #expect(DisposicionCabeceraCivitai.para(ancho: 1920) == .enFila)
    }
}

