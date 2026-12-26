//
//  EntrenamientoLoRATests.swift — contrato de entrenamiento LoRA con la salida real del backend
//
//  La prueba decodifica la salida real de
//  `modelos-control entrenamiento-lora estado --json` (fixture `entrenamiento_lora_estado`,
//  capturada en entorno aislado y listada en el índice), no un JSON escrito a mano. La receta
//  llega con `base` anidada y su `gated`, igual que la escribe el backend.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Contrato de entrenamiento LoRA", .estadoDePruebaPropio)
struct EntrenamientoLoRATests {
    private func fixture(_ nombre: String) throws -> Data {
        let entrada = try ConformidadContratos.entrada(nombre)
        return try Data(contentsOf: ConformidadContratos.url(entrada))
    }

    @Test("La salida real de estado decodifica con la base anidada y su gated")
    func estadoReal() throws {
        let respuesta = try JSONDecoder().decode(
            RespuestaEstadoEntrenamientoLoRA.self, from: fixture("entrenamiento_lora_estado"))

        #expect(respuesta.versionContrato == 1)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.error == nil)
        #expect(respuesta.fallo == false)

        let receta = try #require(respuesta.recetas.first)
        #expect(receta.id == "krea2-raw-lora")
        #expect(receta.base.repo == "krea/Krea-2-Raw")
        #expect(receta.base.gated == true)
        #expect(receta.base.licencia == "LicenseRef-krea-2-community-license")
        #expect(receta.base.bytesAprox == 35_700_000_000)

        #expect(respuesta.runtime.instalado == false)
        #expect(respuesta.runtime.entrenador == false)
        #expect(respuesta.runtime.version == nil)
        #expect(respuesta.runtime.motivo?.isEmpty == false)

        #expect(respuesta.espacio.suficiente == true)
        #expect((respuesta.espacio.necesarioBytes ?? 0) > 30_000_000_000)
        #expect((respuesta.espacio.disponibleBytes ?? 0) > 0)

        #expect(respuesta.memoria.estado == "sin_dato")
        #expect(respuesta.memoria.medicion == nil)
        #expect(respuesta.trabajos.isEmpty)
        #expect(respuesta.adaptadores.isEmpty)
    }
}