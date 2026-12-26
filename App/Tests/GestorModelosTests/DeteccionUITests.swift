//
//  DeteccionUITests.swift — batería de UI
//
//  Las dos mitades que faltaban: texto truncado sin tooltip y recorte por una
//  vista de ancho fijo inyectada. Todo se comprueba en capas puras o con un
//  ImageRenderer en memoria; ninguna prueba lanza la app ni captura pantalla.
//

import Foundation
import Testing
@testable import GestorModelosCore
import SwiftUI

@Suite("Texto truncado sin tooltip", .estadoCompartidoEnSerie)
struct TruncadoTests {
    @Test("La elipsis sin ayuda accesible se informa")
    func elipsisSinTooltip() {
        let observado = DeteccionUI.TextoObservado(
            rol: "AXStaticTextRole", texto: "Búsqueda semánti…", ayuda: "", ancho: 180)
        let hallazgo = DeteccionUI.textoTruncadoSinTooltip(observado)
        #expect(hallazgo?.motivo == .elipsis)
        #expect(hallazgo?.texto == "Búsqueda semánti…")
    }

    @Test("La misma elipsis con tooltip no es un defecto")
    func elipsisConTooltip() {
        let observado = DeteccionUI.TextoObservado(
            rol: "AXStaticTextRole", texto: "Búsqueda semántica en modelos…",
            ayuda: "Búsqueda semántica en modelos locales", ancho: 180)
        #expect(DeteccionUI.textoTruncadoSinTooltip(observado) == nil)
    }

    @Test("El desbordamiento estimado se detecta y un texto corto no")
    func desbordamiento() {
        let largo = DeteccionUI.TextoObservado(
            rol: "AXHeadingRole",
            texto: "Aleksandra Wiśniewska-Kowalczyk-Northwind-Industries-Holdings",
            ayuda: "   ", ancho: 120)
        let corto = DeteccionUI.TextoObservado(
            rol: "AXHeadingRole", texto: "Modelos", ayuda: "", ancho: 60)
        #expect(DeteccionUI.textoTruncadoSinTooltip(largo)?.motivo == .desbordamiento)
        #expect(DeteccionUI.textoTruncadoSinTooltip(corto) == nil)
    }

    @Test("Sin rol no se puede atribuir el hallazgo")
    func sinRol() {
        let observado = DeteccionUI.TextoObservado(
            rol: "", texto: "Texto…", ayuda: "", ancho: 100)
        #expect(DeteccionUI.textoTruncadoSinTooltip(observado) == nil)
    }

    @Test("La elipsis intermedia es notación de la copia, no un recorte")
    func elipsisIntermedia() {
        let atajo = DeteccionUI.TextoObservado(
            rol: "AXStaticTextRole", texto: "⌘1 … ⌘9, Cambia de sección", ayuda: "", ancho: 265)
        #expect(DeteccionUI.textoTruncadoSinTooltip(atajo) == nil)
        #expect(DeteccionUI.elipsisFinal("⌘1 … ⌘9, Cambia de sección") == false)
        #expect(DeteccionUI.elipsisFinal("Búsqueda semántica…"))
    }
}

@Suite("Controles sin nombre accesible", .estadoCompartidoEnSerie)
struct SinNombreTests {
    @Test("Un botón visible sin nombre ni ayuda es un fallo real")
    func botonSinNombre() {
        let control = DeteccionUI.ControlObservado(
            rol: "AXButton", ancho: 24, alto: 24)
        #expect(DeteccionUI.controlSinNombreReal(control))
    }

    @Test("Los semáforos y las flechas de la barra de desplazamiento no lo son")
    func cromoDelSistema() {
        for subrol in ["AXCloseButton", "AXMinimizeButton", "AXFullScreenButton",
                       "AXIncrementArrow", "AXDecrementArrow",
                       "AXIncrementPage", "AXDecrementPage"] {
            let control = DeteccionUI.ControlObservado(
                rol: "AXButton", subrol: subrol, ancho: 16, alto: 16)
            #expect(DeteccionUI.controlSinNombreReal(control) == false, "\(subrol)")
        }
    }

    @Test("Un campo de búsqueda con marcador ya se anuncia con él")
    func campoConMarcador() {
        let control = DeteccionUI.ControlObservado(
            rol: "AXTextField", marcador: "Filtrar", ancho: 380, alto: 17)
        #expect(DeteccionUI.controlSinNombreReal(control) == false)
    }

    @Test("Un control sin tamaño o con ayuda accesible no es un fallo")
    func sinTamanoOConAyuda() {
        let cero = DeteccionUI.ControlObservado(rol: "AXButton", ancho: 0, alto: 0)
        let conAyuda = DeteccionUI.ControlObservado(
            rol: "AXButton", ayuda: "Abrir la sección Cuentas", ancho: 24, alto: 24)
        #expect(DeteccionUI.controlSinNombreReal(cero) == false)
        #expect(DeteccionUI.controlSinNombreReal(conAyuda) == false)
    }

    @Test("Un control con nombre no se informa")
    func conNombre() {
        let control = DeteccionUI.ControlObservado(
            rol: "AXButton", descripcion: "Actualizar Inventario", ancho: 24, alto: 24)
        #expect(DeteccionUI.controlSinNombreReal(control) == false)
    }
}

private struct VistaAnchoFijo: View {
    let anchoRectangulo: CGFloat

    var body: some View {
        Color.white
            .overlay(alignment: .topLeading) {
                Rectangle()
                    .fill(Color(red: 0.70, green: 0.15, blue: 0.12))
                    .frame(width: anchoRectangulo, height: 40)
            }
            .frame(width: 900, height: 600)
    }
}

private func pixeles(_ vista: VistaAnchoFijo) throws -> [UInt8] {
    let renderer = ImageRenderer(content: vista)
    renderer.scale = 1
    guard let imagen = renderer.cgImage else {
        throw NSError(domain: "H27", code: 1, userInfo: [NSLocalizedDescriptionKey: "ImageRenderer sin imagen"])
    }
    let ancho = imagen.width, alto = imagen.height
    var datos = [UInt8](repeating: 0, count: ancho * alto * 4)
    guard let contexto = CGContext(data: &datos, width: ancho, height: alto,
                                   bitsPerComponent: 8, bytesPerRow: ancho * 4,
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw NSError(domain: "H27", code: 2, userInfo: [NSLocalizedDescriptionKey: "CGContext nulo"])
    }
    contexto.draw(imagen, in: CGRect(x: 0, y: 0, width: ancho, height: alto))
    return datos
}

@Suite("Comparador de píxeles y recorte inyectado", .estadoCompartidoEnSerie)
struct RecorteTests {
    @Test("Una vista de ancho fijo inyectada rompe la comparación con la referencia")
    @MainActor
    func recorteInyectado() throws {
        let base = try pixeles(VistaAnchoFijo(anchoRectangulo: 320))
        let inyectada = try pixeles(VistaAnchoFijo(anchoRectangulo: 3000))
        let resultado = Pixeles.comparar(base, inyectada, ancho: 900, alto: 600, umbral: 6)
        #expect(resultado.mismoTamano)
        #expect(!resultado.coincide)
        #expect(resultado.distintos > 0)
        #expect(resultado.fraccion > 0.001)
    }

    @Test("El mapa de diferencias usa el color error de DESIGN.md")
    @MainActor
    func mapa() throws {
        let base = try pixeles(VistaAnchoFijo(anchoRectangulo: 320))
        let inyectada = try pixeles(VistaAnchoFijo(anchoRectangulo: 3000))
        let mapa = Pixeles.mapaDiferencias(base, inyectada, ancho: 900, alto: 600, umbral: 6)
        #expect(mapa.count == base.count)
        #expect(mapa.contains { $0 == 0xB3 })
    }

    @Test("Un cambio de tamaño se declara diferente aunque los píxeles coincidan")
    func tamanoDiferente() {
        let pequena = Pixeles.imagenSolida(ancho: 2400, alto: 1600, rgb: (250, 250, 250))
        let grande = Pixeles.imagenSolida(ancho: 2880, alto: 1800, rgb: (250, 250, 250))
        let resultado = Pixeles.comparar(pequena, grande, ancho: 2880, alto: 1800, umbral: 6)
        #expect(!resultado.mismoTamano)
        #expect(!resultado.coincide)
    }

    @Test("Dos capturas iguales coinciden y una franja inyectada se detecta sin ImageRenderer")
    func inyeccionSintetica() {
        var base = Pixeles.imagenSolida(ancho: 900, alto: 600, rgb: (251, 251, 251))
        let referencia = base
        #expect(Pixeles.comparar(referencia, base, ancho: 900, alto: 600, umbral: 6).coincide)
        Pixeles.inyectarVista(anchoFijo: 3000, en: &base, anchoVentana: 900, alto: 600,
                                 altoFranja: 40, rgb: (179, 38, 30))
        let resultado = Pixeles.comparar(referencia, base, ancho: 900, alto: 600, umbral: 6)
        #expect(resultado.distintos >= 900 * 40)
        #expect(!resultado.coincide)
    }
}
