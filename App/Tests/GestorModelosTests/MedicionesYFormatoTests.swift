//
//  MedicionesYFormatoTests.swift — procedencia de tok/s y formato es_ES
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Mediciones y formato español", .estadoDePruebaPropio)
struct MedicionesYFormatoTests {
    private func prueba(_ modelo: String, _ motor: String, _ fecha: String, _ tok: Double?,
                        estado: String = "ok") -> MedicionPrueba {
        MedicionPrueba(fecha: fecha, motor: motor, modelo: modelo,
                       estado: estado, tokS: tok, detalle: nil)
    }

    @Test("Última medición válida por modelo y motor, con fecha")
    func ultimaValida() {
        let todas = [
            prueba("inkling-2-mini", "mtplx", "2026-11-25 14:59:43", 55.1),
            prueba("inkling-2-mini", "mtplx", "2026-11-26 10:32:51", 69.9),
            prueba("inkling-2-mini", "mtplx", "2026-11-26 10:43:47", 29.2),
            prueba("inkling-2-mini", "mtplx", "2026-11-25 15:00:16", 0, estado: "aplazada"),
        ]
        let ultimas = Mediciones.ultimasValidas(todas)
        #expect(ultimas.count == 1)
        let elegida = ultimas["inkling-2-mini|mtplx"]
        #expect(elegida?.tokS == 29.2)
        #expect(elegida?.fecha == "2026-11-26 10:43:47")
    }

    @Test("Sin benchmark, la prueba de pruebas.jsonl es solo un dato orientativo con su fecha")
    func tokDeInkling() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        let inkling = try #require(estado.modelos.first { $0.id == "inkling-2-mini" })
        let medicion = prueba("inkling-2-mini", "mtplx", "2026-11-26 10:43:47", 29.2)
        let fila = FilaModelo(modelo: inkling, medicion: medicion)
        #expect(fila.tokS == nil)
        #expect(fila.resumen.orientativo?.tokS == 29.2)
        #expect(fila.tokFuente.contains("solo orientativa"))
        #expect(fila.tokFuente.contains("26/11/26 10:43"))
    }

    @Test("FormatStyle es_ES: decimal con coma y miles con punto")
    func formatoEspanol() {
        #expect(FormatoNumeros.gib(65.8) == "65,8 GB")
        #expect(FormatoNumeros.entero(262_144) == "262.144")
        #expect(FormatoNumeros.tokS(90.9) == "90,9 tok/s")
    }

    @Test("El disco cuenta de 1.000 en 1.000 y la memoria de 1.024 en 1.024, y las dos dicen GB")
    func discoYMemoria() {
        // Los mismos casos que `test_cantidades.py` y `cantidades.rs`.
        for (bytes, escrito) in [
            (0, "0 B"), (999, "999 B"), (32_768, "33 KB"), (999_600, "1 MB"), (270_000_000, "270 MB"),
            (35_700_000_000, "35,7 GB"), (17_179_869_184, "17,2 GB"), (1_995_218_165_760, "2 TB"),
            (7_890_000_000_000, "7,89 TB"),
        ] as [(Int64, String)] {
            #expect(FormatoNumeros.bytes(bytes) == escrito)
        }
        #expect(FormatoNumeros.bytes(gib: 16) == "17,2 GB")
        #expect(FormatoNumeros.bytes(35_700_000_000, locale: Locale(identifier: "en")) == "35.7 GB")
        #expect(FormatoNumeros.memoria(17_179_869_184) == "16 GB")
        #expect(FormatoNumeros.memoria(512 * 1_048_576) == "512 MB")
        #expect(FormatoNumeros.gib(128) == "128 GB")
    }
}
