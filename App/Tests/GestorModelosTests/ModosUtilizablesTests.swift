import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Modos del Estudio y familias antiguas", .estadoDePruebaPropio)
@MainActor
struct ModosUtilizablesTests {
    private let plantillas: [[String: Any]] = [
        ["id": "sdxl-img2img", "version": 1, "motor": "comfyui", "tipo": "imagen",
         "modo": "img2img", "familias": ["sdxl"]],
        ["id": "flux-video", "version": 1, "motor": "comfyui", "tipo": "video",
         "modo": "txt2vid", "familias": ["flux"]],
        ["id": "sd15-musica", "version": 1, "motor": "comfyui", "tipo": "musica",
         "modo": "txt2music", "familias": ["sd15"]],
        ["id": "krea2-txt2img", "version": 1, "motor": "comfyui", "tipo": "imagen",
         "modo": "txt2img", "familias": ["krea2"]],
    ]

    private func respuesta(con recursosCompatibles: [String] = []) throws -> RespuestaRecursosGenerar {
        let recursos = recursosCompatibles.compactMap { referencia -> [String: Any]? in
            guard let plantilla = plantillas.first(where: { "\($0["id"] ?? "")@v\($0["version"] ?? 1)" == referencia }),
                  let familias = plantilla["familias"] as? [String], let familia = familias.first,
                  let motor = plantilla["motor"] as? String else { return nil }
            return ["id": "checkpoints/\(referencia).safetensors", "carpeta": "checkpoints",
                    "motor": motor, "nombre": referencia, "familia": familia,
                    "plantillas": [referencia], "verificado": true]
        }
        let datos = try JSONSerialization.data(withJSONObject: ["plantillas": plantillas, "recursos": recursos])
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
    }

    @Test("Las plantillas antiguas sin checkpoint no salen; una familia actual sigue disponible")
    func ocultaSoloFamiliasAntiguasSinRecurso() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try respuesta()

        #expect(almacen.modosDisponibles == [.txt2img])
        #expect(almacen.modosVideoDisponibles.isEmpty)
        #expect(almacen.modosMusicaDisponibles.isEmpty)
    }

    @Test("Un recurso verificado de la familia vuelve a mostrar su modo")
    func muestraModoConCheckpointCompatible() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try respuesta(con: ["sdxl-img2img@v1", "flux-video@v1", "sd15-musica@v1"])

        #expect(almacen.modosDisponibles.contains(.img2img))
        #expect(almacen.modosVideoDisponibles.contains(.txt2vid))
        #expect(almacen.modosMusicaDisponibles.contains(.txt2music))
        #expect(almacen.modosDisponibles.contains(.txt2img))
    }
}
