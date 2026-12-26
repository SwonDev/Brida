//
//  CapturasAcabadoEstudioTests.swift — el Estudio en la ventana entera, con letra normal y grande, en los tres idiomas
//
//  Solo corre con BRIDA_CAPTURAS_ACABADO=<carpeta>. Nada llama al servicio ni a un modelo.
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas del acabado del Estudio", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasAcabadoEstudioTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ACABADO"]

    private func foto(_ nombre: String, _ modalidad: ModalidadEstudio, _ lados: (CGFloat, CGFloat), idioma: String = "es",
                      grande: Bool = false, oscuro: Bool = false, terminada: Bool = true,
                      ajustar: (AlmacenesEstudio) -> Void = { _ in }) async throws {
        let carpeta = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let escena = try await EscenaAcabado.ventana(modalidad, ancho: lados.0, alto: lados.1, tamano: grande ? .grande : .estandar,
                                                     idioma: idioma, terminada: terminada, creaciones: 8, ajustar: ajustar)
        defer { escena.cerrar() }
        escena.ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
        await escena.asentar(350)
        let mapa = try #require(escena.host.bitmapImageRepForCachingDisplay(in: escena.host.bounds))
        escena.host.cacheDisplay(in: escena.host.bounds, to: mapa)
        let archivo = "\(nombre)-\(Int(lados.0))-\(idioma.prefix(2))-\(grande ? "grande" : "normal")-\(oscuro ? "oscuro" : "claro").png"
        try #require(mapa.representation(using: .png, properties: [:])).write(to: carpeta.appendingPathComponent(archivo))
    }

    @Test("Imagen recién creada, a 1.100, 1.440 y 1.920", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func imagen(idioma: String) async throws {
        for lados in [(1100, 760), (1440, 900), (1920, 1080)] as [(CGFloat, CGFloat)] {
            for grande in [false, true] {
                for oscuro in [false, true] {
                    try await foto("imagen", .imagen, lados, idioma: idioma, grande: grande, oscuro: oscuro)
                }
            }
        }
    }

    @Test("Cada modalidad con su resultado en todos los tamaños, con letra grande y en chino, y después de descartarlo",
          .enabled(if: Self.ruta != nil), arguments: EscenaAcabado.conSalida)
    func resultado(modalidad: ModalidadEstudio) async throws {
        for lados in [(900, 640), (1100, 760), (1440, 900), (1920, 1080)] as [(CGFloat, CGFloat)] {
            try await foto("resultado-\(modalidad.rawValue)", modalidad, lados, grande: true)
            try await foto("resultado-\(modalidad.rawValue)", modalidad, lados, idioma: "zh-Hans", grande: true, oscuro: true)
        }
        try await foto("descartada-\(modalidad.rawValue)", modalidad, (1100, 760)) { almacenes in
            almacenes.estudio.trabajo?.descartada = true
            almacenes.estudio.trabajo?.salidas = []
            almacenes.estudio.musicaFixtureRuta = nil
            almacenes.voz.trabajo?.descartada = true
            almacenes.voz.trabajo?.salidas = []
            almacenes.tresD.trabajo?.descartada = true
            almacenes.tresD.trabajo?.salidas = []
        }
    }

    @Test("Las demás modalidades al terminar, y antes de empezar", .enabled(if: Self.ruta != nil), arguments: ModalidadEstudio.allCases)
    func modalidades(modalidad: ModalidadEstudio) async throws {
        try await foto("fin-\(modalidad.rawValue)", modalidad, (1440, 900), oscuro: modalidad == .sfx || modalidad == .voz)
        try await foto("fin-\(modalidad.rawValue)", modalidad, (900, 640), grande: true)
        try await foto("inicio-\(modalidad.rawValue)", modalidad, (1100, 760), idioma: "en", terminada: false)
    }
}
