//
//  PruebaActualizacionBrida.swift — la copia que usa `scripts/mac-limpio.sh` para actualizarse de verdad
//
//  Su Info.plist, sellado por la firma, dice de qué servidor de este mismo Mac bajan las versiones y
//  cuánto tiempo sin usarse cuenta como reposo. No hay variable ni argumento que lo active, y
//  `entrega.sh` no deja publicar una app que lo lleve.
//

import Foundation

nonisolated struct PruebaActualizacionBrida: Sendable, Equatable {
    static let claveInfo = "BridaPruebaActualizacion"

    let servidor: URL
    let reposo: TimeInterval
    let estreno: Duration

    init?(info: [String: Any]?) {
        guard let datos = info?[Self.claveInfo] as? [String: Any],
              let servidor = (datos["servidor"] as? String).flatMap(URL.init(string:)),
              servidor.scheme == "http", servidor.host == "127.0.0.1" else { return nil }
        self.servidor = servidor
        reposo = datos["reposo"] as? TimeInterval ?? OcupacionBrida.reposo
        estreno = (datos["estreno"] as? TimeInterval).map { .seconds($0) } ?? OcupacionBrida.estreno
    }

    /// macOS guarda las preferencias en la carpeta de la cuenta aunque el proceso tenga otra: las de esta copia van a un archivo
    /// de su propia carpeta, o dos pruebas a la vez compartirían la última consulta. La ruta no puede pasar por un enlace.
    var preferencias: UserDefaults {
        let raiz = RegistroActualizacionBrida.raizDelMac()
        let carpeta = bitacora.intentar("resolver la carpeta de la prueba") {
            try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
            return try raiz.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath
        } ?? nil
        return carpeta.map { DefaultsDePrueba.fijo($0 + "/preferencias") } ?? PreferenciasEnMemoria()
    }

    static let actual = PruebaActualizacionBrida(info: Bundle.main.infoDictionary)
}
