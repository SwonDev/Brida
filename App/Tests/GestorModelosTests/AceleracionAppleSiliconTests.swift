//
//  AceleracionAppleSiliconTests.swift — fila e interruptor
//
//  Dobles con la forma real del contrato: la app solo pinta lo que el backend
//  declara. La prueba de la fila cubre etiqueta, estado y si el interruptor puede
//  accionarse; la del almacén, preparar y confirmar con la huella.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private func decodifica<T: Decodable>(_ tipo: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(tipo, from: Data(json.utf8))
}

nonisolated private func estadoJSON(estado: String = "desactivada", instalada: Bool = false,
                                    soporte: String = "compatible",
                                    aviso: String? = nil) -> String {
    let avisoJSON = aviso.map { "\"\($0)\"" } ?? "null"
    return """
    {"version_contrato":1,"estado":"ok","error":null,"aceleracion":{
      "estado":"\(estado)","soporte":"\(soporte)","chip":"Apple M5 Max","macos":"27.2",
      "macos_minimo":"27.0","commit":"2e388d9b731cd4ec1bc2c9949f6fb6a4aea3b718",
      "version":"1.1.0","licencia":"GPL-3.0","licencia_url":"https://www.gnu.org/licenses/gpl-3.0.txt",
      "repositorio":"https://github.com/luix93/ComfyUI-AppleSilicon-Optimized",
      "instalada":\(instalada),"ruta":"/ruta/de/pruebas/comfyui/custom_nodes/ComfyUI-AppleSilicon-Optimized",
      "runtime":"/ruta/de/pruebas/runtimes/comfyui/v0.46.0","python":"3.12.16",
      "torch":"2.15.0","torchvision":"0.29.2","torch_mps":true,"commit_instalado":null,
      "respaldo":null,"modos_aproximados":{"cache":false,"atencion_dispersa":false,
      "int8_atencion":false,"int8_ext":false,
      "aviso_int8":"INT8 del paquete: con esa opción activada, YuE tardó un 68 % menos (2 muestras) pero dio otra salida con la misma semilla; cambia el resultado.",
      "detalle":"apagados"},
      "perfil":"conservador","perfil_detalle":"Perfil conservador: kernels FP8/INT8/DiT/Conv3D.",
      "rendimiento":"Apagado por defecto. Ganancia marginal en SDXL y SD 1.5; en vídeo va más lento.",
      "activada_por_defecto":false,
      "dependencias":[{"nombre":"mtlflashattn","version":"0.2.0","sha256":"72c1ab4d"},
                      {"nombre":"ninja","version":"1.13.2","sha256":"fd82e26c"}],
      "puede_activar":\(!instalada && soporte != "no_compatible"),
      "puede_desactivar":\(instalada),"aviso":\(avisoJSON)}}
    """
}

nonisolated final class ClienteAceleracionFalso: ClienteAceleracionAppleSilicon, @unchecked Sendable {
    var estado: String
    var preparacion: String
    var aplicar: String
    private(set) var accionesPreparadas: [AccionAceleracionAppleSilicon] = []
    private(set) var entradasAplicadas: [EntradaAceleracionAppleSilicon] = []

    init(estado: String = estadoJSON(),
         preparacion: String = """
         {"version_contrato":1,"estado":"ok","error":null,"preparacion":{
          "accion":"activar","commit":"2e388d9b731cd4ec1bc2c9949f6fb6a4aea3b718","version":"1.1.0",
          "licencia":"GPL-3.0","ruta":"/ruta","runtime":"/runtime","soporte":"compatible","aviso":null,
          "sin_red":false,"red":{"usa":true,"proveedores":["github.com","files.pythonhosted.org"],"detalle":"solo al instalar"},
          "estado_actual":"desactivada","huella":"huella-1",
          "dependencias":[{"nombre":"ninja","version":"1.13.2","sha256":"fd82e26c"}],
          "respaldo":"Copia completa del entorno"}}
         """,
         aplicar: String = """
         {"version_contrato":1,"estado":"ok","error":null,
          "resultado":{"accion":"activar","cambio":true,"mensaje":"Aceleración instalada.","commit":"2e388d9",
          "version":"1.1.0","respaldo":"/respaldo"},"aceleracion":null}
         """) {
        self.estado = estado
        self.preparacion = preparacion
        self.aplicar = aplicar
    }

    func estadoAceleracionAppleSilicon() async throws -> RespuestaAceleracionAppleSilicon {
        try decodifica(RespuestaAceleracionAppleSilicon.self, estado)
    }

    func prepararAceleracionAppleSilicon(_ accion: AccionAceleracionAppleSilicon,
                                         sinRed: Bool) async throws -> RespuestaPrepararAceleracionAppleSilicon {
        accionesPreparadas.append(accion)
        return try decodifica(RespuestaPrepararAceleracionAppleSilicon.self, preparacion)
    }

    func aplicarAceleracionAppleSilicon(_ entrada: EntradaAceleracionAppleSilicon) async throws
        -> RespuestaAplicarAceleracionAppleSilicon {
        entradasAplicadas.append(entrada)
        return try decodifica(RespuestaAplicarAceleracionAppleSilicon.self, aplicar)
    }
}

@Suite("Aceleración Apple Silicon · contrato", .estadoDePruebaPropio)
struct AceleracionContratoTests {
    @Test("El estado activo expone versión corta, licencia y modos apagados")
    func estadoActivo() throws {
        let respuesta = try decodifica(RespuestaAceleracionAppleSilicon.self,
                                       estadoJSON(estado: "activa", instalada: true))
        let estado = try #require(respuesta.aceleracion)
        #expect(estado.estaActiva)
        #expect(estado.commitCorto == "2e388d9")
        #expect(estado.textoVersion == "1.1.0 · 2e388d9")
        #expect(estado.textoLicencia.contains("GPL-3.0"))
        #expect(estado.modosAproximados.todosApagados)
        #expect(estado.modosAproximados.int8Ext == false)
        #expect(estado.modosAproximados.avisoInt8?.contains("cambia el resultado") == true)
        #expect(estado.modosAproximados.avisoInt8?.contains("68 %") == true)
        #expect(estado.puedeDesactivar)
        #expect(!estado.puedeActivar)
    }

    @Test("Nace apagado y el texto no promete exactitud ni ganancia")
    func textoHonesto() throws {
        let respuesta = try decodifica(RespuestaAceleracionAppleSilicon.self, estadoJSON())
        let estado = try #require(respuesta.aceleracion)
        #expect(estado.activadaPorDefecto == false)
        let rendimiento = try #require(estado.rendimiento)
        #expect(rendimiento.contains("marginal"))
        #expect(rendimiento.contains("vídeo"))
        for texto in [rendimiento, estado.perfilDetalle ?? ""] {
            #expect(!texto.contains("exacto"))
            #expect(!texto.contains("coincide con ComfyUI"))
        }
        #expect(estado.dependencias?.map(\.texto) == ["mtlflashattn 0.2.0", "ninja 1.13.2"])
    }

    @Test("No compatible no ofrece activar y conserva el aviso")
    func noCompatible() throws {
        let respuesta = try decodifica(RespuestaAceleracionAppleSilicon.self,
                                       estadoJSON(estado: "no_compatible", soporte: "no_compatible",
                                                  aviso: "Este paquete necesita Apple Silicon."))
        let estado = try #require(respuesta.aceleracion)
        #expect(estado.estado == .noCompatible)
        #expect(!estado.esCompatible)
        #expect(estado.aviso?.contains("Apple Silicon") == true)
    }

    @Test("Preparar decodifica la huella y la red declarada")
    func preparacion() throws {
        let respuesta = try decodifica(RespuestaPrepararAceleracionAppleSilicon.self, """
        {"version_contrato":1,"estado":"ok","error":null,"preparacion":{
         "accion":"activar","commit":"2e388d9b731cd4ec1bc2c9949f6fb6a4aea3b718","version":"1.1.0",
         "licencia":"GPL-3.0","ruta":"/ruta","runtime":"/runtime","soporte":"compatible","aviso":null,
         "sin_red":false,"red":{"usa":true,"proveedores":["files.pythonhosted.org"],"detalle":"solo al instalar"},
         "estado_actual":"desactivada","huella":"huella-1"}}
        """)
        let prep = try #require(respuesta.preparacion)
        #expect(prep.esActivacion)
        #expect(prep.huella == "huella-1")
        #expect(prep.red.usa)
    }
}

@Suite("Aceleración Apple Silicon · almacén e interruptor", .estadoDePruebaPropio)
@MainActor
struct AceleracionAlmacenTests {
    @Test("Cargar deja el estado y la etiqueta del interruptor")
    func cargar() async {
        let almacen = AlmacenAceleracionAppleSilicon(cliente: ClienteAceleracionFalso())
        await almacen.cargar()
        #expect(almacen.fase == .listo)
        #expect(almacen.estaActiva == false)
        #expect(almacen.puedeAlternar)
        #expect(almacen.etiquetaInterruptor == "Instalar en ComfyUI")
        #expect(almacen.textoEstado == "Desactivada")
        #expect(almacen.textoProgreso == nil)
    }

    @Test("Activa: preparar activar y confirmar con la huella mostrada")
    func activar() async {
        let cliente = ClienteAceleracionFalso()
        let almacen = AlmacenAceleracionAppleSilicon(cliente: cliente)
        await almacen.cargar()
        await almacen.alternar()
        #expect(cliente.accionesPreparadas == [.activar])
        #expect(almacen.preparacion?.huella == "huella-1")
        #expect(almacen.preparacion?.dependencias?.first?.texto == "ninja 1.13.2")
        await almacen.confirmar()
        #expect(cliente.entradasAplicadas.first?.huella == "huella-1")
        #expect(almacen.preparacion == nil)
        #expect(almacen.aviso == "Aceleración instalada.")
    }

    @Test("Activa: el interruptor prepara desactivar")
    func desactivar() async {
        let cliente = ClienteAceleracionFalso(estado: estadoJSON(estado: "activa", instalada: true))
        let almacen = AlmacenAceleracionAppleSilicon(cliente: cliente)
        await almacen.cargar()
        #expect(almacen.estaActiva)
        #expect(almacen.etiquetaInterruptor == "Instalada en ComfyUI")
        await almacen.alternar()
        #expect(cliente.accionesPreparadas == [.desactivar])
    }

    @Test("No compatible deshabilita el interruptor")
    func noCompatibleDeshabilita() async {
        let almacen = AlmacenAceleracionAppleSilicon(
            cliente: ClienteAceleracionFalso(estado: estadoJSON(estado: "no_compatible",
                                                               soporte: "no_compatible")))
        await almacen.cargar()
        #expect(!almacen.puedeAlternar)
        #expect(almacen.textoEstado == "No compatible")
    }

    @Test("Un error del backend se muestra como dato, no como caída")
    func errorDeBackend() async {
        let almacen = AlmacenAceleracionAppleSilicon(cliente: ClienteAceleracionFalso(
            estado: """
            {"version_contrato":1,"estado":"error","error":{"codigo":"confirmacion",
             "mensaje":"La confirmación no coincide."},"aceleracion":null}
            """))
        await almacen.cargar()
        #expect(almacen.avisoEsError)
        #expect(almacen.aviso?.contains("confirmación") == true)
    }

    @Test("Si la relectura falla con un estado ya cargado, se conserva y se avisa")
    func relecturaFallidaConEstado() async {
        let cliente = ClienteAceleracionFalso()
        let almacen = AlmacenAceleracionAppleSilicon(cliente: cliente)
        await almacen.cargar()
        #expect(almacen.estado != nil)
        cliente.estado = """
        {"version_contrato":1,"estado":"error","error":{"codigo":"runtime",
         "mensaje":"No se pudo leer el runtime."},"aceleracion":null}
        """
        await almacen.releer()
        #expect(almacen.estado != nil)
        #expect(almacen.avisoEsError)
        #expect(almacen.aviso?.contains("runtime") == true)
    }
}
