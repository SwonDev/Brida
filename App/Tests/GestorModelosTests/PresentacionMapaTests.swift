//
//  PresentacionMapaTests — suma exacta, treemap sin solapes y filtro
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Mapa de almacenamiento", .estadoDePruebaPropio)
struct PresentacionMapaTests {
    private func respuesta() throws -> RespuestaAlmacenamiento {
        try Fixture.decodificar(RespuestaAlmacenamiento.self, "almacenamiento_real")
    }

    @Test("Las entradas son las que informa el backend y ninguna se pierde")
    func entradasReales() throws {
        let real = try respuesta()
        let entradas = PresentacionMapa.entradas(real)
        let esperadas = real.carpetas.count + real.huggingface.count + real.modelos.count
            + real.packs.count + real.ollama.count
            + real.huerfanos.filter { huerfano in !(real.huggingface + real.modelos + real.packs + real.ollama).contains { $0.ruta == huerfano.ruta } }.count
        #expect(entradas.count == esperadas)
        #expect(Set(entradas.map(\.id)).count == entradas.count)
        // Un repositorio que está dentro de una carpeta ya contada no se cuenta otra vez.
        let suma = entradas.map(\.bytes).reduce(0, +)
        #expect(suma <= real.volumen?.usadoBytes ?? 0)
        #expect(suma >= real.carpetas.map(\.bytes).reduce(0, +))
        let hf = try #require(entradas.first { $0.id.hasPrefix("carpetas:") && $0.titulo == "huggingface" })
        #expect(hf.bytes < real.huggingface.map(\.bytes).reduce(0, +))
        #expect(entradas.allSatisfy { !$0.titulo.isEmpty && $0.bytes >= 0 })
    }

    @Test("Los tres ejes conservan la suma y no solapan entradas")
    func ejesConservanLaSuma() throws {
        let entradas = PresentacionMapa.entradas(try respuesta())
        let total = entradas.map(\.bytes).reduce(0, +)
        for eje in EjeMapa.allCases {
            let bloques = PresentacionMapa.bloques(entradas, eje: eje)
            #expect(!bloques.isEmpty)
            #expect(PresentacionMapa.total(bloques) == total)
            #expect(bloques.allSatisfy { $0.bytes >= 0 && !$0.titulo.isEmpty })
            let ids = bloques.flatMap(\.entradas)
            #expect(ids.count == entradas.count)
            #expect(Set(ids).count == ids.count)
        }
        let proveedores = PresentacionMapa.bloques(entradas, eje: .proveedor)
        #expect(proveedores.contains { $0.titulo == "Hugging Face" })
        #expect(proveedores.contains { $0.titulo == "Ollama" })
        let motores = PresentacionMapa.bloques(entradas, eje: .motor)
        #expect(motores.contains { $0.titulo == "Sin motor" })
    }

    @Test("El reparto del treemap cabe en el lienzo, no se solapa y respeta el peso")
    func treemap() throws {
        let bloques = PresentacionMapa.bloques(
            PresentacionMapa.entradas(try respuesta()), eje: .modalidad)
        let ancho = 900.0, alto = 240.0
        let rects = PresentacionMapa.layout(bloques, ancho: ancho, alto: alto)
        #expect(!rects.isEmpty)
        for pieza in rects {
            #expect(pieza.rect.x >= -1e-6 && pieza.rect.y >= -1e-6)
            #expect(pieza.rect.x + pieza.rect.ancho <= ancho + 1e-6)
            #expect(pieza.rect.y + pieza.rect.alto <= alto + 1e-6)
            #expect(pieza.rect.ancho > 0 && pieza.rect.alto > 0)
        }
        for i in rects.indices {
            for j in rects.indices where j > i {
                let a = rects[i].rect, b = rects[j].rect
                let solapa = a.x < b.x + b.ancho - 1e-6 && b.x < a.x + a.ancho - 1e-6
                    && a.y < b.y + b.alto - 1e-6 && b.y < a.y + a.alto - 1e-6
                #expect(!solapa, "\(rects[i].bloque.titulo) y \(rects[j].bloque.titulo) se solapan")
            }
        }
        let dibujados = rects.map(\.bloque.bytes).reduce(0, +)
        #expect(dibujados == bloques.filter { $0.bytes > 0 }.map(\.bytes).reduce(0, +))
    }

    @Test("Un bloque sabe qué entradas lleva dentro y cómo buscarlas en Modelos")
    func entradasDelBloque() throws {
        let entradas = PresentacionMapa.entradas(try respuesta())
        let bloque = PresentacionMapa.bloques(entradas, eje: .motor).first!
        #expect(!bloque.entradas.isEmpty && Set(bloque.entradas).isSubset(of: entradas.map(\.id)))
        #expect(bloque.consultaInventario != nil || bloque.motores.isEmpty)
    }

    @Test("La modalidad solo se clasifica con evidencia")
    func modalidadHonesta() {
        #expect(PresentacionMapa.modalidad(titulo: "embeddinggemma", motor: nil) == "Búsqueda por significado")
        #expect(PresentacionMapa.modalidad(titulo: "algo", motor: "llamacpp") == "Texto")
        #expect(PresentacionMapa.modalidad(titulo: "carpeta suelta", motor: nil) == "Sin clasificar")
        #expect(PresentacionMapa.notaModalidad.contains("Sin clasificar"))
    }
}
