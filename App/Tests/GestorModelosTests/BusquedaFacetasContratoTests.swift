import Foundation
import GestorModelosCore
import Testing

/// El contrato de la búsqueda semántica acepta facetas interpretadas, recuentos y avisos, y
/// envía filtros explícitos. Forma de la salida del backend (busqueda_semantica.py).
@Suite("Contrato de facetas de la búsqueda semántica", .estadoDePruebaPropio)
struct BusquedaFacetasContratoTests {
    static let respuesta = """
    {"version_contrato":1,"error":null,"modo":"semantico","aviso":null,
     "resultados":[{"id":"qwen-moe-mlx","ambito":"catalogo","titulo":"Qwen MoE MLX",
       "puntuacion":0.9123,"procedencia":"catalogo","fragmento":"Modelo MoE",
       "facetas":{"fabricante":"qwen","formato":"mlx","moe":true,"cabe":true,
                  "cabe_fuente":"medido","tamano_gib":30.54}}],
     "facetas":["fabricante Qwen","MoE","formato mlx","cabe en este Mac"],
     "avisos":["no reconocido: «xyz»"],
     "facetas_filtros":{"fabricante":"qwen","formato":"mlx","moe":true,"cabe":true},
     "recuentos":{"formato":{"mlx":3,"gguf":2},"moe":{"true":2,"false":3},"cabe_fuente":{"medido":4}}}
    """

    @Test("Decodifica facetas interpretadas, avisos, recuentos y facetas por resultado")
    func decodificaFacetas() throws {
        let r = try JSONDecoder().decode(RespuestaBusquedaSemantica.self, from: Data(Self.respuesta.utf8))
        #expect(r.facetas == ["fabricante Qwen", "MoE", "formato mlx", "cabe en este Mac"])
        #expect(r.avisos == ["no reconocido: «xyz»"])
        #expect(r.facetasFiltros?.fabricante == "qwen")
        #expect(r.facetasFiltros?.moe == true)
        #expect(r.facetasFiltros?.cabe == true)
        #expect(r.recuentos?["formato"]?["mlx"] == 3)
        #expect(r.recuentos?["moe"]?["false"] == 3)
        let facetas = try #require(r.resultados.first?.facetas)
        #expect(facetas.formato == "mlx")
        #expect(facetas.cabeFuente == "medido")
        #expect(facetas.tamanoGib == 30.54)
    }

    @Test("Una salida antigua sin facetas sigue decodificando")
    func salidaAntiguaValida() throws {
        let antigua = """
        {"version_contrato":1,"error":null,"modo":"texto","aviso":"sin servicio",
         "resultados":[{"id":"a","ambito":"catalogo","titulo":"A","puntuacion":0.1,
                        "procedencia":null,"fragmento":null}]}
        """
        let r = try JSONDecoder().decode(RespuestaBusquedaSemantica.self, from: Data(antigua.utf8))
        #expect(r.facetasFiltros == nil)
        #expect(r.recuentos == nil)
        #expect(r.resultados.first?.facetas == nil)
    }

    @Test("Los filtros explícitos se codifican con las mismas claves que acepta el backend")
    func filtrosSeCodifican() throws {
        let filtros = FiltrosFacetas(fabricante: "qwen", formato: "mlx", moe: true, cabe: true)
        let entrada = EntradaBusquedaSemantica(consulta: "modelo", ambitos: ["catalogo"], limite: 5, filtros: filtros)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entrada)) as? [String: Any]
        let f = try #require(json?["filtros"] as? [String: Any])
        #expect(f["fabricante"] as? String == "qwen")
        #expect(f["moe"] as? Bool == true)
        #expect(f["cabe"] as? Bool == true)
        #expect(f["formato"] as? String == "mlx")
        #expect(f["modalidad"] == nil)
    }
}
