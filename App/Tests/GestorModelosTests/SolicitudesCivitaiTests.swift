//
//  SolicitudesCivitaiTests.swift — `explorar` Civitai no recibe campos de HF
//
//  El backend rechaza «campos de HF con proveedor civitai» y formatos que no
//  sean SafeTensor o GGUF; estas pruebas fijan esa frontera.
//

import GestorModelosCore
import Testing

@Suite(.estadoDePruebaPropio) struct SolicitudesCivitaiTests {
    @Test func civitaiNoEnviaFiltrosDeHF() {
        let filtros = FiltrosExplorador(tarea: "text-generation", formato: "MLX", cabeAhora: true)
        let s = SolicitudesCatalogo.buscar(proveedor: .civitai, consulta: "anime", cursor: nil, filtros: filtros)
        #expect(s.filtrosHf.pipelineTag == nil)
        #expect(s.filtrosHf.cabeAhora == nil)
        #expect(s.filtrosHf.formatos == nil)
        #expect(s.filtrosCivitai.formatos == nil)  // «MLX» no existe en Civitai
        #expect(s.filtrosCivitai.cabeAhora == true)
    }

    @Test func civitaiAceptaSafeTensor() {
        let filtros = FiltrosExplorador(formato: "SafeTensor")
        let s = SolicitudesCatalogo.buscar(proveedor: .civitai, consulta: "x", cursor: nil, filtros: filtros)
        #expect(s.filtrosCivitai.formatos == ["SafeTensor"])
    }

    @Test func hfConservaSusFiltros() {
        let filtros = FiltrosExplorador(tarea: "text-generation", formato: "MLX", cabeAhora: true)
        let s = SolicitudesCatalogo.buscar(proveedor: .hf, consulta: "qwen", cursor: nil, filtros: filtros)
        #expect(s.filtrosHf.pipelineTag == "text-generation")
        #expect(s.filtrosHf.cabeAhora == true)
        #expect(s.filtrosCivitai.cabeAhora == nil)
    }
}
