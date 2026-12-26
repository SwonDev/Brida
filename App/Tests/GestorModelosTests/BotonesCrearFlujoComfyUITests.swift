// portabilidad: fixture sintético — análisis de flujo ComfyUI inventado para probar cuándo se pregunta al quitarlo
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Botones crear · flujo importado de ComfyUI", .serialized, .estadoDePruebaPropio)
@MainActor
struct BotonesCrearFlujoComfyUITests {
    /// Entorno con el flujo importado; `motivo` es por qué ComfyUI no deja importarlo otra vez.
    private func montar(motivo: Bool) async throws -> (entorno: FlujosComfyUITests.Entorno, vista: VistaPulsable) {
        let e = try FlujosComfyUITests.entorno()
        let con = try FlujosComfyUITests.analisis {
            if motivo { $0["motivo"] = ["codigo": "nodos", "texto": "Falta un nodo que este flujo necesita"] }
        }
        let sin = try FlujosComfyUITests.analisis { $0["importado"] = NSNull() }
        e.ejecutor.responder = { [ejecutor = e.ejecutor] orden, _ in
            switch orden {
            case .comfyuiFlujosAnalizar:
                return ejecutor.ordenes.contains(.comfyuiFlujosQuitar) ? sin : con
            case .comfyuiFlujosQuitar:
                return Data(#"{"version_contrato": 1, "flujo": "image_z_image_turbo", "importado": null, "error": null}"#.utf8)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        await e.almacen.elegir(FlujosComfyUITests.zImage)
        #expect(e.almacen.analisis?.importado != nil)
        #expect((e.almacen.analisis?.motivo != nil) == motivo)
        return (e, VistaPulsable(conCapasDePrueba(VistaFlujoComfyUI(almacen: e.almacen))))
    }

    @Test("Un flujo que se puede volver a importar se quita sin preguntar, y «Importar» queda en su sitio")
    func quitarSinPreguntar() async throws {
        let (e, pulsable) = try await montar(motivo: false)
        defer { pulsable.cerrar(); try? FileManager.default.removeItem(at: e.raiz) }
        try await pulsable.pulsar(TextosZona02d.t("comfyui.flujo.quitar"))
        try await pulsable.esperar("«Importar»") { pulsable.ofrece(TextosZona02d.t("comfyui.flujo.importar")) }
        #expect(e.ejecutor.ordenes.filter { $0 == .comfyuiFlujosQuitar }.count == 1)
    }

    @Test("Si ya no se podría volver a importar, pregunta una vez antes de quitarlo")
    func quitarPreguntaSiNoVuelve() async throws {
        let (e, pulsable) = try await montar(motivo: true)
        defer { pulsable.cerrar(); try? FileManager.default.removeItem(at: e.raiz) }
        try await pulsable.pulsar(TextosZona02d.t("comfyui.flujo.quitar"))
        try await pulsable.esperar("la pregunta") {
            pulsable.textos.contains(TextosZona02d.t("comfyui.flujo.quitar-sin-vuelta"))
        }
        #expect(!e.ejecutor.ordenes.contains(.comfyuiFlujosQuitar))
        try await pulsable.pulsar(TextosZona02d.t("comfyui.flujo.quitar-confirmar"))
        try await pulsable.esperar("que quede sin importar") { e.almacen.analisis?.importado == nil }
        #expect(e.ejecutor.ordenes.filter { $0 == .comfyuiFlujosQuitar }.count == 1)
    }
}
