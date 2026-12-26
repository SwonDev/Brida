//
//  CapturasHojasTextoLegibilidadTests.swift — capturas fuera de pantalla de hojas y preferencias de modelo
//
//  Solo corre con BRIDA_CAPTURAS_HOJAS=<carpeta nueva>. Guarda el sello de la app, la hoja de apertura de
//  una instancia, la confirmación de retención y las preferencias de un modelo, en es, en y zh, en claro
//  y en oscuro, desde una ventana que nunca llega a la pantalla. Nada llama al backend ni a un modelo.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Hojas y preferencias de modelo: capturas", .estadoCompartidoEnSerie)
@MainActor
struct CapturasHojasTextoLegibilidadTests {
    private nonisolated static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_HOJAS"]

    @Test(.enabled(if: carpeta != nil, "Requiere BRIDA_CAPTURAS_HOJAS"))
    func capturas() async throws {
        let carpeta = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] {
                await AlmacenIconoRaster.compartido.asegurar(IconoRaster.Clave(icono: icono, lado: lado))
            }
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        let preferencias = PreferenciasApp(defaults: DefaultsDePrueba.nuevo())
        let perfil = ParametrosChatPerfil(modelo: "inkling-2-mini", motor: "omlx", temperatura: 0.1, topP: 0.8,
                                          maxTokens: 2_048, origen: "usuario", activo: true)
        let carpetaDestino = FileManager.default.temporaryDirectory.appendingPathComponent("omp-prueba").path
        let destino = DestinoAperturaSeleccion(id: "omp",
                                               destino: DestinoApertura(id: "omp", titulo: "OMP", directorio: carpetaDestino),
                                               modelo: "inkling-2-mini", instancia: "omp", perfil: perfil)
        let cambio = CambioSeleccion(modelo: "mlx-community/kokoro-82m-bf16", retencion: nil, campo: .mantener)
        let fila = FilaModelo(modelo: try modeloPrueba(activo: false), medicion: nil)
        for (seleccion, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
            for (apariencia, esquema, tema) in [(NSAppearance.Name.aqua, ColorScheme.light, "claro"),
                                                (.darkAqua, .dark, "oscuro")] {
                func guardar(_ nombre: String, _ tamano: CGSize, _ vista: some View) async throws {
                    let preparada = vista
                        .frame(width: tamano.width, height: tamano.height, alignment: .topLeading)
                        .background(Estilo.superficie)
                        .environment(almacen).environment(preferencias)
                        .environment(idioma).environment(\.locale, idioma.locale)
                        .environment(\.colorScheme, esquema).environment(\.reducirMovimientoBrida, true)
                        .environment(SuperposicionesBrida()).buttonStyle(.bridaSecundario)
                    try await fotografiarEsperando(preparada, tamano: tamano, apariencia: apariencia,
                                                   carpeta.appendingPathComponent("\(nombre)-\(codigo)-\(tema).png"))
                }
                try await guardar("sello", CGSize(width: 420, height: 110), SelloMarcaBrida().padding(Estilo.margenContenido))
                try await guardar("hoja-apertura", CGSize(width: 480, height: 280), ConfirmacionAperturaVista(destino: destino))
                try await guardar("hoja-retencion", CGSize(width: 480, height: 420),
                                  ConfirmacionRetencionVista(cambio: cambio, preferencias: preferencias))
                try await guardar("preferencias-modelo", CGSize(width: 520, height: 320),
                                  PreferenciasModeloVista(fila: fila).padding(Estilo.margenContenido))
            }
        }
    }
}
