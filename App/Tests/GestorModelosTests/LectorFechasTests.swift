//
//  LectorFechasTests.swift — el lector rápido entiende las fechas del servicio igual que el analizador completo
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Lector de fechas del servicio", .estadoDePruebaPropio)
struct LectorFechasTests {
    @Test("Las fechas con zona dan el mismo instante que el analizador de Foundation")
    func iso() throws {
        let analizador = ISO8601DateFormatter()
        var instante = 946_684_800.0
        while instante < 2_000_000_000 {
            let fecha = Date(timeIntervalSince1970: instante)
            for zona in ["GMT", "Europe/Madrid", "Asia/Kolkata", "America/St_Johns"] {
                analizador.timeZone = try #require(TimeZone(identifier: zona))
                #expect(LectorFechas.iso(analizador.string(from: fecha)) == fecha)
            }
            instante += 86_400 * 11 + 3_723
        }
        #expect(LectorFechas.iso("2026-12-25T17:39:28.250Z") == Date(timeIntervalSince1970: 1_798_220_368.25))
    }

    @Test("Las fechas sin zona son de este Mac, también al cambiar la hora")
    func locales() throws {
        let analizador = DateFormatter()
        analizador.locale = Locale(identifier: "en_US_POSIX")
        for zona in ["Europe/Madrid", "America/New_York", "Atlantic/Canary", "Asia/Shanghai"] {
            let zona = try #require(TimeZone(identifier: zona))
            analizador.timeZone = zona
            // Hora a hora durante un año: pasa por los dos cambios de hora.
            for hora in stride(from: 1_767_225_600.0, to: 1_767_225_600 + 366 * 86_400, by: 3_600) {
                for (patron, corte) in [("yyyy-MM-dd HH:mm:ss", 19), ("yyyy-MM-dd HH:mm", 16)] {
                    analizador.dateFormat = patron
                    let texto = analizador.string(from: Date(timeIntervalSince1970: hora))
                    try #require(texto.count == corte)
                    let leida = try #require(LectorFechas.local(texto, zona: zona))
                    // La hora que se repite en otoño vale por cualquiera de sus dos instantes: se compara lo que se lee.
                    #expect(analizador.string(from: leida) == texto)
                }
            }
        }
    }

    @Test("Lo que no es una fecha posible no se inventa", arguments: [
        "", "ahora", "2026-02-30T10:00:00Z", "2026-13-01T10:00:00Z", "2026-12-25T24:00:00Z", "2026-12-25T10:00:00",
        "2026-12-25T10:00:00+0100", "2026-12-25T10:00:00.Z", "2026-12-25T10:00:00Zx", "2026/12/25T10:00:00Z",
        "２０２６-12-25T10:00Z",
    ])
    func imposibles(_ texto: String) {
        #expect(LectorFechas.iso(texto) == nil)
        #expect(LectorFechas.local(texto) == nil)
    }

    @Test("Un día sin hora empieza a medianoche de este Mac")
    func dias() throws {
        let madrid = try #require(TimeZone(identifier: "Europe/Madrid"))
        #expect(LectorFechas.local("2026-07-01", zona: madrid) == LectorFechas.iso("2026-07-01T00:00:00+02:00"))
        #expect(LectorFechas.local("2026-12-25", zona: madrid) == LectorFechas.iso("2026-12-25T00:00:00+01:00"))
        #expect(LectorFechas.local("2026-02-29") == nil)
        #expect(LectorFechas.local("1798220368") == nil)
    }

    @Test("Las demás formas siguen entrando por el analizador completo")
    func respaldo() {
        #expect(FormatoNumeros.parsearFecha("2026-12-25") != nil)
        #expect(FormatoNumeros.parsearFecha("2026-12-25T10:00:00") != nil)
        #expect(FormatoNumeros.parsearFecha("1798220368") == Date(timeIntervalSince1970: 1_798_220_368))
        #expect(FormatoNumeros.parsearFecha("0000-01-01 00:00:00") == nil)
        #expect(FormatoNumeros.parsearFecha("15/12/26") == nil)
    }
}
