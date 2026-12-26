#if !BRIDA_SIN_CAPTURAS
// Solo la UI de la ranura de pruebas recibe un recurso `generar` de fixture para
// poder mostrar el formulario del Estudio sin instalar pesos ni iniciar un
// motor.
#if DEBUG
import Foundation
import GestorModelosCore

@MainActor
enum SemillaCapturaBorradores {
    static let idModelo = "diffusion_models/krea2_turbo_int8_convrot.safetensors"

    /// `true` desde que la semilla dejó el inventario de muestra en el almacén.
    private(set) static var sembrado = false

    static var habilitada: Bool {
        ArgumentosCaptura.entornoDeRanura()
            && ProcessInfo.processInfo.environment["BRIDA_R6_13_DEBUG_FIXTURE"] == "estudio-recuperacion"
    }

    /// Recursos de muestra del recurso empaquetado. `.process("Resources")` aplana los
    /// subdirectorios en el paquete de la app: se busca primero la ruta del código fuente y,
    /// si no existe, el nombre plano (igual que `SemillaCapturaFlujos`).
    static func recursosDeMuestra() throws -> RespuestaRecursosGenerar {
        guard let url = Bundle.module.url(forResource: "generar-recursos", withExtension: "json",
                                          subdirectory: "CapturasRecursos")
                ?? Bundle.module.url(forResource: "generar-recursos", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Data(contentsOf: url))
    }

    static func aplicar(en almacen: AlmacenEstudio) -> Bool {
        guard habilitada else { return false }
        do {
            let recursos = try recursosDeMuestra()
            guard let modelo = recursos.recursos.first(where: { $0.id == idModelo }) else {
                diagnosticar("el recurso de muestra no contiene \(idModelo)")
                return false
            }
            // Sin backend real: no se comprueban los componentes de un modelo que no está instalado.
            almacen.sembrandoCapturaComponentes = true
            defer { almacen.sembrandoCapturaComponentes = false }
            almacen.recursos = recursos
            almacen.carga = .listo
            almacen.modalidad = .imagen
            almacen.elegirModo(.txt2img)
            almacen.elegirModelo(modelo.id)
            almacen.prompt = "Faro recuperado para la prueba"
            sembrado = true
            almacen.leerGaleria()
            almacen.cargarVideos()
            diagnosticar("sembrado: modelos=\(almacen.modelos.count) modelo=\(almacen.modeloId)")
            return true
        } catch {
            diagnosticar("no se pudo leer el recurso de muestra: \(error)")
            return false
        }
    }

    /// Deja constancia legible en la carpeta temporal de la prueba (solo ranura de pruebas).
    private static func diagnosticar(_ texto: String) {
        guard let raiz = ProcessInfo.processInfo.environment["BRIDA_TMP"] else { return }
        try? (texto + "\n").write(toFile: raiz + "/semilla-r613.txt", atomically: true, encoding: .utf8)
    }
}
#endif
#endif
