#if !BRIDA_SIN_CAPTURAS
import Foundation
import GestorModelosCore

/// Carga fixtures de solo lectura para documentar sin consultar el backend.
enum SemillaCapturaFichas {
    static func aplicar(proveedor: ProveedorCatalogo, en almacen: AlmacenExplorador) -> Bool {
        guard let nombre = ArgumentosCaptura.fixtureR1(), nombre == proveedor.rawValue else { return false }
        let archivo = nombre == "civitai"
            ? "captura-civitai-ficha-4384"
            : "captura-hf-ficha-qwen3-8b-gguf"
        guard let url = Bundle.module.url(forResource: archivo, withExtension: "json", subdirectory: "CapturasFichas")
                ?? Bundle.module.url(forResource: archivo, withExtension: "json"),
              let datos = try? Data(contentsOf: url),
              let respuesta = try? JSONDecoder().decode(RespuestaExplorar.self, from: datos),
              var item = respuesta.items.first else { return false }
        // Sin el servicio nadie calcula el encaje y la ficha se quedaría en «Comprobando…».
        if proveedor == .hf {
            item.encaje = EncajeCatalogo(cabe: true, bytes: 5_027_784_512, memoriaGib: 6.4, topeGib: 104, razon: "cabe")
        }

        var lista = almacen.estado(proveedor)
        lista.fase = .listo
        lista.items = [item] + respuesta.items.dropFirst()
        lista.consulta = proveedor == .hf ? "unsloth/Qwen3-8B-GGUF" : "DreamShaper"
        lista.cursor = nil
        lista.capturado = respuesta.capturado
        lista.solicitud = nil
        lista.filtroLocal = nil
        switch proveedor {
        case .hf: almacen.hf = lista
        case .civitai:
            almacen.civitai = lista
            almacen.enumsCivitai = respuesta.enums
        }
        almacen.ficha = EstadoFicha(fase: .listo, item: item, mensaje: nil)
        almacen.plan = EstadoPlanPreparado()
        return true
    }

    static func consulta(proveedor: ProveedorCatalogo) -> String {
        proveedor == .hf ? "unsloth/Qwen3-8B-GGUF" : "DreamShaper"
    }
}
#endif
