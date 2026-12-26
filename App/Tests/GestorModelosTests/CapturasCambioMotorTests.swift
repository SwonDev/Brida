//
//  CapturasCambioMotorTests.swift — capturas fuera de pantalla de «Usé X porque Y» en la ficha
//
//  Solo corre con BRIDA_CAPTURAS_MOTOR_USADO=<carpeta nueva>. Guarda la ficha recién cargada y al volver a ella,
//  en claro y en oscuro, desde una ventana que nunca llega a la pantalla.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Carga: capturas del cambio de motor", .estadoCompartidoEnSerie)
@MainActor
struct CapturasCambioMotorTests {
    private nonisolated static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_MOTOR_USADO"]

    @Test(.enabled(if: carpeta != nil, "Requiere BRIDA_CAPTURAS_MOTOR_USADO"))
    func capturas() throws {
        let carpeta = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorEstadoCargas(respuestas: [])))
        let modelo = try modeloPrueba(activo: true)
        let ultima = try JSONDecoder().decode(
            RespuestaModeloEstado.self, from: try Fixture.datos("modelo-estado-otro-motor")).modelos.first
        almacen.cargas[modelo.idBackend] = try #require(ultima)
        let trabajo = try JSONDecoder().decode(
            RespuestaTrabajo.self, from: try Fixture.datos("modelo-trabajo-otro-motor"))
        let resultado = try #require(AccionesModeloServicio(cliente: almacen.clienteAcciones)
            .resultado(deTrabajo: trabajo, operacion: .cargar, modeloId: modelo.idBackend))
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: SeleccionIdiomaApp.espanol.rawValue),
                               activar: true)
        for (apariencia, esquema, tema) in [(NSAppearance.Name.aqua, ColorScheme.light, "claro"),
                                            (.darkAqua, .dark, "oscuro")] {
            func guardar(_ nombre: String, _ vista: some View) throws {
                let tamano = CGSize(width: 520, height: 180)
                let preparada = vista.padding(Estilo.margenContenido)
                    .frame(width: tamano.width, height: tamano.height, alignment: .topLeading)
                    .background(Estilo.superficie)
                    .environment(almacen).environment(idioma).environment(\.locale, idioma.locale)
                    .environment(\.colorScheme, esquema).environment(\.reducirMovimientoBrida, true)
                    .environment(SuperposicionesBrida()).buttonStyle(.bridaSecundario)
                try fotografiar(preparada, apariencia, tamano, carpeta.appendingPathComponent("\(nombre)-\(tema).png"))
            }
            try guardar("recien-cargado", ResultadoAccionModeloVista(resultado: resultado))
            try guardar("al-volver", AccionesModeloVista(
                fila: FilaModelo(modelo: modelo, medicion: nil),
                flujo: FlujoAccionesModelo(almacen: almacen, modelo: modelo), contextoSolicitado: .constant(nil)))
        }
    }
}
