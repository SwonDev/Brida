//
//  SemillaMarcadoresX.swift — estados sintéticos para las capturas de los marcadores
//
//  Solo en capturas: se compila con -Xswiftc -DBRIDA_CAPTURAS, así que la app normal
//  (swift build sin el flag) no incluye este código ni los datos de demostración.
//  `--semilla-x=<escenario>` elige el estado y `--semilla-ruta=<ruta>` apunta al JSON
//  sintético que el script de capturas copia bajo BRIDA_TMP; los elementos se leen por
//  ruta, no como recurso del bundle de producción. La prueba `semillaDemoDecodifica`
//  decodifica el mismo JSON como fixture del target de pruebas, sin el flag.
//

import Foundation
import GestorModelosCore

#if BRIDA_CAPTURAS && !BRIDA_SIN_CAPTURAS
enum SemillaMarcadoresX {
    enum Escenario: String, CaseIterable, Sendable {
        case demo
        case vacio
        case carga
        case error
    }

    /// El escenario que piden los argumentos de lanzamiento; solo en capturas.
    static func escenario(en argumentos: [String] = CommandLine.arguments) -> Escenario? {
        guard let bruto = ArgumentosCaptura.semillaMarcadoresX(en: argumentos) else { return nil }
        return Escenario(rawValue: bruto)
    }

    /// Elementos del escenario `demo`: se leen del JSON que `--semilla-ruta` apunta (bajo
    /// BRIDA_TMP, lo coloca el script de capturas). La prueba `semillarCapturaFijaFases` pasa
    /// su propio fixture por el parámetro `ruta`, así no depende del entorno; sin esa ruta,
    /// la captura lee `--semilla-ruta` o `BRIDA_SEMILLA_RUTA`. Todo sintético: ninguna cuenta,
    /// sesión ni llavero real. La prueba `semillaDemoDecodifica` decodifica el mismo JSON.
    static func elementosDemo(ruta: String? = nil) -> [ElementoX] {
        let destino = ruta ?? ArgumentosCaptura.semillaRuta(en: CommandLine.arguments)
            ?? ProcessInfo.processInfo.environment["BRIDA_SEMILLA_RUTA"]
        guard let destino, !destino.isEmpty,
              FileManager.default.fileExists(atPath: destino) else { return [] }
        let url = URL(fileURLWithPath: destino)
        let decodificador = JSONDecoder()
        decodificador.dateDecodingStrategy = .secondsSince1970
        // Si el JSON dejara de decodificar, la captura quedaría en vacío: la prueba
        // `semillaDemoDecodifica` fija los cinco elementos y sus marcadores válidos, así
        // que esa regresión no puede pasar desapercibida. Dato solo de capturas.
        guard let elementos = try? decodificador.decode([ElementoX].self, from: Data(contentsOf: url)) else {
            return []
        }
        return elementos
    }
}
#endif