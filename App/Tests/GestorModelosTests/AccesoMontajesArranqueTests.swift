//
//  AccesoMontajesArranqueTests.swift — el arranque no pide permisos de red
//
//  Con configuración vacía y la política de producción (`diferido`), el arranque no
//  sondea ningún host: cero conexiones fuera de `127.0.0.1` y cero montajes de red
//  tocados. Solo se sondea un destino cuando el usuario lo autoriza al usarlo.
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Arranque sin permisos de red", .estadoDePruebaPropio)
struct AccesoMontajesArranqueTests {
    /// Sonda falsa que registra cada intento y no conecta.
    final class SondaRegistrada: @unchecked Sendable {
        nonisolated(unsafe) private(set) var intentos: [String] = []
        private let candado = NSLock()

        nonisolated func registrar(_ host: String, _ puerto: UInt16) {
            candado.lock(); intentos.append("\(host):\(puerto)"); candado.unlock()
        }

        nonisolated var total: Int {
            candado.lock(); defer { candado.unlock() }
            return intentos.count
        }

        nonisolated var fueraDeLoopback: [String] {
            candado.lock(); defer { candado.unlock() }
            return intentos.filter { !$0.hasPrefix("127.0.0.1") }
        }
    }

    @Test("con configuración vacía el arranque no sondea ningún host")
    func arranqueSinConfiguracionNoSondea() async {
        let registradora = SondaRegistrada()
        let montajes = AccesoMontajes(
            fuente: FuenteFalsa(lista: [
                EntradaMontaje(tipo: "smbfs", puntoMontaje: "/Volumes/Red", origen: "//10.0.0.2/Datos"),
            ]),
            sonda: { host, puerto, _ in registradora.registrar(host, puerto); return false },
            politica: .diferido
        )
        await montajes.precalentar()
        #expect(registradora.total == 0)
        #expect(registradora.fueraDeLoopback.isEmpty)
        #expect(montajes.estado(EntradaMontaje(tipo: "smbfs", puntoMontaje: "/Volumes/Red",
                                               origen: "//10.0.0.2/Datos")) == .sinComprobar)
    }

    @Test("al usar un destino se sondea solo ese host")
    func usarDestinoSondeaSoloEseHost() async {
        let registradora = SondaRegistrada()
        let montajes = AccesoMontajes(
            fuente: FuenteFalsa(lista: [
                EntradaMontaje(tipo: "smbfs", puntoMontaje: "/Volumes/Red", origen: "//10.0.0.2/Datos"),
            ]),
            sonda: { host, puerto, _ in registradora.registrar(host, puerto); return false },
            politica: .diferido
        )
        montajes.autorizar(ruta: "/Volumes/Red")
        await montajes.precalentar()
        #expect(registradora.intentos == ["10.0.0.2:445"])
        #expect(registradora.fueraDeLoopback == ["10.0.0.2:445"])
    }

    @Test("en copia de pruebas sin opt-in no se sondea nada")
    func copiaPruebasSinOptInNoSondea() async {
        let registradora = SondaRegistrada()
        let montajes = AccesoMontajes(
            fuente: FuenteFalsa(lista: [
                EntradaMontaje(tipo: "smbfs", puntoMontaje: "/Volumes/Red", origen: "//10.0.0.2/Datos"),
            ]),
            sonda: { host, puerto, _ in registradora.registrar(host, puerto); return false },
            politica: .bloqueado
        )
        montajes.autorizar(ruta: "/Volumes/Red")
        await montajes.precalentar()
        #expect(registradora.total == 0)
    }
}

/// Fuente falsa de montajes: la tabla que inyecta la prueba.
private struct FuenteFalsa: FuenteMontajes {
    let lista: [EntradaMontaje]
    func entradas() -> [EntradaMontaje] { lista }
}