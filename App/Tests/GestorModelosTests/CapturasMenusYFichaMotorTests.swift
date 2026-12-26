//
//  CapturasMenusYFichaMotorTests.swift — capturas fuera de pantalla de los menús propios y la ficha de motor
//
//  Solo corre con BRIDA_CAPTURAS_MENUS=<carpeta nueva>. Guarda los menús «Más», los globos y la ficha de un motor,
//  en los tres idiomas, en claro y en oscuro, con letra estándar y grande, desde una ventana que nunca
//  llega a la pantalla. Nada llama al backend ni a un modelo.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Menús y ficha de motor: capturas", .estadoCompartidoEnSerie)
@MainActor
struct CapturasMenusYFichaMotorTests {
    private nonisolated static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_MENUS"]

    @Test(.enabled(if: carpeta != nil, "Requiere BRIDA_CAPTURAS_MENUS"))
    func capturas() async throws {
        let carpeta = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { Estilo.tamanoActual = .estandar }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        // BRIDA_CAPTURAS_TEMA: otro estilo; sin él, Brida.
        TemaActivo.compartido.tema = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_TEMA"].flatMap(TemaBrida.init(rawValue:)) ?? .brida
        let juego = Estilo.ficha.iconos
        for icono in IconoBrida.allCases {
            for lado in juego == .pixel ? [24, 48] : [32, 56] {
                await AlmacenIconoRaster.compartido.asegurar(IconoRaster.Clave(icono: icono, lado: lado, estilo: juego))
            }
        }
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 800, height: 900),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        for (seleccion, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
            for tamano in [Estilo.TamanoTexto.estandar, .grande] {
                Estilo.tamanoActual = tamano
                let sufijo = tamano == .estandar ? "" : "-\(tamano.rawValue)"
                for (apariencia, esquema, tema) in [(NSAppearance.Name.aqua, ColorScheme.light, "claro"),
                                                    (.darkAqua, .dark, "oscuro")] {
                    ventana.appearance = NSAppearance(named: apariencia)

                    func guardarMenu(_ nombre: String, _ titulo: String, _ acciones: [AccionMenuBrida],
                                     resaltada: Int? = nil) async throws {
                        let presentador = PresentadorMenuBrida()
                        presentador.mostrarEnPantalla = false
                        presentador.abrir(dueno: UUID(), titulo: titulo, acciones: acciones,
                                          ancla: CGRect(x: 200, y: 500, width: 120, height: 28),
                                          ventana: ventana, resaltar: resaltada)
                        defer { presentador.cerrar(animar: false) }
                        let ancho = max(PresentadorMenuBrida.anchoMinimo, presentador.panel?.frame.width ?? 160)
                        let alto = CGFloat(acciones.count) * PresentadorMenuBrida.altoFila + 2 * PresentadorMenuBrida.relleno
                        let vista = VistaMenuDesplegableBrida(presentador: presentador)
                            .environment(idioma).environment(\.locale, idioma.locale)
                            .environment(\.colorScheme, esquema)
                        try await fotografiarEsperando(vista, tamano: CGSize(width: ancho, height: alto), apariencia: apariencia,
                                                       carpeta.appendingPathComponent("\(nombre)-\(codigo)-\(tema)\(sufijo).png"))
                    }

                    try await guardarMenu("menu-cuentas", TextosZona02d.t("comun.mas"), [
                        AccionMenuBrida(titulo: TextosZona02c.t("cuentas.detalle")) {},
                        AccionMenuBrida(titulo: TextosZona02c.t("cuentas.cambiar-cuenta")) {},
                        AccionMenuBrida(titulo: TextosZona02c.t("cuentas.desvincular"), destructiva: true) {},
                    ], resaltada: 0)
                    try await guardarMenu("menu-ambitos", TextosZona02d.t("semantica.mas-ambitos"),
                                          PresentacionAmbito.secundarios.enumerated().map { indice, ambito in
                        AccionMenuBrida(titulo: PresentacionAmbito.nombreMenu(ambito), marcada: indice % 2 == 0) {}
                    }, resaltada: 1)
                    try await guardarMenu("menu-favoritos", TextosZona02d.t("comun.mas"), [
                        AccionMenuBrida(titulo: TextosZona02d.t("favoritos.buscar-en", "Civitai")) {},
                        AccionMenuBrida(titulo: TextosZona02d.t("favoritos.ver-detalle")) {},
                        AccionMenuBrida(titulo: TextosZona02d.t("favoritos.abrir-ficha-ventana")) {},
                        AccionMenuBrida(titulo: TextosZona02d.t("comun.editar")) {},
                        AccionMenuBrida(titulo: TextosZona02d.t("favoritos.quitar-de-favoritos"), destructiva: true) {},
                    ])

                    // El globo de ayuda: una frase corta y una que salta de línea.
                    let globos = VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                        VistaTooltipBrida(texto: TextosZona02d.t("comun.mas"))
                        VistaTooltipBrida(texto: TextosZona02d.t("scroll.indica-la-posicion-del-contenido-puedes"))
                    }
                    .padding(Estilo.espacioTarjeta).background(Estilo.fondo)
                    .environment(idioma).environment(\.locale, idioma.locale).environment(\.colorScheme, esquema)
                    try await fotografiarEsperando(globos, tamano: CGSize(width: 380, height: 130), apariencia: apariencia,
                                                   carpeta.appendingPathComponent("globos-\(codigo)-\(tema)\(sufijo).png"))

                    for (nombre, motor, salud) in [("ficha-motor", "simulado", nil as String?),
                                                   ("ficha-motor-mtplx", "mtplx",
                                                    #"{"estado":"degradado","motivo":"El drafter auxiliar no está instalado.","motor_nativo":true,"version_motor_nativo":"0.7.0","cobertura_rondas_pct":0.0,"modo_generacion":"MTP","drafter_activo":false,"motivo_drafter_no_disponible":"El drafter auxiliar no está instalado.","motivo_vuelta_atras":null}"#)] {
                        let json = fichaCapturaJSON(motor: motor, salud: salud)
                        let ficha = try JSONDecoder().decode(FichaServidorMotor.self, from: Data(json.utf8))
                        for ancho in [760.0, 620.0] {
                            let vista = FichaServidorMotorVista(instancia: "simulado", cliente: ClienteAjustesFalso(ficha: json),
                                                                fichaInicial: ficha)
                                .background(Estilo.superficie)
                                .environment(idioma).environment(\.locale, idioma.locale)
                                .environment(\.colorScheme, esquema).environment(SuperposicionesBrida())
                                .buttonStyle(.bridaSecundario)
                            try await fotografiarEsperando(vista, tamano: CGSize(width: ancho, height: 900), apariencia: apariencia,
                                                           carpeta.appendingPathComponent("\(nombre)-\(Int(ancho))-\(codigo)-\(tema)\(sufijo).png"))
                        }
                    }
                }
            }
        }
        ventana.close()
    }
}

/// Espera a que la vista se asiente (tareas y diseño) antes de guardarla en PNG.
@MainActor
func fotografiarEsperando(_ vista: some View, tamano: CGSize, apariencia: NSAppearance.Name, _ archivo: URL) async throws {
    let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: tamano.width, height: tamano.height),
                           styleMask: [.borderless], backing: .buffered, defer: false)
    ventana.isReleasedWhenClosed = false
    ventana.appearance = NSAppearance(named: apariencia)
    let host = NSHostingView(rootView: vista.frame(width: tamano.width, height: tamano.height, alignment: .topLeading))
    ventana.contentView = host
    for _ in 0..<8 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
    }
    defer { ventana.contentView = nil; ventana.close() }
    let mapa = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: mapa)
    try #require(mapa.representation(using: .png, properties: [:])).write(to: archivo)
}

nonisolated func fichaCapturaJSON(motor: String, salud: String?) -> String {
    let bloqueSalud = salud.map { ",\"salud_mtplx\":\($0)" } ?? ""
    return """
    {"instancia":"simulado","nombre":"Motor de prueba","puerto":8899,"servicio":null,"simulada":true,
     "activa":true,"motor":"\(motor)"\(bloqueSalud),"en_vuelo":0,"version_activa":"1.8.0",
     "versiones":[{"id":"1.7.2","etiqueta":"1.7.2","activa":false,"detalle":"Motor de prueba"},
                  {"id":"1.8.0","etiqueta":"1.8.0","activa":true,"detalle":"Motor de prueba"}],
     "conmutable":true,
     "ajustes":{"contexto":16384,"paralelismo":2,"puerto":8899,"ttl_s":600},
     "limites":{"contexto_min":1024,"contexto_max":262144,"contexto_fuente":"techo del gestor",
                "paralelismo_min":1,"paralelismo_max":8,"ttl_min_s":30,"ttl_max_s":86400,
                "puerto_min":8890,"puerto_max":8899,"puerto_editable":true,"motivo_puerto":null},
     "auto":{"arranque":true,"reinicio":true,"origen_reinicio":"Brida",
             "reinicio_editable":true,"motivo_reinicio":null},
     "efectivo":{"contexto":16384,"paralelismo":2,"ttl_s":600},
     "log":"/tmp/servidor-simulado.log"}
    """
}
