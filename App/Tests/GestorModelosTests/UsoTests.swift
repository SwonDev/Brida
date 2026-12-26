//
//  UsoTests.swift — agregados, mapa de calor y exportación
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Uso y exportación de agregados", .serialized, .estadoDePruebaPropio)
@MainActor
struct UsoTests {
    private func cliente(_ fixture: String, registro: RegistroEjecucion) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            registro.registrar(orden)
            if case .uso = orden { return respuestaFixture(orden, fixture) }
            if case .usoRango = orden { return respuestaFixture(orden, fixture) }
            return nil
        })
    }

    @Test("El rango completo se envía; los filtros se aplican en la vista")
    func rangoCompletoSinFiltrosEnLaOrden() async throws {
        let registro = RegistroEjecucion()
        let almacen = AlmacenApp(cliente: cliente("uso_exito", registro: registro))
        almacen.rangoUso = 30
        almacen.filtroModeloUso = "inkling-2-mini"
        almacen.filtroMotorUso = "mtplx"
        await almacen.cargarUso()
        #expect(almacen.uso.fase == .listo)
        // La lectura es siempre del rango completo: los menús ofrecen todas las
        // opciones del rango y el recuento distingue «N de total»; los filtros
        // modelo/motor solo filtran lo que la persona ve, en la vista.
        #expect(registro.snapshot() == [.usoRango(ParametrosUso(dias: 30))])
        #expect(almacen.uso.marca?.fuente == "modelos-control uso")
    }

    @Test("Los totales y el mapa salen de las filas recibidas, sin prompts")
    func totalesYCalor() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let totales = UsoDatos.totales(uso)
        #expect(totales.peticiones == 45)
        #expect(totales.textoCache == "5.544.155")
        #expect(totales.textoTasaCache == "93 %", "5.544.155 de 5.937.015 tokens")
        let puntos = UsoDatos.calor(uso)
        #expect(puntos.count == 2)
        #expect(puntos.first?.dia == "2026-11-24")
        #expect(puntos.first?.hora == 8)
        #expect(puntos.last?.hora == 10)
    }

    @Test("La velocidad de varias horas es lo hecho entre lo que se tardó, y lo contado de más se dice")
    func totalesDeVariasHoras() throws {
        func fila(_ periodo: String, _ tokens: Int, _ segundos: Double) -> String {
            """
            {"periodo":"\(periodo)","modelo":"m","motor":"splash","version":null,"peticiones":10,"prompt_tokens":100,"completion_tokens":\(tokens),
             "cached_tokens":null,"prompt_tokens_con_cache":null,"ttft_medio_s":1,"ttft_max_s":1,"prefill_medio_s":1,"prefill_tok_s":1,
             "decode_tok_s":\(Double(tokens) / segundos),"tasa_cache":null,"informa_cache":0,
             "tiempos":{"ttft_n":10,"ttft_s":10,"prefill_tokens":100,"prefill_s":1,"decode_tokens":\(tokens),"decode_s":\(segundos)}}
            """
        }
        func uso(exactoDesde: String) throws -> RespuestaUso {
            try JSONDecoder().decode(RespuestaUso.self, from: Data("""
            {"version_contrato":1,"error":null,"dias":7,"exacto_desde":\(exactoDesde),"cache":[],"regresiones":[],
             "filas":[\(fila("2026-12-24T10", 100, 1)),\(fila("2026-12-25T10", 1000, 100))]}
            """.utf8))
        }
        // Una hora a 100 tok/s y otra a 10: la media de las dos diría 55.
        let totales = UsoDatos.totales(try uso(exactoDesde: "null"))
        #expect(try abs(#require(totales.decodeTokS) - 1100.0 / 101) < 0.001)
        #expect(UsoDatos.avisoExactitud(try uso(exactoDesde: "null")) == nil)
        #expect(UsoDatos.avisoExactitud(try uso(exactoDesde: "\"2026-12-25T09\""))?.contains("09:00") == true)
        #expect(UsoDatos.avisoExactitud(try uso(exactoDesde: "\"2026-12-20T09\"")) == nil, "nada de lo que se enseña es anterior")
    }

    @Test("Un historial vacío explica desde cuándo contará y no inventa ceros")
    func historialVacio() async throws {
        let registro = RegistroEjecucion()
        let almacen = AlmacenApp(cliente: cliente("uso_vacio", registro: registro))
        await almacen.cargarUso()
        #expect(almacen.uso.fase == .vacio)
        #expect(UsoDatos.motivoVacio(dias: 7).contains("primera petición"))
        #expect(UsoDatos.totales(almacen.uso.valor).textoCache == nil)
    }

    @Test("CSV y JSON exportan solo la lista blanca de campos agregados")
    func exportacionSaneada() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let csv = ExportadorUso.csv(uso)
        let json = try ExportadorUso.json(uso, rangoDias: 7)
        for documento in [csv, json] {
            for sensible in ["prompt_usuario", "contenido_prompt", "respuesta_modelo",
                             "id_cliente", "token_acceso", "api_key", "credencial"] {
                #expect(!documento.localizedCaseInsensitiveContains(sensible), "Filtró \(sensible)")
            }
        }
        #expect(csv.hasPrefix(ExportadorUso.cabeceraCSV.joined(separator: ",")))
        #expect(json.contains("\"rango_dias\" : 7"))
        #expect(json.contains("inkling-2-mini"))
    }

    @Test("La allowlist acepta cuatro rangos y filtros, pero no días arbitrarios")
    func allowlist() {
        let argv = ["uso", "--json", "--dias", "90", "--modelo", "hy4-flash", "--motor", "omlx"]
        let orden = OrdenBackend(argv: argv)
        #expect(orden?.argumentos == argv)
        #expect(OrdenBackend(argv: ["uso", "--json", "--dias", "5"]) == nil)
        #expect(OrdenBackend(argv: ["uso", "--modelo", "../ruta"]) == nil)
        #expect(OrdenBackend(argv: ["uso", "--formato", "prometheus"]) == nil)
    }
}

@Suite("Mapa de calor de Uso: rango completo", .estadoDePruebaPropio)
struct RejillaCalorUsoTests {
    private var calendario: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Madrid") ?? .current
        return c
    }
    private var ahora: Date { MarcaFrescura.parsear("2026-11-24T12:00:00+01:00") ?? Date() }

    @Test("«7 días» son 7 días y 24 celdas por día, vacías si no hay peticiones")
    func sieteDiasCompletos() throws {
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_exito")
        let rejilla = UsoDatos.rejillaCalor(uso, dias: 7, ahora: ahora, calendario: calendario)
        #expect(Set(rejilla.map(\.dia)).count == 7)
        #expect(rejilla.count == 7 * 24)
        #expect(Set(rejilla.map(\.id)).count == rejilla.count)
        let conPeticiones = rejilla.filter { $0.peticiones > 0 }
        #expect(conPeticiones.count == 2)
        #expect(rejilla.filter { $0.peticiones == 0 }.count == 7 * 24 - 2)
        #expect(UsoDatos.textoRango(7, ahora: ahora, calendario: calendario) == "18/11/26 – 24/11/26 · 7 días")
    }

    @Test("«Hoy» es un solo día con sus 24 horas")
    func hoy() {
        let rejilla = UsoDatos.rejillaCalor(nil, dias: 1, ahora: ahora, calendario: calendario)
        #expect(rejilla.count == 24)
        #expect(UsoDatos.textoRango(1, ahora: ahora, calendario: calendario) == "24/11/26 · hoy")
    }
}
