//
//  ContrasteAspectoTests — todo lo que se lee llega a AA en cada estilo que se puede montar
//
//  Letra, títulos, iconos, densidad y dibujo no cambian ningún color, así que las combinaciones que afectan al
//  contraste son tema × apariencia × cantidad de cristal. Se recorren todas, con el escritorio en los colores
//  que más pueden estorbar. Los fondos se componen aquí por su cuenta, con lo que el material de macOS 27 deja
//  pasar medido en pantalla: si `CristalTema` se equivoca, esta prueba no se equivoca con él.
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Contraste de cada estilo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ContrasteAspectoTests {
    typealias Tokens = ContrasteTokensTests
    typealias RGB = SIMD3<Double>

    /// `fullScreenUI` con el escritorio en blanco, negro y rojo, leído de la pantalla.
    static func material(oscuro: Bool) -> [(String, RGB)] {
        oscuro ? [("blanco", RGB(0.62, 0.62, 0.63)), ("negro", RGB(0.13, 0.13, 0.14)), ("rojo", RGB(0.63, 0.17, 0.13)),
                  ("verde", RGB(0.13, 0.63, 0.13)), ("azul", RGB(0.13, 0.13, 0.63))]
               : [("blanco", RGB(0.93, 0.94, 0.94)), ("negro", RGB(0.43, 0.43, 0.44)), ("rojo", RGB(0.94, 0.56, 0.52)),
                  ("verde", RGB(0.52, 0.94, 0.52)), ("azul", RGB(0.52, 0.52, 0.94))]
    }

    static func rgb(_ c: ColorTema) -> RGB { RGB(c.rojo, c.verde, c.azul) }

    struct Fallo: CustomStringConvertible {
        let description: String
    }

    static func fallos(_ tema: BaseEstilo, oscuro: Bool, cristal cantidad: Double) -> [Fallo] {
        let ficha = tema.ficha
        let cristal = CristalTema(ficha.paletas[oscuro: oscuro], oscuro: oscuro, cantidad: cantidad)
        let p = cristal.paleta
        func sobre(_ c: ColorTema, _ alfa: Double, _ bajo: RGB) -> RGB { rgb(c) * alfa + bajo * (1 - alfa) }
        var fondos: [(String, RGB)] = []
        let detras = cantidad > 0 ? material(oscuro: oscuro) : [("nada", RGB(repeating: 0))]
        for (escritorio, color) in detras {
            for (nombre, base) in [("fondo", p.fondo), ("tono", p.tono)] {
                let ventana = sobre(base, cristal.velo, color)
                fondos.append(("\(nombre) con \(escritorio) detrás", ventana))
                // Dentro de una caja, lo que se transparenta es la ventana con la sombra de la propia caja encima.
                let sombra = ficha.panel.sombra(oscuro: oscuro)?.opacidad ?? 0
                for (capa, bajo) in [("", ventana), (" en sombra", ventana * (1 - sombra))] {
                    fondos.append(("superficie sobre \(nombre)\(capa), \(escritorio)", sobre(p.superficie, cristal.superficie, bajo)))
                    fondos.append(("relleno sobre \(nombre)\(capa), \(escritorio)", sobre(p.relleno, cristal.superficie, bajo)))
                }
            }
        }
        fondos.append(("hover", rgb(p.hover)))
        var fallos: [Fallo] = []
        func exigir(_ que: String, _ c: RGB, _ fondo: (String, RGB), _ minimo: Double) {
            let razon = Tokens.razon(c, fondo.1)
            if razon < minimo {
                fallos.append(Fallo(description: "\(tema.rawValue) \(oscuro ? "oscuro" : "claro") cristal \(cantidad): \(que) sobre \(fondo.0) = \(String(format: "%.2f", razon)) < \(minimo)"))
            }
        }
        let letras: [(String, ColorTema)] = [
            ("texto", p.texto), ("énfasis", p.enfasis), ("cuerpo", p.cuerpo), ("secundario", p.secundario),
            ("acento", p.acento), ("activo", p.activo), ("trabajando", p.trabajando), ("error", p.error),
            ("desconocido", p.desconocido),
        ]
        for fondo in fondos {
            for (nombre, color) in letras { exigir(nombre, rgb(color), fondo, 4.5) }
            for (nombre, color) in [("icono", p.icono), ("borde de control", p.bordeControl)] {
                exigir(nombre, rgb(color), fondo, 3)
            }
            // Un control de relleno, pulsado, es el texto diluido sobre lo que haya debajo.
            exigir("texto de un control pulsado", rgb(p.texto),
                   ("su relleno en \(fondo.0)", sobre(p.texto, CristalTema.tintePulsado, fondo.1)), 4.5)
            if ficha.seleccion == .tinte {
                exigir("texto elegido", rgb(p.texto), ("tinte en \(fondo.0)", sobre(p.acento, CristalTema.tinteElegido, fondo.1)), 4.5)
            }
        }
        // Insignias diluidas: solo sobre superficies y filas.
        if CaraControl.sinBorde(ficha.panel) {
            for (nombre, color) in letras.suffix(4) {
                let caja = sobre(color, 0.12, rgb(p.superficie))
                exigir("insignia \(nombre)", rgb(color), ("su propio color al 12 %", caja), 4.5)
            }
        }
        let velo = EstiloBotonBrida.veloPulsado
        for (nombre, relleno, texto) in [("primario", p.acento, p.sobreAcento), ("destructivo", p.error, p.sobreError)] {
            exigir("botón \(nombre)", rgb(texto), ("su relleno", rgb(relleno)), 4.5)
            exigir("botón \(nombre) pulsado", rgb(texto), ("su relleno pulsado", rgb(relleno) * (1 - velo)), 4.5)
        }
        exigir("texto de un control pulsado", rgb(p.texto), ("pulsado", rgb(p.pulsado)), 4.5)
        // La marca de una fila elegida, con su texto. `LoElegidoTests` mide lo mismo sobre lo que se pinta.
        if ficha.seleccion == .bloque { exigir("texto elegido", rgb(p.sobreAcento), ("acento", rgb(p.acento)), 4.5) }
        if ficha.seleccion == .invertida { exigir("opción invertida", rgb(p.fondo), ("texto", rgb(p.texto)), 4.5) }
        if ficha.seleccion == .rotulador {
            exigir("texto con rotulador", rgb(p.texto), ("rotulador", rgb(ColorTema(oscuro ? 0x57583A : 0xFFE869))), 4.5)
        }
        if let barra = p.barra {
            for (nombre, fondo) in [("barra", barra.fondo), ("barra, encima", barra.hover)] {
                exigir("texto de la barra", rgb(barra.texto), (nombre, rgb(fondo)), 4.5)
                exigir("secundario de la barra", rgb(barra.secundario), (nombre, rgb(fondo)), 4.5)
            }
            exigir("elegida en la barra", rgb(barra.sobreSeleccion), ("selección", rgb(barra.seleccion)), 4.5)
        }
        return fallos
    }

    @Test("Textos, iconos y controles llegan a AA con cualquier cristal y cualquier escritorio detrás",
          arguments: BaseEstilo.allCases)
    func todasLasCombinaciones(tema: BaseEstilo) {
        var fallos: [Fallo] = []
        for oscuro in [false, true] {
            for paso in 0...10 {
                fallos += Self.fallos(tema, oscuro: oscuro, cristal: Double(paso) / 10)
            }
        }
        #expect(fallos.isEmpty, "\(fallos.count) fallos: \(fallos.prefix(12).map(\.description).joined(separator: "\n"))")
    }

    @Test("Ninguna divisoria desaparece, con cualquier cristal y cualquier escritorio detrás", arguments: BaseEstilo.allCases)
    func divisorias(tema: BaseEstilo) {
        for oscuro in [false, true] {
            for paso in 0...10 {
                let cristal = CristalTema(tema.ficha.paletas[oscuro: oscuro], oscuro: oscuro, cantidad: Double(paso) / 10)
                for (escritorio, color) in Self.material(oscuro: oscuro) {
                    let ventana = Self.rgb(cristal.paleta.fondo) * cristal.velo + color * (1 - cristal.velo)
                    let regla = cristal.regla(\.linea)
                    let pintada = Self.rgb(regla.color) * regla.opacidad + ventana * (1 - regla.opacidad)
                    let razon = Tokens.razon(pintada, ventana)
                    #expect(razon >= 1.15, "\(tema.rawValue) \(oscuro ? "oscuro" : "claro") \(paso)/10, \(escritorio): \(razon)")
                }
            }
        }
    }

    @Test("El cristal al máximo deja ver de verdad: el velo baja del 65 % en todos los estilos")
    func elCristalSeNota() {
        for tema in TemaBrida.allCases {
            for oscuro in [false, true] {
                let velo = CristalTema(tema.ficha.paletas[oscuro: oscuro], oscuro: oscuro, cantidad: 1).velo
                #expect(velo < 0.65, "\(tema.rawValue) \(oscuro ? "oscuro" : "claro"): \(velo)")
            }
            #expect(CristalTema(tema.ficha.paletas.claro, oscuro: false, cantidad: 0).velo == 1)
        }
    }

    @Test("Solo se ofrece volver a abrir Brida si lo que se ve no es lo que la persona pidió")
    func volverAAbrir() {
        func pendiente(_ siempre: Bool, reduce: Bool, opaca: Bool) -> Bool {
            TransparenciaPropia.pendiente(siempre: siempre, macOSReduce: reduce, reducida: opaca)
        }
        #expect(pendiente(true, reduce: true, opaca: true), "lo acaba de pedir y todavía se ve opaca")
        #expect(pendiente(false, reduce: true, opaca: false), "lo acaba de quitar y todavía se ve el cristal")
        #expect(!pendiente(true, reduce: true, opaca: false) && !pendiente(false, reduce: true, opaca: true))
        #expect(!pendiente(true, reduce: false, opaca: false), "macOS no reduce nada: no hay nada que abrir de nuevo")
    }

    @Test("Con «Reducir transparencia» de macOS no hay cristal, salvo que la persona lo pida para Brida")
    func respetaMacOS() {
        let activo = TemaActivo.compartido
        let previo = activo.aspecto
        defer {
            TransparenciaPropia.aplicar(siempre: false)
            activo.aspecto = previo
        }
        activo.aspecto = AspectoBrida(tema: .vidrio)
        TransparenciaPropia.aplicar(siempre: false)
        activo.resolver()
        #expect(activo.cristal == (TransparenciaPropia.reducida ? 0 : TemaBrida.vidrio.ficha.cristal))
        // La excepción vive en memoria: ni cambia lo que pide macOS ni se escribe en ningún sitio.
        let pedido = TransparenciaPropia.macOSReduce
        TransparenciaPropia.aplicar(siempre: true)
        #expect(UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["reduceTransparency"] as? Bool == false)
        #expect(TransparenciaPropia.macOSReduce == pedido)
        TransparenciaPropia.aplicar(siempre: false)
        #expect(UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["reduceTransparency"] == nil)
    }
}
