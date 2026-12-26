//
//  CivitaiTests — decodificación aditiva y tolerante de `explorar` (sin red)
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Civitai enriquecido", .estadoDePruebaPropio)
struct CivitaiTests {
    @Test("La búsqueda real trae galería sin receta, versiones, estadísticas y creador")
    func buscar() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar")
        #expect(respuesta.estado == .ok)
        #expect(respuesta.items.count == 4)
        let item = try #require(respuesta.items.first)
        let galeria = try #require(item.galeria)
        #expect(galeria.count == 4)
        #expect(galeria.allSatisfy { $0.meta == nil })
        #expect(galeria[0].miniatura?.contains("/width=450/") == true)
        #expect(galeria[0].grande?.contains("/width=1280/") == true)
        #expect(item.imagenPrevia == galeria[0].miniatura)
        #expect(item.muestrasAptas.count == 4)
        #expect(item.estadisticas?.descargas == 2_378_913)
        #expect(item.estadisticas?.favoritos == nil)
        #expect(item.creador?.nombre == "SG_161222")
        #expect(item.creador?.avatar?.contains("width=96") == true)
        #expect(item.modalidad == "imagen")
        let version = try #require(item.versionActual)
        #expect(version.idVersion == item.revision)
        let principal = try #require(version.archivoPrincipal)
        #expect(principal.principal == true)
        #expect(principal.fp == "fp16")
        #expect(principal.escaneoLimpio)
        #expect(principal.sha256?.count == 64)
    }

    @Test("La ficha real trae hasta 20 muestras con receta legible")
    func ficha() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_ficha")
        let item = try #require(respuesta.items.first)
        let galeria = try #require(item.galeria)
        #expect(!galeria.isEmpty && galeria.count <= 20)
        let receta = try #require(galeria.first?.meta)
        #expect(receta.prompt?.isEmpty == false)
        #expect(receta.seed?.texto == "5775713")
        #expect(receta.pasos?.texto == "30")
        #expect(receta.cfg?.texto == "9")
        #expect(!receta.vacia)
    }

    @Test("HF trae listas vacías y nulos; `explorar` anterior no trae las claves")
    func vacios() throws {
        let hf = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar")
        let item = try #require(hf.items.first)
        #expect(item.galeria == [])
        #expect(item.versiones == [])
        #expect(item.estadisticas == nil)
        #expect(item.creador == nil)
        #expect(item.imagenPrevia == nil)
        #expect(item.modalidad != nil)

        let anterior = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar_exito")
        #expect(!anterior.items.isEmpty)
        #expect(anterior.items.allSatisfy { $0.galeria == nil && $0.versiones == nil && $0.muestrasAptas.isEmpty })
    }

    @Test("Una receta o muestra hostil no invalida la página ni el ítem")
    func hostil() throws {
        var cuerpo = try Fixture.objeto("civitai_ficha")
        var items = try #require(cuerpo["items"] as? [[String: Any]])
        var galeria = try #require(items[0]["galeria"] as? [[String: Any]])
        galeria[0]["meta"] = ["prompt": 42, "seed": "18446744073709551615999", "cfg": ["x"], "pasos": "30"]
        galeria[1]["ancho"] = "ancho"
        galeria.append(["nsfw_level": 5, "miniatura": "https://image.civitai.com/a/width=450/x.jpeg"])
        galeria.append(["miniatura": "https://image.civitai.com/a/width=450/y.jpeg"])
        items[0]["galeria"] = galeria + ["no es un objeto"] as [Any]
        items[0]["estadisticas"] = "rota"
        items[0]["creador"] = ["nombre": ["x"], "avatar": NSNull()]
        cuerpo["items"] = items
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(cuerpo))
        let item = try #require(respuesta.items.first)
        let leida = try #require(item.galeria)
        #expect(leida.count == galeria.count)
        #expect(leida[0].meta?.prompt == "42")
        #expect(leida[0].meta?.seed?.texto == "18446744073709551615999")
        #expect(leida[0].meta?.cfg == nil)
        #expect(leida[1].ancho == nil)
        #expect(item.estadisticas == nil)
        #expect(item.creador?.nombre == nil)
        // Nivel 5 y nivel ausente nunca se muestran.
        #expect(item.muestrasAptas.count == galeria.count - 2)
    }

    @Test("Un archivo sin escaneo limpio no cuenta como limpio")
    func escaneo() throws {
        let datos = Data(#"{"id": 7, "pickle_scan": "Pending", "virus_scan": "Success", "principal": true}"#.utf8)
        let archivo = try JSONDecoder().decode(ArchivoVersionCivitai.self, from: datos)
        #expect(archivo.idArchivo == "7")
        #expect(!archivo.escaneoLimpio)
    }
}
