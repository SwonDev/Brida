//
//  CivitaiPresentacionTests.swift — ficha de Civitai a ancho completo y nombres del Explorador HF.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Ficha de Civitai y Explorador HF", .estadoDePruebaPropio)
struct CivitaiPresentacionTests {

    @Test("Galería y datos van en dos columnas desde 720 pt de contenido")
    func dosColumnasDesdeUmbral() {
        #expect(DisposicionFichaCivitai.dosColumnas(ancho: 755))
        #expect(!DisposicionFichaCivitai.dosColumnas(ancho: 600))
    }

    @Test("La columna de datos ocupa entre 300 y 440 pt en 1100, 1440 y 1920 px")
    func columnaDeDatosAdaptable() {
        // Contenido aproximado: ventana menos la barra lateral (~345 pt).
        #expect(DisposicionFichaCivitai.anchoDatos(ancho: 755) == 300)
        #expect(abs(DisposicionFichaCivitai.anchoDatos(ancho: 1095) - 394.2) < 1)
        #expect(DisposicionFichaCivitai.anchoDatos(ancho: 1575) == 440)
    }

    @Test("En el Explorador HF el nombre visible quita el organismo y el sufijo de formato")
    func nombreHFVisible() {
        let v = NombreModelo.visible("unsloth/Qwen3-8B-GGUF")
        #expect(v.nombre == "Qwen3 8B")
        #expect(v.insignias == ["GGUF"])
    }

    @Test("--abrir-ficha acepta el id solo o con prefijo de proveedor")
    func fichaPedidaPrefijos() {
        #expect(ArgumentosCaptura.fichaPedida(en: ["app", "--abrir-ficha=civitai:4384"]) == "4384")
        #expect(ArgumentosCaptura.fichaPedida(en: ["app", "--abrir-ficha=hf:unsloth/Qwen3-8B-GGUF"]) == "unsloth/Qwen3-8B-GGUF")
        #expect(ArgumentosCaptura.fichaPedida(en: ["app", "--abrir-ficha=4384"]) == "4384")
        #expect(ArgumentosCaptura.fichaPedida(en: ["app"]) == nil)
    }

    @Test("Desde 1400 pt de contenido la ficha de Civitai tiene tres columnas útiles, sin hueco central")
    func tresColumnasEnAnchoGrande() {
        #expect(DisposicionFichaCivitai.tresColumnas(ancho: 1575))
        #expect(!DisposicionFichaCivitai.tresColumnas(ancho: 1095))
        #expect(DisposicionFichaCivitai.anchoReceta(ancho: 1095) == 340)
        #expect(DisposicionFichaCivitai.anchoReceta(ancho: 1575) == 440)
    }

    @Test("La cuantización de HF sale de los archivos del repositorio: una se muestra, varias se resumen")
    func cuantizacionDeRepositorio() {
        #expect(InsigniasModelo.desde(id: "unsloth/Llama-8B", nombre: nil, cuantizaciones: ["Q4_K_M"]).cuantizacion == "Q4_K_M")
        #expect(InsigniasModelo.desde(id: "unsloth/Llama-8B", nombre: nil, cuantizaciones: ["Q4_K_M", "Q8_0"]).cuantizacion == "varias")
        #expect(InsigniasModelo.desde(id: "unsloth/Llama-8B", nombre: nil, cuantizaciones: []).cuantizacion == nil)
    }
}
