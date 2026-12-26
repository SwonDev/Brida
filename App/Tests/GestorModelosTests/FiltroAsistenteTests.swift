//
//  FiltroAsistenteTests.swift — los chips del Registro filtran el Asistente
//
//  El estado y el periodo que escriben los chips de `PanelRegistroBrida` se
//  aplican a la auditoría real del Asistente con la misma clasificación que
//  usa el Registro para sus eventos.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private func fecha(_ texto: String) -> Date {
    RegistroEdicion.parsearFecha(texto) ?? Date(timeIntervalSince1970: 0)
}

nonisolated private let ahora = fecha("2026-12-02T12:00:00Z")

nonisolated private func auditoria(_ lineas: String) -> [RegistroAuditoriaAsistente] {
    RegistroAuditoriaAsistente.leerJSONL(lineas)
}

nonisolated private func registrosDePrueba() -> [RegistroAuditoriaAsistente] {
    auditoria("""
    {"ts":"2026-12-02T10:00:00+00:00","herramienta":"estado","estado":"ejecutada"}
    {"ts":"2026-11-30T12:00:00+00:00","herramienta":"ui_navegar","estado":"aprobada"}
    {"ts":"2026-11-29T12:00:00+00:00","herramienta":"ui_navegar","estado":"pendiente"}
    {"ts":"2026-11-28T12:00:00+00:00","herramienta":"ui_comando","estado":"denegada"}
    {"ts":"2026-10-20T12:00:00+00:00","herramienta":"ui_navegar","estado":"error"}
    {"ts":"sin-fecha","herramienta":"estado","estado":"error"}
    """)
}

@Suite("Los chips del Registro alcanzan al Asistente", .estadoDePruebaPropio)
struct FiltroAsistenteTests {

    @Test("El estado de la auditoría se clasifica con las mismas tres severidades del Registro")
    func clasificacionCompartida() {
        let casos: [(String, String?, SeveridadEvento)] = [
            ("ejecutada", nil, .info), ("aprobada", nil, .info), ("pendiente", nil, .aviso),
            ("pendiente_confirmacion", nil, .aviso), ("cancelada", nil, .aviso), ("error", nil, .error), ("denegada", nil, .aviso),
            // Pedir algo mal es un error, aunque el servidor lo rechace antes de intentarlo.
            ("denegada", "modelo", .error), ("denegada", "veto", .aviso), ("denegada", "caducada", .aviso),
            ("error", "modelo", .error), ("error", "brida", .error), ("error", "veto", .aviso),
            // Un estado que no conocemos no se da por bueno.
            ("desconocido", nil, .aviso),
        ]
        for (estado, causa, esperada) in casos {
            let suya = causa.map { #","causa":"\#($0)""# } ?? ""
            let registro = auditoria(#"{"ts":"x","herramienta":"estado","estado":"\#(estado)"\#(suya)}"#)
            #expect(registro.map(FiltroAsistenteActividad.clasificacion) == [esperada], "\(estado) · \(causa ?? "—")")
        }
    }

    @Test("El chip Error deja solo la entrada de error del Asistente")
    func error() {
        let visibles = FiltroAsistenteActividad.visibles(
            registrosDePrueba(), severidad: .error, intervalo: .todo, ahora: ahora)
        #expect(visibles.map(\.herramienta) == ["ui_navegar", "estado"])
        #expect(visibles.map(\.estado) == ["error", "error"])
    }

    @Test("El chip Aviso incluye pendientes, denegadas y canceladas, no solo los eventos")
    func aviso() {
        let visibles = FiltroAsistenteActividad.visibles(
            registrosDePrueba(), severidad: .aviso, intervalo: .todo, ahora: ahora)
        #expect(visibles.map(\.estado) == ["pendiente", "denegada"])
    }

    @Test("El chip Info conserva las ejecutadas y aprobadas")
    func info() {
        let visibles = FiltroAsistenteActividad.visibles(
            registrosDePrueba(), severidad: .info, intervalo: .todo, ahora: ahora)
        #expect(visibles.map(\.estado) == ["ejecutada", "aprobada"])
    }

    @Test("El periodo de 24 h recorta el Asistente igual que el Registro")
    func veinticuatroHoras() {
        let visibles = FiltroAsistenteActividad.visibles(
            registrosDePrueba(), severidad: nil, intervalo: .veinticuatroHoras, ahora: ahora)
        #expect(visibles.map(\.estado) == ["ejecutada"])
    }

    @Test("El periodo de 30 días conserva lo de hace tres semanas y descarta lo de hace más de un mes")
    func treintaDias() {
        let registros = auditoria("""
        {"ts":"2026-11-10T12:00:00+00:00","herramienta":"ui_navegar","estado":"error"}
        {"ts":"2026-10-20T12:00:00+00:00","herramienta":"ui_navegar","estado":"error"}
        {"ts":"sin-fecha","herramienta":"estado","estado":"error"}
        """)
        let visibles = FiltroAsistenteActividad.visibles(
            registros, severidad: nil, intervalo: .treintaDias, ahora: ahora)
        #expect(visibles.map(\.ts) == ["2026-11-10T12:00:00+00:00"])
    }

    @Test("El periodo de 7 días incluye lo reciente y excluye lo antiguo y lo ilegible")
    func sieteDias() {
        let visibles = FiltroAsistenteActividad.visibles(
            registrosDePrueba(), severidad: nil, intervalo: .sieteDias, ahora: ahora)
        #expect(visibles.map(\.estado) == ["ejecutada", "aprobada", "pendiente", "denegada"])
    }

    @Test("La auditoría real del fixture se filtra por estado sin inventar entradas")
    func fixtureReal() throws {
        let url = try #require(Bundle.module.resourceURL?.appending(path: "asistente-auditoria.jsonl"))
        let registros = RegistroAuditoriaAsistente.leerJSONL(try String(contentsOf: url, encoding: .utf8))
        #expect(registros.count == 4)
        #expect(FiltroAsistenteActividad.visibles(
            registros, severidad: .error, intervalo: .todo, ahora: ahora).isEmpty)
        #expect(FiltroAsistenteActividad.visibles(
            registros, severidad: .aviso, intervalo: .todo, ahora: ahora).map(\.estado)
            == ["pendiente", "denegada"])
        #expect(FiltroAsistenteActividad.visibles(
            registros, severidad: .info, intervalo: .todo, ahora: ahora).map(\.estado)
            == ["ejecutada", "aprobada"])
    }

    @Test("Los grupos conservan el orden y se enseñan cinco hasta pulsar Más")
    func gruposVisibles() {
        let registros = registrosDePrueba()
        let grupos = FiltroAsistenteActividad.grupos(registros)
        #expect(grupos.count == registros.count)
        #expect(grupos.map(\.registros[0].ts) == registros.map(\.ts))
        #expect(Set(grupos.map(\.id)).count == grupos.count)
        #expect(FiltroAsistenteActividad.mostradas(grupos, todas: false).count == 5)
        #expect(FiltroAsistenteActividad.mostradas(grupos, todas: true).count == grupos.count)
    }

    @Test("El límite de cinco se aplica después de filtrar y las claves vacías son «todo»")
    func limiteTrasFiltrarYClavesVacias() {
        let visibles = FiltroAsistenteActividad.visibles(
            registrosDePrueba(), severidad: .aviso, intervalo: .sieteDias, ahora: ahora)
        #expect(visibles.count == 2)
        #expect(FiltroAsistenteActividad.mostradas(
            FiltroAsistenteActividad.grupos(visibles), todas: false).count == 2)
        // Las claves que escribe el chip con «Limpiar filtros» son cadenas vacías.
        #expect(SeveridadEvento(rawValue: "") == nil)
        #expect(IntervaloFechasRegistro(rawValue: "") == nil)
        #expect(IntervaloFechasRegistro(rawValue: "") ?? .todo == .todo)
        #expect(FiltroAsistenteActividad.visibles(
            registrosDePrueba(), severidad: nil, intervalo: .todo, ahora: ahora).count == 6)
    }

    @Test("Dos grupos iguales reciben identidades distintas sin depender de la posición filtrada")
    func identidadSinIndice() {
        let registros = auditoria("""
        {"ts":"2026-12-02T10:00:00+00:00","herramienta":"estado","estado":"ejecutada"}
        {"ts":"2026-12-02T10:01:00+00:00","herramienta":"ui_navegar","estado":"ejecutada"}
        {"ts":"2026-12-02T10:00:00+00:00","herramienta":"estado","estado":"ejecutada"}
        """)
        let grupos = FiltroAsistenteActividad.grupos(registros)
        #expect(grupos.count == 3)
        #expect(grupos[0].id != grupos[2].id)
        #expect(grupos[0].id.hasPrefix("2026-12-02T10:00:00+00:00|estado|ejecutada|"))
        #expect(grupos[2].id.hasSuffix("#2"))
    }

    @Test("El temporal del render obedece TMPDIR y no cae en /var/folders")
    func temporalDeRenderEnTMPDIR() {
        let base = "/volumen-simulado/DATOS_ANTIGUOS/Brida/tmp/render/tmp"
        let url = AlmacenBrida.rutaTemporalDeRender(
            proceso: 4242, entorno: ["TMPDIR": base])
        #expect(url.path == base + "/Brida-render-4242")
        let sistema = FileManager.default.temporaryDirectory
            .appendingPathComponent("Brida-render-4242").path
        let relativo = AlmacenBrida.rutaTemporalDeRender(
            proceso: 4242, entorno: ["TMPDIR": "tmp/fuera"])
        // Un TMPDIR relativo no es válido: debe caer exactamente en el temporal del sistema.
        #expect(relativo.path == sistema)
        let travesia = AlmacenBrida.rutaTemporalDeRender(
            proceso: 4242, entorno: ["TMPDIR": "/volumen-simulado/../etc"])
        // TMPDIR con «..» tampoco: se rechaza y cae en el temporal del sistema.
        #expect(travesia.path == sistema)
    }

    @Test("Estado y periodo se combinan en el Asistente")
    func combinacion() {
        let visibles = FiltroAsistenteActividad.visibles(
            registrosDePrueba(), severidad: .aviso, intervalo: .sieteDias, ahora: ahora)
        #expect(visibles.map(\.estado) == ["pendiente", "denegada"])
        let sinNada = FiltroAsistenteActividad.visibles(
            registrosDePrueba(), severidad: nil, intervalo: .todo, ahora: ahora)
        #expect(sinNada.count == 6)
    }
}
