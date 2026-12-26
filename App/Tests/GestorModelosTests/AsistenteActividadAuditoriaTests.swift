//
//  AsistenteActividadAuditoriaTests.swift — bloque «Asistente · herramientas» de Actividad sobre una auditoría de fixture
//
//  La fixture es un `asistente-auditoria.jsonl` con las líneas que escribe el servidor de Brida, la última cortada
//  a propósito: una escritura interrumpida no debe tumbar la lectura. Cubre el lector, la presentación de cada
//  fila (fecha local, título de Brida, estado en español, quién confirmó) y el almacén de Actividad.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private func registrosDeFixture() throws -> [RegistroAuditoriaAsistente] {
    let url = try #require(Bundle.module.resourceURL?.appending(path: "asistente-auditoria.jsonl"))
    return RegistroAuditoriaAsistente.leerJSONL(try String(contentsOf: url, encoding: .utf8))
}

@Test(.estadoDePruebaPropio) func auditoriaDelFixtureOmiteLaLineaCortada() throws {
    let registros = try registrosDeFixture()
    #expect(registros.count == 4)
    #expect(registros.map(\.estado) == ["ejecutada", "pendiente", "aprobada", "denegada"])
    #expect(registros.contains { $0.herramienta == "mcp__brida_ui_navegar" && $0.confirmadoPor == "app" })
}

@Test("El lector E2E muestra únicamente la auditoría aislada de su ranura", .estadoDePruebaPropio)
func lectorE2EAuditaLaRanuraAsignada() throws {
    // El lector E2E solo acepta carpetas bajo `<prefijo de ranuras>/<n>/almacen`; el prefijo sale
    // del mismo cálculo que usa el lector, sin rutas de volúmenes fijas.
    let prefijo = AlmacenBrida.prefijoDeRanuras(entorno: ProcessInfo.processInfo.environment)
    let raizRanuras = URL(fileURLWithPath: prefijo, isDirectory: true).appending(path: "5/almacen", directoryHint: .isDirectory)
    let directorio = raizRanuras.appending(path: ".auditoria-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directorio) }

    let json = #"{"ts":"2026-11-29T01:00:00Z","herramienta":"mcp__brida_ui_navegar","estado":"ejecutada"}"#
    try Data((json + "\n").utf8).write(to: directorio.appending(path: "asistente-auditoria.jsonl"))

    let lector = try #require(LectorArchivosLocalesSistema.paraE2E(rutaDirectorio: directorio.path))
    let registros = try lector.auditoriaAsistente()
    #expect(registros.map(\.estado) == ["ejecutada"])
    #expect(registros.first?.herramienta == "mcp__brida_ui_navegar")
}

@Test("El lector E2E rechaza rutas fuera de las ranuras de Brida", .estadoDePruebaPropio)
func lectorE2ERechazaRaicesExternas() {
    #expect(LectorArchivosLocalesSistema.paraE2E(rutaDirectorio: NSTemporaryDirectory()) == nil)
    #expect(LectorArchivosLocalesSistema.paraE2E(rutaDirectorio: AlmacenBrida.prefijoDeRanuras(entorno: ProcessInfo.processInfo.environment) + "/13/almacen") == nil)
}

@Test(.estadoDePruebaPropio) func cadaFilaDeLaAuditoriaDiceTituloFechaYEstadoSinJergaNiIso() throws {
    let filas = try registrosDeFixture().flatMap { FiltroAsistenteActividad.grupos([$0]) }
    for fila in filas {
        #expect(!fila.frase.contains("mcp__"))
        #expect(!fila.frase.contains("ui_navegar"))
        #expect(!fila.frase.contains("+00:00"))
        #expect(!fila.frase.contains("T15:"))
        #expect(!fila.cuando.contains("+00:00"))
        #expect(!fila.cuando.contains("T15:"))
        #expect(!fila.cuando.isEmpty)
    }
    #expect(filas[0].frase == "El Asistente consultó cómo está Brida.")
    #expect(filas[1].frase == "El Asistente te pidió permiso para abrir una sección.")
    #expect(filas[2].frase == "Diste permiso al Asistente para abrir una sección.")
    #expect(filas[3].frase == "Brida no dejó al Asistente abrir una sección.")
}

@Test("Pedir permiso, recibirlo y hacerlo es un solo asunto: queda cómo acabó", .estadoDePruebaPropio)
func unaFilaPorAsunto() {
    let lineas = ["ejecutada", "aprobada", "pendiente"].map {
        #"{"ts":"2026-11-29T01:00:00Z","herramienta":"ui_navegar","estado":"\#($0)","confirmado_por":"app","confirmacion_id":"a"}"#
    } + [#"{"ts":"2026-11-29T00:00:00Z","herramienta":"estado","estado":"ejecutada"}"#]
    let filas = FiltroAsistenteActividad.comoAcabaron(RegistroAuditoriaAsistente.leerJSONL(lineas.joined(separator: "\n")))
    #expect(filas.map(\.estado) == ["ejecutada", "ejecutada"])
    #expect(PresentacionAsistente.fraseAuditoria(filas[0]).contains("con tu permiso"))
}

@Test("Repetir una petición ya cerrada no tapa que la persona se negó ni que ya se hizo", .estadoDePruebaPropio, arguments: [
    ("cancelada", "No diste permiso al Asistente para borrar un modelo."), ("ejecutada", "El Asistente borró un modelo con tu permiso."),
])
func repetirNoTapaElFinal(final: String, frase: String) {
    let lineas = [#""denegada","causa":"modelo""#, "\"\(final)\"", #""pendiente""#].map {
        #"{"ts":"2026-11-29T01:00:00Z","herramienta":"modelo_borrar","confirmado_por":"app","confirmacion_id":"a","estado":\#($0)}"#
    }
    let filas = FiltroAsistenteActividad.comoAcabaron(RegistroAuditoriaAsistente.leerJSONL(lineas.joined(separator: "\n")))
    #expect(filas.map(PresentacionAsistente.fraseAuditoria) == [frase])
}

@Test("Actividad identifica sección y tipo de acción sin mostrar datos de consulta", .estadoDePruebaPropio)
func actividadMuestraResumenSeguroDeFiltro() throws {
    let json = #"{"ts":"2026-11-29T01:00:00Z","herramienta":"mcp__brida_ui_filtrar","nivel":"accion","estado":"ejecutada","detalle":"sk-abcdefghijklmnop","resumen":{"tipo":"filtrar","seccion":"inventario","consulta":"consulta privada"}}"#
    let registro = try #require(RegistroAuditoriaAsistente.leerJSONL(json).first)

    #expect(PresentacionAsistente.fraseAuditoria(registro) == "El Asistente aplicó un filtro en Inventario.")
}

@Test("Actividad muestra la auditoría del servidor, la más reciente primero", .estadoDePruebaPropio)
func actividadMuestraLaAuditoria() async throws {
    let ejecutor = EjecutorDoble { orden in
        guard case .actividad = orden else { return nil }
        return respuestaFixture(orden, "actividad_exito")
    }
    let almacen = AlmacenApp(
        cliente: BackendCliente(ejecutor: ejecutor),
        lector: LectorLocalDoble(auditoriaDatos: try registrosDeFixture()),
        ahora: { MarcaFrescura.parsear("2026-11-28T15:30:00+00:00") ?? Date() }
    )
    await almacen.cargarActividad()
    let auditoria = try #require(almacen.actividadSistema.valor?.auditoriaAsistente)
    #expect(auditoria.count == 4)
    #expect(auditoria.first?.estado == "denegada")
    #expect(auditoria.last?.estado == "ejecutada")
}
