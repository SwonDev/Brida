//
//  ServiciosUsoTests.swift — declaraciones reales y recuentos de Uso
//
//  El backend publica en `estado-app` todos los modelos instalados del
//  inventario con sus modalidades. Estas pruebas usan dos capturas reales:
//  `estado-app --json` y `uso --json` del mismo momento, sin datos sintéticos.
//

import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Servicios declarados y recuentos reales de Uso", .estadoDePruebaPropio)
struct ServiciosUsoTests {
    private func estado() throws -> RespuestaEstadoApp {
        try Fixture.decodificar(RespuestaEstadoApp.self, "servicios_uso_real")
    }

    private func uso() throws -> RespuestaUso {
        try Fixture.decodificar(RespuestaUso.self, "uso_real")
    }

    @Test("El backend declara los 33 modelos del inventario y sus nueve modalidades")
    func inventarioDeclarado() throws {
        let servicios = try estado().serviciosB21
        #expect(servicios.count == 33)
        let declaradas = Set(servicios.flatMap(\.modalidades))
        #expect(declaradas.isSuperset(of: ["texto", "multimodal", "imagen", "video", "audio_voz",
                                           "musica", "embeddings", "decision", "3d"]))
        let inkling = try #require(servicios.first { $0.id == "inkling-2-mini" })
        #expect(inkling.modalidad == "texto")
        #expect(inkling.modalidades == ["texto", "multimodal"])
        #expect(inkling.motor == "mtplx")
    }

    @Test("Todas las filas de uso real tienen modalidad declarada y los recuentos cuadran")
    func recuentosReales() throws {
        let servicios = try estado().serviciosB21
        let filas = try uso().filas
        #expect(filas.count == 73)
        #expect(filas.allSatisfy { fila in servicios.contains { $0.id == fila.modelo } })

        let recuentos = ModalidadBrida.recuentos(filas.map {
            ModalidadesDeclaradas.claves(filaUso: $0, servicios: servicios)
        })
        #expect(recuentos[.texto] == filas.count)
        #expect(recuentos[.multimodal] == 48)
        #expect(recuentos[.imagen] == 0)
        #expect(recuentos[.video] == 0)
    }

    @Test("Elegir una modalidad filtra las filas con el mismo recuento visible")
    func filtroPorModalidad() throws {
        let servicios = try estado().serviciosB21
        let filas = try uso().filas
        #expect(FiltroFilasUso.aplicar(filas, modelo: "", motor: "", servicios: servicios,
                                      modalidad: .texto).count == 73)
        #expect(FiltroFilasUso.aplicar(filas, modelo: "", motor: "", servicios: servicios,
                                      modalidad: .multimodal).count == 48)
        #expect(FiltroFilasUso.aplicar(filas, modelo: "", motor: "", servicios: servicios,
                                      modalidad: .imagen).isEmpty)
    }
}
