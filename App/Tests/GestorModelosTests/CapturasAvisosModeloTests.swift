//
//  CapturasAvisosModeloTests.swift — el idioma que un modelo no declara y de quién son
//  las conversaciones guardadas en disco
//
//  Solo corre con BRIDA_CAPTURAS_AVISOS=<carpeta>. Nada llama al backend ni a un modelo.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de los avisos antes de elegir", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasAvisosModeloTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_AVISOS"]

    @Test("Recomendaciones sin tu idioma y las conversaciones guardadas", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("avisos-\(UUID().uuidString)")
        for carpeta in [salida, temporal] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let guardadas = Data(#"""
        {"version_contrato":1,"estado":"ok","error":null,"limite_gib":46,"automatico":true,"bytes":26843545600,"disco":null,"conversaciones":[
         {"ruta":"/c","motor":"mlx-serve","nombre_motor":"MLX-Serve","modelo":null,"nombre":null,"bytes":17179869184,"limite_gib":20},
         {"ruta":"/c/1","motor":"mlx-serve","nombre_motor":"MLX-Serve","modelo":"uno","nombre":"Mistral 5 Nano","bytes":9663676416,
          "limite_gib":null,"huerfana":true},
         {"ruta":"/c/2","motor":"mlx-serve","nombre_motor":"MLX-Serve","modelo":null,"nombre":null,"bytes":4294967296,
          "limite_gib":null,"ajena":true}]}
        """#.utf8)
        let espacio = AlmacenEspacio(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: guardadas))
        }))
        await espacio.cargarConversaciones()
        var otros = try #require(JSONDecoder().decode(
            CacheRecomendaciones.self, from: Fixture.datos("recomendaciones-senales")).candidatos.first)
        otros.idiomas = ["fr", "de"]
        var ninguno = otros
        ninguno.idiomas = []
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] {
                let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal, ejecutor: EjecutorDoble { _ in nil })
                func guardar<V: View>(_ nombre: String, _ ancho: CGFloat, @ViewBuilder _ vista: () -> V) async throws {
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz(vista).environment(\.locale, entorno.idioma.locale), ancho: ancho, alto: 700, oscuro: oscuro,
                        en: salida.appendingPathComponent("\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
                try await guardar("destacado", 1_000) {
                    RecomendadoParaEsteMac(candidato: otros, contexto: ContextoRecomendados(), evaluados: 25) {}
                        .padding(Estilo.espacioSeccion)
                }
                try await guardar("conversaciones", 860) {
                    PanelConversaciones(almacen: espacio) { _ in }.padding(Estilo.espacioSeccion)
                }
                try await guardar("recomendacion", 720) {
                    HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                        ForEach([otros, ninguno], id: \.idiomas) { candidato in
                            TarjetaCandidato(candidato: candidato, razon: RazonRecomendacion(codigo: "cabe", texto: "—", fuente: ""),
                                             tokS: candidato.tokS) {}
                        }
                    }
                    .frame(height: 260).padding(Estilo.espacioSeccion)
                }
            }
        }
    }
}
