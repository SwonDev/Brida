//
//  MusicaCandidatosTests.swift — fichas individuales y ACE Music
//
//  Fixtures reales de `generar`; sin generación ni descarga.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Candidatos musicales y ACE Music", .estadoDePruebaPropio)
struct MusicaCandidatosTests {
    private func recursos() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_musica_real")
    }

    @Test("MiniMax Music 3 y YuE2 tienen ficha individual")
    func fichasIndividuales() throws {
        let fichas = PresentacionCandidatoMusical.fichas(try recursos().recursos)
        let nombres = fichas.map(\.nombre)
        #expect(nombres.contains("MiniMax Music 3"))
        #expect(nombres.contains("YuE2"))
        #expect(fichas.count >= 2)
        for ficha in fichas {
            #expect(!ficha.revision.isEmpty)
            #expect(!ficha.licencia.isEmpty)
            #expect(!ficha.runtime.isEmpty)
        }
    }

    @Test("YuE2 advierte su licencia de pesos; MiniMax Music 3 dice «Sin dato»")
    func licenciasSeparadas() throws {
        let fichas = PresentacionCandidatoMusical.fichas(try recursos().recursos)
        let yue2 = try #require(fichas.first { $0.familia == "yue2" })
        #expect(yue2.licencia == "CC BY-NC 4.0")
        #expect(yue2.advertenciaLicencia?.contains("CC BY-NC") == true)
        let music3 = try #require(fichas.first { $0.familia == "minimax_music3" })
        #expect(music3.licencia == "Sin dato")
        #expect(music3.advertenciaLicencia == nil)
        #expect(music3.runtime == "MLX-Audio")
        #expect(yue2.runtime == "ComfyUI")
    }

    @Test("ACE-Step es una ficha aparte; nunca se confunde con ACE Music")
    func aceStepNoEsAceMusic() throws {
        let fichas = PresentacionCandidatoMusical.fichas(try recursos().recursos)
        let aceStep = try #require(fichas.first { $0.familia == "ace_step15" })
        #expect(aceStep.nombre == "ACE-Step 1.5")
        #expect(aceStep.nombre != "ACE Music")
        #expect(!fichas.contains { $0.nombre.localizedCaseInsensitiveContains("ACE Music") })
    }

    @Test("ACE Music v1 Flash aparece como candidato con ficha de sus pesos verificados")
    func candidatoACEFlash() throws {
        let datos = Data(#"{"id":"lm/","carpeta":"huggingface","motor":"acemusic","nombre":"ACE Music v1 Flash","familia":"ace_music_flash","revision":"c01db1a4d8a63356c1cc624fe7a170b2cb98176d","licencia":"Community License","verificado":true,"origen":"huggingface"}"#.utf8)
        let recurso = try JSONDecoder().decode(RecursoGenerar.self, from: datos)
        let fichas = PresentacionCandidatoMusical.fichas([recurso])
        let aceMusic = try #require(fichas.first { $0.familia == "ace_music_flash" })
        #expect(aceMusic.nombre == "ACE Music v1 Flash")
        #expect(aceMusic.revision == "c01db1a4d8a63356c1cc624fe7a170b2cb98176d")
        #expect(aceMusic.licencia == "Community License")
        #expect(PresentacionCandidatoMusical.nombreProducto("ace_step15") == "ACE-Step 1.5")
    }

    @Test("El inventario real no publica licencia de MiniMax ni revisión de YuE2: se dice «sin dato»")
    func datosAusentesHonestos() throws {
        let recursos = try recursos().recursos
        let music3 = try #require(recursos.first { $0.familia == "minimax_music3" })
        #expect(music3.licencia == nil)
        let datos = PresentacionCandidatoMusical.datos(music3)
        #expect(datos.licencia == nil)
        let yue2 = try #require(recursos.first { $0.familia == "yue2" && $0.carpeta == "checkpoints" })
        #expect(PresentacionCandidatoMusical.datos(yue2).revision == nil)
    }

    @Test("ACE Music y ACE-Step conservan nombres de producto distintos")
    @MainActor
    func nombresDistintos() {
        #expect(PresentacionCandidatoMusical.nombreProducto("ace_music_flash") == "ACE Music v1 Flash")
        #expect(PresentacionCandidatoMusical.nombreProducto("ace_step15") == "ACE-Step 1.5")
        #expect(PresentacionCandidatoMusical.nombreProducto("minimax_music3") == "MiniMax Music 3")
    }
}
