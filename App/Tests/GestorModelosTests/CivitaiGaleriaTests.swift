//
//  CivitaiGaleriaTests — vídeo, roles de archivo, escalonado, paginación y
//  cancelación por vista. Sin red.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Civitai — galería, vídeo y roles", .estadoDePruebaPropio)
struct CivitaiGaleriaTests {
    @Test("Las muestras de vídeo reales traen póster y mp4 en hosts permitidos")
    func video() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_adultos_video")
        let videos = respuesta.items.flatMap { $0.muestras(adultos: true) }.filter(\.esVideo)
        #expect(!videos.isEmpty)
        for muestra in videos {
            #expect(muestra.miniatura?.contains("anim=false") == true)
            #expect(PoliticaImagenes.url(muestra.video) != nil)
            #expect(PoliticaImagenes.url(muestra.miniatura) != nil)
        }
        // Identidad estable y única por muestra.
        let ids = respuesta.items.flatMap { $0.muestras(adultos: true) }.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(VideoMuestraCivitai.formato(7.5) == "0:08")
        #expect(VideoMuestraCivitai.formato(75) == "1:15")
    }

    @Test("Draft, mmproj y auxiliar se marcan y nunca son el principal del plan")
    func roles() throws {
        var cuerpo = try Fixture.objeto("civitai_ficha")
        var items = try #require(cuerpo["items"] as? [[String: Any]])
        var versiones = try #require(items[0]["versiones"] as? [[String: Any]])
        var archivo = try #require((versiones[0]["archivos"] as? [[String: Any]])?.first)
        var auxiliar = archivo
        archivo["rol"] = "draft"
        archivo["principal"] = true
        auxiliar["id"] = "999"
        auxiliar["nombre"] = "modelo-final.safetensors"
        auxiliar["principal"] = false
        auxiliar["rol"] = "principal"
        var mmproj = auxiliar
        mmproj["id"] = "998"
        mmproj["rol"] = "mmproj"
        versiones[0]["archivos"] = [archivo, mmproj, auxiliar]
        items[0]["versiones"] = versiones
        cuerpo["items"] = items
        let item = try #require(JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(cuerpo)).items.first)
        let version = try #require(item.versionesCivitai.first)
        #expect(version.archivos[0].esAuxiliar && version.archivos[0].rolVisible == "Borrador")
        #expect(version.archivos[1].rolVisible == "Proyector multimodal")
        #expect(version.archivoPrincipal?.idArchivo == "999")
        // Sin rol (`explorar` anterior) no es auxiliar.
        let anterior = try Fixture.decodificar(RespuestaExplorar.self, "civitai_ficha")
        #expect(anterior.items[0].versionActual?.archivoPrincipal?.esAuxiliar == false)
    }

    @Test("El escalonado solo ocurre al llegar datos, no en un render posterior")
    func escalonado() {
        let ahora = Date()
        #expect(GaleriaCivitai.retraso(indice: 3, inicioLote: 0, llegada: ahora, ahora: ahora) == 0.09)
        #expect(GaleriaCivitai.retraso(indice: 8, inicioLote: 0, llegada: ahora, ahora: ahora) == nil)
        #expect(GaleriaCivitai.retraso(indice: 3, inicioLote: 0, llegada: .distantPast, ahora: ahora) == nil)
        // Primera aparición de una respuesta: sí; la misma respuesta otra vez (volver de la lista): no.
        #expect(GaleriaCivitai.esNueva(capturado: "2026-11-24T19:00:00+00:00", ultima: nil))
        #expect(!GaleriaCivitai.esNueva(capturado: "2026-11-24T19:00:00+00:00", ultima: "2026-11-24T19:00:00+00:00"))
        #expect(!GaleriaCivitai.esNueva(capturado: nil, ultima: nil))
    }

    @Test("La página siguiente se pide una sola vez por cursor y solo cerca del final")
    func paginacion() {
        #expect(GaleriaCivitai.debePedir(indice: 25, total: 30, columnas: 4, cursor: "c1", cargando: false, yaPedido: nil))
        #expect(!GaleriaCivitai.debePedir(indice: 26, total: 30, columnas: 4, cursor: "c1", cargando: false, yaPedido: "c1"))
        #expect(!GaleriaCivitai.debePedir(indice: 25, total: 30, columnas: 4, cursor: "c1", cargando: true, yaPedido: nil))
        #expect(!GaleriaCivitai.debePedir(indice: 5, total: 30, columnas: 4, cursor: "c1", cargando: false, yaPedido: nil))
        #expect(!GaleriaCivitai.debePedir(indice: 29, total: 30, columnas: 4, cursor: nil, cargando: false, yaPedido: nil))
        #expect(GaleriaCivitai.debePedir(indice: 55, total: 59, columnas: 4, cursor: "c2", cargando: false, yaPedido: "c1"))
    }

    @Test("El tope de 40 Mpx rechaza también el desbordamiento de la multiplicación")
    func desbordamiento() {
        #expect(CargadorImagenes.dentroDelTope(ancho: 8000, alto: 5000))
        #expect(!CargadorImagenes.dentroDelTope(ancho: 8000, alto: 5001))
        #expect(!CargadorImagenes.dentroDelTope(ancho: Int.max, alto: 2))
        #expect(!CargadorImagenes.dentroDelTope(ancho: Int.max / 2 + 1, alto: 4))
        #expect(!CargadorImagenes.dentroDelTope(ancho: 0, alto: 10))
    }

    @Test("La política admite el CDN oficial de avatares de Hugging Face y rechaza sus suplantaciones")
    func hostAvataresHF() throws {
        #expect(PoliticaImagenes.permiteInicial(try #require(URL(string: "https://cdn-avatars.huggingface.co/a.png"))))
        #expect(!PoliticaImagenes.permiteInicial(try #require(URL(string: "https://cdn-avatars.huggingface.co.evil.io/a.png"))))
    }
}
