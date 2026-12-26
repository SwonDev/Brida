//
//  AccionesAllowlistTests.swift — la confirmación de ajuste no ensancha la allowlist
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Allowlist de acciones explícitas", .estadoDePruebaPropio)
struct AccionesAllowlistTests {
    @Test("La forma de preparación no cambia y la de confirmación es nueva")
    func formasDeAjuste() {
        let preparar = OrdenBackend(argv: ["ajuste", "contexto", "id-1", "8192", "--json"])
        #expect(preparar == .ajuste(.contexto(ident: "id-1", tokens: 8192)))
        #expect(preparar?.argumentos == ["ajuste", "contexto", "id-1", "8192", "--json"])
        #expect(preparar?.usaStdinJSON == false)

        let confirmar = OrdenBackend(argv: ["ajuste", "contexto", "id-1", "8192", "--json-stdin"])
        #expect(confirmar == .ajusteConfirmar(.contexto(ident: "id-1", tokens: 8192)))
        #expect(confirmar?.argumentos == ["ajuste", "contexto", "id-1", "8192", "--json-stdin"])
        #expect(confirmar?.usaStdinJSON == true)
        #expect(confirmar?.limiteStdin == 4 * 1024)
    }

    @Test("Las cinco acciones del menú solo existen tras el prefijo ajuste")
    func sinÓrdenesDirectas() {
        for argv in [
            ["contexto", "id-1", "8192"], ["razonamiento", "id-1", "auto"],
            ["motor", "id-1", "omlx"], ["imponer", "id-1", "on"], ["activar", "org/repo"],
        ] {
            #expect(OrdenBackend(argv: argv) == nil)
            #expect(OrdenBackend.esDenegada(argv))
        }
        #expect(OrdenBackend(argv: ["ajuste", "activar", "org/repo", "--json-stdin"])
            == .ajusteConfirmar(.activar(repo: "org/repo")))
        #expect(OrdenBackend(argv: ["ajuste", "imponer", "id-1", "on", "--json-stdin"])
            == .ajusteConfirmar(.imponer(ident: "id-1", forzar: true)))
    }

    @Test("Cargar, parar y reiniciar siguen siendo órdenes `modelo`, nunca las del dueño")
    func accionesLocales() {
        #expect(OrdenBackend(argv: ["modelo", "cargar", "id-1", "--json"]) == .modeloCargar("id-1"))
        #expect(OrdenBackend(argv: ["modelo", "liberar", "id-1", "--json"]) == .modeloLiberar("id-1"))
        #expect(OrdenBackend(argv: ["modelo", "reiniciar", "id-1", "--json"]) == .modeloReiniciar("id-1"))
        #expect(OrdenBackend(argv: ["cargar", "id-1"]) == nil)
        #expect(OrdenBackend(argv: ["liberar"]) == nil)
        #expect(OrdenBackend(argv: ["reiniciar", "id-1"]) == nil)
    }

    @Test("La confirmación de carga va por stdin y con tope de 4 KB")
    func confirmacionDeCarga() {
        for (accion, esperado) in [
            ("cargar", OrdenBackend.modeloCargarConfirmar("id-1")),
            ("liberar", OrdenBackend.modeloLiberarConfirmar("id-1")),
            ("reiniciar", OrdenBackend.modeloReiniciarConfirmar("id-1")),
        ] {
            let orden = OrdenBackend(argv: ["modelo", accion, "id-1", "--json-stdin"])
            #expect(orden == esperado)
            #expect(orden?.usaStdinJSON == true)
            #expect(orden?.limiteStdin == 4 * 1024)
            #expect(orden?.argumentos.last == "--json-stdin")
        }
        #expect(OrdenBackend(argv: ["modelo", "estado", "--json"]) == .modeloEstado)
        #expect(OrdenBackend(argv: ["modelo", "estado", "id-1", "--json"]) == nil)
    }
}
