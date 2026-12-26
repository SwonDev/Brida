//
//  AspectoMotor+Brida.swift — el terminal, con el estilo que haya elegido la persona
//
//  Los seis colores de un terminal son los seis acentos de Brida, siempre los mismos: rojo Coral, verde Bosque, ámbar Ámbar,
//  azul Grafito, morado Violeta y cian Turquesa. Si alguno no se lee sobre las superficies de un estilo, se acerca lo justo a su texto.
//

import AppKit
import GestorModelosCore
import MotorTerminal
import SwiftUI

extension AspectoMotor {
    private static let seis: [AcentoBrida] = [.coral, .bosque, .ambar, .grafito, .violeta, .turquesa]

    @MainActor
    static func brida(_ apariencia: NSAppearance) -> AspectoMotor {
        let oscuro = apariencia.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // El motor no es de cristal: dibuja sobre la superficie opaca, y ahí se resuelve lo que en la app es translúcido.
        let superficie = Tono(NSColor(Estilo.superficieOpaca), con: apariencia)
        func tono(_ color: Color) -> Tono { Tono(NSColor(color), con: apariencia, sobre: superficie) }
        let fondos = [tono(Estilo.fondo), superficie, Tono(NSColor(Estilo.relleno), con: apariencia), tono(Estilo.rellenoHover)]
        let (luz, sombra) = (ColorTema(0xFFFFFF), ColorTema(0x000000))
        func legible(_ color: ColorTema, sobre detras: [Tono], haciaLuz: Bool) -> Tono {
            Tono(color.legible(sobre: detras.map { ColorTema($0.valor) }, minimo: contrasteMinimo, hacia: haciaLuz ? luz : sombra).hex)
        }
        func letra(_ color: Color) -> Tono { legible(ColorTema(tono(color).valor), sobre: fondos, haciaLuz: oscuro) }
        let paleta = seis.map { legible(BaseEstilo(.brida, acento: $0).ficha.paletas[oscuro: oscuro].acento, sobre: fondos, haciaLuz: oscuro) }
        let (texto, cuerpo, secundario, acento) = (letra(Estilo.texto), letra(Estilo.textoCuerpo), letra(Estilo.textoSecundario), letra(Estilo.acento))
        let ficha = Estilo.ficha
        return AspectoMotor(
            oscuro: oscuro, reducirMovimiento: MovimientoActivo.compartido.reducir,
            colores: Colores(
                fondo: fondos[0], superficie: superficie, relleno: fondos[2], rellenoHover: fondos[3], linea: tono(Estilo.linea),
                lineaFuerte: tono(Estilo.lineaFuerte), bordeControl: tono(Estilo.bordeControl), texto: texto, textoCuerpo: cuerpo,
                textoSecundario: secundario, acento: acento,
                sobreAcento: legible(ColorTema(tono(Estilo.textoSobreAcento).valor), sobre: [acento], haciaLuz: !oscuro),
                estadoActivo: letra(Estilo.estadoActivo), estadoTrabajando: letra(Estilo.estadoTrabajando), estadoError: letra(Estilo.estadoError),
                seleccion: seleccion(tono(Estilo.lineaFuerte), sobre: superficie, texto: texto)),
            ansi: [oscuro ? fondos[3] : texto] + paleta + [cuerpo, secundario] + paleta + [texto],
            radioControl: [.escalon, .cenefa].contains(ficha.panel) ? 0 : ficha.forma.radioControl, radioPanel: radioDePanel,
            letras: Letras(mono: archivo(Estilo.letraDeCodigo), lectura: archivo(ficha.letra.lectura), rotulo: archivo(ficha.letra.rotulo(.media)),
                           negrita: ficha.letra.negrita.map(archivo)))
    }

    /// El motor solo sabe redondear: una esquina en escalera, hacia dentro o doblada se parece más a una recta.
    @MainActor
    static var radioDePanel: Double { [.escalon, .cenefa, .pliegue].contains(Estilo.ficha.panel) ? 0 : Estilo.ficha.forma.radioPanel }

    /// Lo que contrasta un texto con su fondo, con margen para el redondeo a 8 bits.
    private static let contrasteMinimo = 4.6

    /// Lo seleccionado, diluido si hace falta para que se lea el texto encima.
    private static func seleccion(_ color: Tono, sobre superficie: Tono, texto: Tono) -> Tono {
        Tono(ColorTema(color.valor).apartado(hacia: ColorTema(superficie.valor), letras: [ColorTema(texto.valor)], trazos: []).hex)
    }

    /// De dónde ha cargado macOS una letra de Brida: el motor la lee por su cuenta.
    @MainActor
    private static func archivo(_ letra: String) -> URL {
        CTFontCopyAttribute(Estilo.letras.fuente(letra, puntos: 13), kCTFontURLAttribute) as? URL ?? URL(filePath: "/System/Library/Fonts/Menlo.ttc")
    }
}

private extension LetraBrida {
    /// La compañera gruesa de la letra de lectura. Inter viaja con un solo grosor.
    var negrita: String? {
        switch self {
        case .brida: nil
        case .cuaderno: LetraBrida.atkinson.rotulo(.fuerte)
        default: rotulo(.fuerte)
        }
    }
}
