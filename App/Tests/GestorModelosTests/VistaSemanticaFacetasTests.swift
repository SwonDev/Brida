import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Presentación de facetas, insignias de «cabe» y operaciones de filtros.
@Suite("Facetas de la búsqueda semántica en la interfaz", .estadoDePruebaPropio)
struct VistaSemanticaFacetasTests {
    @Test("Las facetas activas se leen en español")
    func textosDeFaceta() {
        let f = FiltrosFacetas(fabricante: "qwen", formato: "mlx", moe: true, cabe: true,
                               tamanoGib: RangoGib(min: 18.626, max: 37.253))
        #expect(PresentacionFaceta.texto("fabricante", f) == "Fabricante: Qwen")
        #expect(PresentacionFaceta.texto("formato", f) == "Formato: MLX")
        #expect(PresentacionFaceta.texto("moe", f) == "MoE")
        #expect(PresentacionFaceta.texto("cabe", f) == "Cabe en este Mac")
        #expect(PresentacionFaceta.texto("tamano_gib", f) == "20 GB–40 GB")
        #expect(PresentacionFaceta.texto("licencia", f) == nil)
    }

    @Test("Medido y estimado se distinguen en el resultado")
    func cabeMedidoYEstimado() {
        let medido = FacetasDocumento(cabe: true, cabeFuente: "medido")
        let estimado = FacetasDocumento(cabe: true, cabeFuente: "estimado")
        #expect(PresentacionFaceta.cabe(medido) == "cabe (medido)")
        #expect(PresentacionFaceta.cabe(estimado) == "cabe (estimado)")
        #expect(PresentacionFaceta.cabe(FacetasDocumento(cabe: false)) == nil)
        #expect(PresentacionFaceta.cabe(nil) == nil)
    }

    @Test("Quitar una faceta deja el resto intacto")
    func quitarUna() {
        let f = FiltrosFacetas(fabricante: "qwen", formato: "mlx", moe: true)
        let sin = f.sin("formato")
        #expect(sin.formato == nil)
        #expect(sin.fabricante == "qwen")
        #expect(sin.moe == true)
        #expect(!sin.activa("formato"))
    }

    @Test("Completar añade solo las facetas que faltan, sin pisar las fijadas")
    func completar() {
        let fijadas = FiltrosFacetas(formato: "gguf")
        let interpretadas = FiltrosFacetas(fabricante: "qwen", formato: "mlx", moe: true)
        let todo = fijadas.completado(con: interpretadas)
        #expect(todo.formato == "gguf")
        #expect(todo.fabricante == "qwen")
        #expect(todo.moe == true)
    }

    @Test("Un recuento se convierte en filtro; los valores desconocidos no")
    func desdeRecuento() {
        #expect(FiltrosFacetas.desde(clave: "formato", valor: "mlx")?.formato == "mlx")
        #expect(FiltrosFacetas.desde(clave: "moe", valor: "true")?.moe == true)
        #expect(FiltrosFacetas.desde(clave: "moe", valor: "tal-vez") == nil)
        #expect(FiltrosFacetas.desde(clave: "tamano_gib", valor: "x") == nil)
    }
}
