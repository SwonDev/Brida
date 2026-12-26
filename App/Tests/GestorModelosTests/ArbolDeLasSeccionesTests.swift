//
//  ArbolDeLasSeccionesTests.swift — en las 21 secciones, todo lo que se pulsa tiene nombre y VoiceOver lo encuentra
//

import AppKit
import ArbolPulsable
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelosCore
@testable import GestorModelos

@Suite("Las 21 secciones con VoiceOver", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ArbolDeLasSeccionesTests {
    /// Con lo que contesta el servicio y sin que conteste nada: los avisos y los «Reintentar» solo salen entonces.
    enum Datos: String, CaseIterable { case conDatos = "con datos", sinRespuesta = "sin respuesta" }

    @Test("Todo lo que se pulsa tiene nombre y se alcanza", arguments: Datos.allCases)
    func todoSeAlcanza(_ caso: Datos) async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("arbol-secciones-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: carpeta)
        }
        _ = FuentesBrida.registrar()
        let grabadas = try RespuestasDeMuestra(carpeta: caso == .conDatos ? nil : carpeta.appendingPathComponent("vacia").path,
                                               locale: Locale(identifier: "es"))
        var fallos: [String] = []
        #expect(Seccion.todas.count == 21)
        for seccion in Seccion.todas {
            let (datos, explorador) = await CapturasSeccionesTests.preparar(seccion, idioma: .espanol, texto: .estandar,
                                                                            carpeta: carpeta, grabadas: grabadas)
            let vista = datos.raiz { ShellView(estado: datos.estado).environment(explorador) }
                .environment(\.locale, datos.idioma.locale).environment(\.reducirMovimientoBrida, true)
            // Alta: lo que una lista aún no ha montado no está en el árbol.
            let revisor = RevisorDelArbol(vista, ancho: 1_200, alto: 2_400, declararCliente: ClienteAccesibilidadPrueba.declarar)
            await revisor.asentar(500)
            // La barra lateral es una sola parada de Tab (las flechas la recorren) y la de arriba aporta el resto.
            if revisor.paradas().count < 5 { fallos.append("\(seccion.id): solo \(revisor.paradas().count) paradas de Tab") }
            fallos += revisor.fallos().map { "\(seccion.id): \($0)" }
            revisor.cerrar()
        }
        #expect(fallos.isEmpty, "\(fallos.count):\n\(fallos.joined(separator: "\n"))")
    }
}
