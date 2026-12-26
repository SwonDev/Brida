//
//  CapturasVetoMotorTests.swift — capturas fuera de pantalla del aviso de versión frenada
//
//  Solo corre con BRIDA_CAPTURAS_VETO=<carpeta nueva>. Guarda la ficha y la hoja de instalación en los tres idiomas,
//  en claro y en oscuro, desde una ventana que nunca llega a la pantalla.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Motores: capturas de versiones frenadas", .estadoCompartidoEnSerie)
@MainActor
struct CapturasVetoMotorTests {
    private nonisolated static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_VETO"]

    @Test(.enabled(if: carpeta != nil, "Requiere BRIDA_CAPTURAS_VETO"))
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
        let propia = try self.propia()
        let instalacion = try await instalacion()
        let descargada = try await self.instalacion(seProbara: false)
        for (seleccion, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            let fila = try fila(codigo: codigo)
            let decision = DecisionMotor(motor: fila.id, version: "0.9.2")
            let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
            for (apariencia, esquema, tema) in [(NSAppearance.Name.aqua, ColorScheme.light, "claro"),
                                                (.darkAqua, .dark, "oscuro")] {
                func guardar(_ nombre: String, _ tamano: CGSize, _ vista: some View) throws {
                    let preparada = vista.padding(Estilo.margenContenido)
                        .frame(width: tamano.width, height: tamano.height, alignment: .topLeading)
                        .background(Estilo.superficie)
                        .environment(idioma).environment(\.locale, idioma.locale)
                        .environment(\.colorScheme, esquema).environment(\.reducirMovimientoBrida, true)
                        .environment(SuperposicionesBrida()).buttonStyle(.bridaSecundario)
                    try fotografiar(preparada, apariencia, tamano,
                                    carpeta.appendingPathComponent("\(nombre)-\(codigo)-\(tema).png"))
                }
                try guardar("ficha", CGSize(width: 760, height: 760), FrenosMotorVista(
                    fila: fila, acciones: AccionesVetoMotor(error: (decision, "disco lleno"))))
                try guardar("propia", CGSize(width: 760, height: 200), FrenosMotorVista(
                    fila: propia, acciones: AccionesVetoMotor()))
                try guardar("hoja", CGSize(width: 700, height: 760),
                            InstalacionMotorVista(instalacion: instalacion, avisos: []))
                try guardar("hoja-descargada", CGSize(width: 700, height: 760),
                            InstalacionMotorVista(instalacion: descargada, avisos: []))
            }
        }
    }

    private func fila(codigo: String) throws -> FilaMotor {
        let motores = try Fixture.objeto("motores_catalogo")["motores"] as? [[String: Any]]
        var objeto = try #require(motores?.first)
        func freno(_ causa: String, _ version: String?, decidida: Bool = false, cves: [String] = []) -> [String: Any] {
            ["causa": causa, "version": version ?? NSNull(), "motivo": NSNull(), "cves": cves,
             "decidida": decidida, "ofrecible": !decidida]
        }
        objeto["version_segura"] = "0.9.4"
        objeto["motivo_fijacion"] = "El proyecto no publica versiones ni etiquetas. Brida usa la última revisión de su "
            + "rama principal que ha comprobado."
        objeto["modelos_en_version_anterior"] = ["Inkling 2 Loop", "Inkling 2 Mini"]
        objeto["avisos_seguridad"] = avisosMflux(codigo)
        objeto["frenos"] = [freno("version", "0.9.2", decidida: true), freno("bloqueo", nil),
                            freno("cve", "0.9.3", cves: ["CVE-2026-0001", "CVE-2026-0002"]), freno("ilegible", nil)]
        return FilaMotor(try JSONDecoder().decode(MotorCatalogo.self, from: try Fixture.datos(objeto)))
    }

    /// Los dos avisos reales de MFLUX 0.25.0 (`pillow` 13.0.0 sin versión corregida y `transformers` 5.24.1 corregido en
    /// 5.25.0), tal como los redacta el backend en cada idioma.
    private func avisosMflux(_ codigo: String) -> [String] {
        let pillow = "Pillow: ImageMath integer division and modulo can trigger a hardware exception"
        let transformers = "Transformers: serve model-pin bypass allows arbitrary model loading and conditional code execution"
        switch codigo {
        case "en":
            return [
                "pillow 13.0.0 · CVE-2026-137940\nRisk: moderate. \(pillow)\n"
                    + "What Brida does: keeps MFLUX running and doesn’t change its dependencies on its own. No fixed version has been published.\n"
                    + "What you need to do: nothing.",
                "transformers 5.24.1 · CVE-2026-145808\nRisk: high. \(transformers)\n"
                    + "What Brida does: keeps MFLUX running and, when updating it, will install the fixed version (5.25.0) if it’s compatible.\n"
                    + "What you need to do: nothing.",
            ]
        case "zh":
            return [
                "pillow 13.0.0 · CVE-2026-137940\n风险：中等。\(pillow)\n"
                    + "Brida 会做什么：保持 MFLUX 运行，不会擅自更改其依赖。目前没有已发布的修复版本。\n"
                    + "你需要做什么：无需操作。",
                "transformers 5.24.1 · CVE-2026-145808\n风险：高。\(transformers)\n"
                    + "Brida 会做什么：保持 MFLUX 运行；更新时，如果有兼容的已修复版本（5.25.0），就会安装。\n"
                    + "你需要做什么：无需操作。",
            ]
        default:
            return [
                "pillow 13.0.0 · CVE-2026-137940\nRiesgo: moderado. \(pillow)\n"
                    + "Qué hace Brida: mantiene MFLUX funcionando y no cambia sus dependencias por su cuenta. No hay una versión corregida publicada.\n"
                    + "Qué tienes que hacer: nada.",
                "transformers 5.24.1 · CVE-2026-145808\nRiesgo: alto. \(transformers)\n"
                    + "Qué hace Brida: mantiene MFLUX funcionando y, al actualizarlo, instalará la versión corregida (5.25.0) si es compatible.\n"
                    + "Qué tienes que hacer: nada.",
            ]
        }
    }

    /// Un motor cuya versión puso la persona, sin nada más que contar.
    private func propia() throws -> FilaMotor {
        let motores = try Fixture.objeto("motores_catalogo")["motores"] as? [[String: Any]]
        var objeto = try #require(motores?.first)
        objeto["version_propia"] = true
        objeto["instalable"] = true
        return FilaMotor(try JSONDecoder().decode(MotorCatalogo.self, from: try Fixture.datos(objeto)))
    }

    private func instalacion(seProbara: Bool = true) async throws -> AlmacenInstalacionMotor {
        var objeto = try Fixture.objeto("motor_propuesta")
        objeto["prueba"] = ["turno_separado": seProbara, "estado": NSNull(), "detalle": NSNull()]
        objeto["veto"] = ["causa": "cve", "motivo": NSNull(), "cves": ["CVE-2026-0001"]]
        let datos = try Fixture.datos(objeto)
        let instalacion = AlmacenInstalacionMotor(
            ejecutor: MotoresDoble.respuesta(registro: RegistroMotores()) { _ in datos }, firmador: FirmadorFalsoBrida())
        await instalacion.preparar("sd-cpp")
        return instalacion
    }
}

/// Guarda la vista en PNG desde una ventana que nunca llega a la pantalla.
@MainActor
func fotografiar(_ vista: some View, _ apariencia: NSAppearance.Name, _ tamano: CGSize, _ archivo: URL) throws {
    let anfitrion = NSHostingView(rootView: vista)
    anfitrion.frame = NSRect(origin: .zero, size: tamano)
    let ventana = NSWindow(contentRect: anfitrion.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    ventana.isReleasedWhenClosed = false
    ventana.appearance = NSAppearance(named: apariencia)
    ventana.contentView = anfitrion
    ventana.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
    anfitrion.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    anfitrion.layoutSubtreeIfNeeded()
    let imagen = try #require(anfitrion.bitmapImageRepForCachingDisplay(in: anfitrion.bounds))
    anfitrion.cacheDisplay(in: anfitrion.bounds, to: imagen)
    let png = try #require(imagen.representation(using: .png, properties: [:]))
    try png.write(to: archivo, options: .withoutOverwriting)
}
