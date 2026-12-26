//
//  AsistenteRegistroYFixtureOmpTests.swift — decodificador sobre un turno real de omp, presentación y auditoría
//
//  La fixture es la salida real de omp 19.2.1 para un turno con dos herramientas de Brida y un
//  modelo simulado. Las filas de Actividad salen de la auditoría del servidor (un único bloque).
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private func eventosDelTurnoReal() throws -> [EventoChatVLM] {
    let url = try #require(Bundle.module.resourceURL?.appending(path: "omp-rpc-turno-brida.jsonl"))
    let lineas = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
    return try lineas.flatMap { try DecodificadorMarcosOmp.eventos(desde: Data($0.utf8)) }
}

@Test(.estadoDePruebaPropio) func decodificadorDelTurnoRealDeOmpDaLasHerramientasYElTextoUnaVez() throws {
    let eventos = try eventosDelTurnoReal()
    let llamadas = eventos.compactMap { evento -> String? in
        if case let .llamadaHerramienta(nombre, _, _) = evento { return nombre }
        return nil
    }
    #expect(llamadas == ["mcp__brida_estado", "mcp__brida_ui_navegar"])
    let texto = eventos.compactMap { evento -> String? in
        if case let .texto(trozo) = evento { return trozo }
        return nil
    }.joined()
    #expect(texto == "Necesito tu confirmación en Brida para abrir Motores.")
}

@Test(.estadoDePruebaPropio) func resultadoDenegadoConPrefijoDeErrorSeInterpreta() {
    let texto = "Error: {\"estado\": \"denegada\", \"motivo\": \"destino prohibido por la política de Brida\"}"
    #expect(ResultadoHerramientaAsistente.interpretar(texto).estado == .denegada)
}

@Test(.estadoDePruebaPropio) func nombresDeHerramientaNuncaSaleNJergaMCP() {
    #expect(PresentacionAsistente.tituloHerramienta("mcp__brida_ui_navegar") == "Abrir una sección")
    #expect(PresentacionAsistente.tituloHerramienta("ui_navegar") == "Abrir una sección")
    #expect(PresentacionAsistente.tituloHerramienta("mcp__brida_otra") == "Acción de Brida")
    for nombre in CatalogoHerramientasBrida.nombres {
        let titulo = PresentacionAsistente.tituloHerramienta("mcp__brida_\(nombre)")
        #expect(titulo != "Acción de Brida" && titulo != nombre, "herramienta sin título: \(nombre)")
    }
}

@Test(.estadoDePruebaPropio) func estadosDeAuditoriaSeDicenEnEspanol() {
    #expect(PresentacionAsistente.estado("ejecutada") == "Hecha")
    #expect(PresentacionAsistente.estado("aprobada") == "Aprobada")
    #expect(PresentacionAsistente.estado("cancelada") == "Cancelada")
    #expect(PresentacionAsistente.estado("denegada") == "Denegada")
    #expect(PresentacionAsistente.estado("algo nuevo") == "Sin estado")
}

@Test(.estadoDePruebaPropio) func filaDeAuditoriaDiceQueQuisoYComoAcabo() throws {
    let linea = #"{"ts":"2026-11-30T10:19:03+00:00","herramienta":"ui_navegar","nivel":"accion","estado":"aprobada","detalle":"Abre la sección «Motores» en Brida.","confirmado_por":"app","confirmacion_id":"abc"}"#
    let registro = try JSONDecoder().decode(RegistroAuditoriaAsistente.self, from: Data(linea.utf8))
    let fila = try #require(FiltroAsistenteActividad.grupos([registro]).first)
    #expect(fila.frase == "Diste permiso al Asistente para abrir una sección.")
    #expect(!fila.frase.contains("ui_navegar"))
    #expect(!fila.cuando.contains("T15:19"))
    #expect(!fila.cuando.isEmpty)
}
