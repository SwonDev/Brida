//
//  EscalaCalor.swift — de cuántas peticiones a qué intensidad
//
//  El uso va a rachas: una hora con sesenta mil peticiones deja en nada a otra con seiscientas si la escala es lineal.
//  Aquí cada paso vale varias veces el anterior y sus cortes son números redondos, así que la leyenda dice cuánto es
//  cada tono. El cero no es el tono más claro: no tiene ninguno.
//

import Foundation
import GestorModelosCore

struct EscalaCalor: Equatable, Sendable {
    static let pasos = 4

    /// Lo máximo que entra en cada paso, sin contar el último, que llega hasta el pico.
    let cortes: [Int]
    let maximo: Int

    init(maximo: Int) {
        self.maximo = max(0, maximo)
        var cortes: [Int] = []
        for paso in 1..<Self.pasos {
            let corte = Self.redondo(pow(Double(max(1, maximo)), Double(paso) / Double(Self.pasos)))
            if corte > (cortes.last ?? 0), corte < maximo { cortes.append(corte) }
        }
        self.cortes = cortes
    }

    var niveles: Int { maximo > 0 ? cortes.count + 1 : 0 }

    /// 0 si no hubo nada; de 1 a `niveles`, de menos a más.
    func nivel(_ peticiones: Int) -> Int {
        guard peticiones > 0 else { return 0 }
        return (cortes.firstIndex { peticiones <= $0 } ?? cortes.count) + 1
    }

    /// Cuánto acento lleva un nivel. El primero ya se separa bien de la caja.
    func intensidad(_ nivel: Int) -> Double {
        guard nivel > 0 else { return 0 }
        guard niveles > 1 else { return 1 }
        return 1 - 0.7 * Double(niveles - nivel) / Double(niveles - 1)
    }

    /// «1–20», «21–200»… y el último hasta el pico.
    func rotulo(_ nivel: Int) -> String {
        let desde = nivel <= 1 ? 1 : cortes[nivel - 2] + 1
        let hasta = nivel <= cortes.count ? cortes[nivel - 1] : maximo
        return desde == hasta ? FormatoNumeros.entero(desde) : "\(FormatoNumeros.entero(desde))–\(FormatoNumeros.entero(hasta))"
    }

    /// El 1, 2 o 5 seguido de ceros que queda más cerca, contando en veces y no en unidades.
    private static func redondo(_ valor: Double) -> Int {
        guard valor > 1 else { return 1 }
        let potencia = pow(10, floor(log10(valor)))
        let candidatos = [1, 2, 5, 10].map { $0 * potencia }
        let cercano = candidatos.min { abs(log($0 / valor)) < abs(log($1 / valor)) } ?? valor
        return Int(cercano.rounded())
    }
}
