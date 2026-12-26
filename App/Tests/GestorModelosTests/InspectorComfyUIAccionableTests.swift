//
//  InspectorComfyUIAccionableTests.swift — inspector ComfyUI accionable
//
//  Lista curada, validación para guardar como plantilla, término de «Buscar», contratos de las dos
//  órdenes nuevas y su registro en el Runner. Sin runtime de ComfyUI: solo fixtures en línea.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Inspector ComfyUI accionable", .estadoDePruebaPropio)
struct InspectorComfyUIAccionableTests {
    private static let inventario: [EntradaInventarioComfyUI] = [
        EntradaInventarioComfyUI(
            id: "stabilityai/sd_xl_base_1.0",
            nombre: "SDXL Base 1.0",
            nombreArchivo: "sd_xl_base_1.0.safetensors"
        ),
    ]

    /// Modelo ausente, nodo de la lista curada y nodo que no figura en ninguna de las dos listas.
    private static let workflowMixto = """
    {"nodes":[
      {"id":1,"type":"CheckpointLoaderSimple","title":"Base","widgets_values":["modelo_ausente.safetensors"],"inputs":[],"outputs":[]},
      {"id":2,"type":"SheetSage2AudioToABC","title":"Curado","widgets_values":[],"inputs":[],"outputs":[]},
      {"id":3,"type":"NodoExternoPersonalizado","title":"Tercero","widgets_values":[],"inputs":[],"outputs":[]}
    ],"links":[],"version":0.4}
    """

    /// Todo presente y nativo: debe poder guardarse como plantilla.
    private static let workflowListo = """
    {"nodes":[
      {"id":1,"type":"CheckpointLoaderSimple","title":"Base","widgets_values":["sd_xl_base_1.0.safetensors"],"inputs":[],"outputs":[]},
      {"id":2,"type":"KSampler","title":"Muestreo","widgets_values":[42,"fixed",28,6.5,"euler","normal",1],"inputs":[],"outputs":[]}
    ],"links":[],"version":0.4}
    """

    private static let listaCurada: Set<String> = ["SheetSage2AudioToABC", "KSampler", "CheckpointLoaderSimple"]

    private static func inspeccionar(_ json: String, nombre: String = "wf.json") throws -> InformeWorkflowComfyUI {
        try InspectorComfyUI.inspeccionar(datos: Data(json.utf8), nombreArchivo: nombre, inventario: inventario).get()
    }

    @Test("La lista curada marca los nodos que figuran en ella y deja fuera a los demás")
    func listaCuradaMarcaNodos() throws {
        let marcado = InspectorComfyUI.marcarListaCurada(
            try Self.inspeccionar(Self.workflowMixto),
            listaCurada: Self.listaCurada
        )
        let porTipo = Dictionary(uniqueKeysWithValues: marcado.nodos.map { ($0.tipo, $0) })
        #expect(porTipo["SheetSage2AudioToABC"]?.enListaCurada == true)
        #expect(porTipo["NodoExternoPersonalizado"]?.enListaCurada == false)
        #expect(marcado.nodosSinResolver.map(\.tipo) == ["NodoExternoPersonalizado"])
    }

    @Test("El recurso ausente de un nodo dice si está en la lista curada")
    func detalleDelRecursoSegunLaLista() throws {
        let marcado = InspectorComfyUI.marcarListaCurada(
            try Self.inspeccionar(Self.workflowMixto),
            listaCurada: Self.listaCurada
        )
        let nodos = marcado.recursosAusentes.filter { $0.tipo == .nodoDesconocido }
        let curado = try #require(nodos.first { $0.nombre == "SheetSage2AudioToABC" })
        let externo = try #require(nodos.first { $0.nombre == "NodoExternoPersonalizado" })
        #expect(curado.detalle.contains("lista curada"))
        #expect(externo.detalle.contains("No figura"))
    }

    @Test("Un workflow con modelo ausente o nodo sin resolver no se puede validar")
    func noValidadoConAusentesOSinResolver() throws {
        let marcado = InspectorComfyUI.marcarListaCurada(
            try Self.inspeccionar(Self.workflowMixto),
            listaCurada: Self.listaCurada
        )
        #expect(marcado.validado == false)
    }

    @Test("Un workflow con todo presente y nodos resueltos sí se valida")
    func validadoCuandoTodoEstaListo() throws {
        let marcado = InspectorComfyUI.marcarListaCurada(
            try Self.inspeccionar(Self.workflowListo),
            listaCurada: Self.listaCurada
        )
        #expect(marcado.modelos.allSatisfy { $0.estado != .ausente })
        #expect(marcado.validado)
    }

    @Test("Las redacciones impiden validar, aunque el resto esté listo")
    func redaccionImpideValidar() throws {
        let json = Self.workflowListo.replacingOccurrences(
            of: "\"title\":\"Base\"",
            with: "\"title\":\"/Users/persona/secreto\""
        )
        let informe = try Self.inspeccionar(json)
        #expect(informe.cadenasRedactadas > 0)
        #expect(informe.validado == false)
    }

    @Test("«Buscar» usa el nombre del archivo sin carpetas ni extensión")
    func terminoDeBusqueda() {
        let modelo = ModeloNombradoComfyUI(
            id: "m1",
            nombre: "estilos/editorial_v2.safetensors",
            rol: "LoRA",
            nodoId: "2",
            nodoTipo: "LoraLoader",
            estado: .ausente
        )
        #expect(modelo.terminoBusqueda == "editorial_v2")
    }

    @Test("Contrato de la lista curada: se decodifica el sobre común")
    func contratoListaCurada() throws {
        let json = #"{"version_contrato":1,"nodos":["KSampler","VAEDecode"],"plantillas":["sdxl-txt2img@1"],"error":null}"#
        let respuesta = try JSONDecoder().decode(RespuestaListaCuradaComfyUI.self, from: Data(json.utf8))
        #expect(respuesta.nodos == ["KSampler", "VAEDecode"])
        #expect(respuesta.plantillas == ["sdxl-txt2img@1"])
        #expect(respuesta.error == .ninguno)
    }

    @Test("Contrato de guardar plantilla: éxito y rechazo por nodos fuera de la lista")
    func contratoGuardarPlantilla() throws {
        let ok = #"{"version_contrato":1,"nombre_archivo":"retrato-ab12cd34.json","sha256":"abc","nodos":["KSampler"],"ya_existia":false,"error":null}"#
        let exito = try JSONDecoder().decode(RespuestaGuardarPlantillaComfyUI.self, from: Data(ok.utf8))
        #expect(exito.nombreArchivo == "retrato-ab12cd34.json")
        #expect(exito.yaExistia == false)
        #expect(exito.error == .ninguno)

        let malo = #"{"version_contrato":1,"error":{"codigo":"fuera_de_lista","mensaje":"Contiene nodos fuera de la lista curada: X."}}"#
        let rechazo = try JSONDecoder().decode(RespuestaGuardarPlantillaComfyUI.self, from: Data(malo.utf8))
        #expect(rechazo.nombreArchivo == nil)
        #expect(rechazo.error == .fallo(codigo: "fuera_de_lista", mensaje: "Contiene nodos fuera de la lista curada: X."))
    }

    @Test("Las dos órdenes nuevas se registran con su forma de CLI")
    func ordenesRegistradas() {
        #expect(OrdenBackend(argv: ["comfyui-lista-curada", "--json"]) == .comfyuiListaCurada)
        #expect(OrdenBackend(argv: ["comfyui-guardar-plantilla", "--json-stdin"]) == .comfyuiGuardarPlantilla)
    }
}
