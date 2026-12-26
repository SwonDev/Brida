//
//  FacetasSemanticasTests.swift — facetas visibles y combinables
//
//  Se prueba en los seams públicos: el modelo que alimenta la barra visible, la
//  interpretación de la consulta en lenguaje natural y las facetas que llegan al
//  Runner. La respuesta es una fixture del contrato `busqueda_semantica`; nunca
//  se consulta ni se escribe el almacén real.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Facetas visibles y combinables en Búsqueda semántica", .serialized, .estadoDePruebaPropio)
struct FacetasSemanticasTests {
    private func respuesta() throws -> RespuestaBusquedaSemantica {
        try JSONDecoder().decode(RespuestaBusquedaSemantica.self, from: Fixture.datos("buscar_semantico_facetas"))
    }

    @Test("Los recuentos del contrato alimentan fabricante, formato, arquitectura y modalidad")
    func cuatroFacetasVisiblesConRecuento() throws {
        let r = try respuesta()
        let recuentos = try #require(r.recuentos)
        #expect(FacetasSemanticasVisibles.claves == ["fabricante", "formato", "moe", "modalidad"])
        let fabricantes = FacetasSemanticasVisibles.opciones(
            recuentos: recuentos, filtros: FiltrosFacetas(), interpretadas: FiltrosFacetas(), clave: "fabricante")
        #expect(fabricantes.map(\.valor) == ["qwen", "deepseek"])
        #expect(fabricantes.map(\.cuenta) == [4, 2])
        let formatos = FacetasSemanticasVisibles.opciones(
            recuentos: recuentos, filtros: FiltrosFacetas(), interpretadas: FiltrosFacetas(), clave: "formato")
        #expect(formatos.map(\.valor) == ["mlx", "gguf", "coreml", "safetensors"])
        let arquitecturas = FacetasSemanticasVisibles.opciones(
            recuentos: recuentos, filtros: FiltrosFacetas(), interpretadas: FiltrosFacetas(), clave: "moe")
        #expect(arquitecturas.map(\.valor) == ["false", "true"])
        #expect(arquitecturas.map(\.cuenta) == [4, 3])
        let modalidades = FacetasSemanticasVisibles.opciones(
            recuentos: recuentos, filtros: FiltrosFacetas(), interpretadas: FiltrosFacetas(), clave: "modalidad")
        #expect(modalidades.map(\.valor) == ["texto", "vision"])
        #expect(FacetasSemanticasVisibles.etiqueta("moe", "true") == "MoE")
        #expect(FacetasSemanticasVisibles.etiqueta("moe", "false") == "Densa")
        #expect(FacetasSemanticasVisibles.etiqueta("formato", "mlx") == "MLX")
    }

    @Test("El logo del fabricante se resuelve con el identificador del recuento")
    func logoDelFabricante() {
        #expect(LogoProveedor.archivo(para: "qwen") == "qwen")
        #expect(LogoProveedor.archivo(para: "deepseek") == "deepseek")
        #expect(FacetasSemanticasVisibles.idLogo("qwen") == "qwen")
    }

    @Test("Las facetas interpretadas de la consulta natural se marcan como activas")
    func consultaEnLenguajeNatural() throws {
        let r = try respuesta()
        let interpretadas = try #require(r.facetasFiltros)
        let opciones = FacetasSemanticasVisibles.opciones(
            recuentos: try #require(r.recuentos), filtros: FiltrosFacetas(),
            interpretadas: interpretadas, clave: "formato")
        #expect(opciones.first(where: { $0.valor == "mlx" })?.seleccionada == true)
        #expect(opciones.first(where: { $0.valor == "gguf" })?.seleccionada == false)
        let chips = FacetasSemanticasVisibles.chips(filtros: FiltrosFacetas(), interpretadas: interpretadas)
        #expect(chips.map(\.clave) == ["fabricante", "formato", "moe"])
        #expect(chips.allSatisfy { $0.interpretada })
        #expect(chips.map(\.titulo) == ["Fabricante: Qwen", "Formato: MLX", "MoE"])
    }

    @Test("Elegir otro valor de la misma faceta la sustituye y repetirlo la quita")
    func elegirYQuitar() async throws {
        let captura = CapturaStdin()
        let cliente = BackendCliente(ejecutor: EjecutorFacetas(captura: captura, fixture: "buscar_semantico_facetas"))
        let almacen = AlmacenApp(cliente: cliente)
        almacen.busqueda.consulta = "modelos MoE de Qwen en MLX"

        await almacen.fijarFaceta("formato", valor: "gguf")
        #expect(almacen.busqueda.filtros.formato == "gguf")
        #expect(almacen.busqueda.filtros.fabricante == nil)
        #expect(almacen.busqueda.filtros.moe == nil)

        await almacen.fijarFaceta("fabricante", valor: "deepseek")
        await almacen.fijarFaceta("moe", valor: "false")
        #expect(almacen.busqueda.filtros.formato == "gguf")
        #expect(almacen.busqueda.filtros.fabricante == "deepseek")
        #expect(almacen.busqueda.filtros.moe == false)

        await almacen.fijarFaceta("formato", valor: "gguf")
        #expect(almacen.busqueda.filtros.formato == nil)
        #expect(almacen.busqueda.filtros.fabricante == "deepseek")
        #expect(almacen.busqueda.filtros.moe == false)

        let dato = await captura.ultimoStdin()
        let objeto = try #require(dato.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let filtros = try #require(objeto["filtros"] as? [String: Any])
        #expect(filtros["fabricante"] as? String == "deepseek")
        #expect(filtros["moe"] as? Bool == false)
        #expect(filtros["formato"] == nil)
    }

    @Test("Quitar una faceta interpretada la deja quitada al repetir la búsqueda")
    func quitarInterpretada() async throws {
        let captura = CapturaStdin()
        let cliente = BackendCliente(ejecutor: EjecutorFacetas(captura: captura, fixture: "buscar_semantico_facetas"))
        let almacen = AlmacenApp(cliente: cliente)
        almacen.busqueda.consulta = "modelos MoE de Qwen en MLX"
        await almacen.buscarSemantico()
        #expect(almacen.busqueda.respuesta?.facetasFiltros?.formato == "mlx")

        await almacen.fijarFaceta("formato", valor: "mlx")
        #expect(almacen.busqueda.filtros.formato == nil)
        #expect(almacen.busqueda.filtros.fabricante == "qwen")
        #expect(almacen.busqueda.filtros.moe == true)
        #expect(almacen.busqueda.consulta == "modelos")
    }

    @Test("A 1100 px solo Catálogo, Inventario y Recomendaciones quedan visibles")
    func ambitosVisiblesYMast() {
        #expect(PresentacionAmbito.primarios == ["catalogo", "inventario", "recomendaciones"])
        #expect(PresentacionAmbito.secundarios == ["descargas", "actividad", "detectados", "fichas"])
        #expect(Set(PresentacionAmbito.primarios + PresentacionAmbito.secundarios) == Set(EstadoBusqueda.ambitos))
        #expect(PresentacionAmbito.nombreMenu("detectados") == "Modelos detectados")
        #expect(PresentacionAmbito.nombreMenu("fichas") == "Fichas consultadas")
        #expect(PresentacionAmbito.nombreMenu("actividad") == "Actividad")
    }
}

// MARK: - Dobles locales

/// Guarda el JSON que el almacén envía al Runner; nunca ejecuta `modelos-control`.
private actor CapturaStdin {
    private var ultimo: Data?

    func guardar(_ dato: Data?) {
        guard let dato else { return }
        ultimo = dato
    }

    func ultimoStdin() -> Data? { ultimo }
}

private struct EjecutorFacetas: EjecutorBackend, Sendable {
    let captura: CapturaStdin
    let fixture: String

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await captura.guardar(jsonStdin)
        return try respuestaFixture(orden, fixture).get()
    }
}
