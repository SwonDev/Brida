//
//  PredeterminadosEstudioTests.swift — el Estudio empieza con el modelo que elige el backend.
//
//  Las dos fixtures son las de `test_eleccion_generacion.py`: la regla vive en el backend y el
//  Asistente genera con el mismo modelo.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Estudio · modelo predeterminado", .estadoDePruebaPropio)
@MainActor
struct PredeterminadosEstudioTests {
    private func contrato() throws -> (datos: Data, elegidos: [String: PredeterminadoGenerar]) {
        var objeto = try Fixture.objeto("generar_recursos_musica_real")
        objeto["predeterminados"] = try Fixture.objeto("predeterminados_musica_real")
        return try (JSONSerialization.data(withJSONObject: objeto),
                    Fixture.decodificar([String: PredeterminadoGenerar].self, "predeterminados_musica_real"))
    }

    @Test("Imagen, vídeo y música empiezan con el del backend")
    func estudio() throws {
        let (datos, elegidos) = try contrato()
        let recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
        #expect(recursos.predeterminados == elegidos)
        let almacen = AlmacenEstudio()
        almacen.recursos = recursos
        for modo in [ModoGeneracion.txt2music, .cover] {
            almacen.elegirModoMusica(modo)
            #expect(almacen.modeloMusicaId == elegidos["musica.\(modo.rawValue)"]?.modelo)
        }
        almacen.elegirModoVideo(.img2vid)
        #expect(almacen.modeloVideoId == elegidos["video.img2vid"]?.modelo)
        let deImagen = PlanEstudio.modelos(recursos)
        #expect(recursos.inicial(de: deImagen, tipo: .imagen, modo: .txt2img)?.id == elegidos["imagen.txt2img"]?.modelo)
        #expect(recursos.inicial(de: deImagen, tipo: .sfx, modo: .txt2sfx)?.id == deImagen.first?.id)
    }

    @Test("Voz empieza con la receta y el modelo del backend, y sin ellos conserva su orden")
    func voz() throws {
        let (datos, elegidos) = try contrato()
        let recursos = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: datos)
        for modo in ["tts", "clonacion", "stt"] {
            let elegido = try #require(elegidos["audio_voz.\(modo)"])
            let plantilla = try #require(PlanVoz.plantillaInicial(recursos, modo: modo))
            #expect(plantilla.referencia == elegido.plantilla)
            let modelos = PlanVoz.modelos(recursos, plantilla: plantilla)
            #expect(PlanVoz.modeloInicial(recursos, modo: modo, de: modelos)?.id == elegido.modelo)
        }
        let sinReglas = RespuestaRecursosVoz(plantillas: recursos.plantillas, recursos: recursos.recursos,
                                             motores: recursos.motores, limites: recursos.limites)
        #expect(PlanVoz.plantillaInicial(sinReglas, modo: "stt")?.id == "voxtral-stt")
    }
}
