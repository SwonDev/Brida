//
//  CongelarCaptura.swift — instantánea común para claro y oscuro
//
//  Todas las capturas de un mismo lote reciben `--congelar=1`: la procedencia
//  se calcula contra una hora fija, no contra el reloj del Mac. Así una
//  captura clara y su hermana oscura muestran exactamente los mismos datos.
//

import GestorModelosCore

enum CongelarCaptura {
    static var activo: Bool { ArgumentosCaptura.congelar() }

    static func resumen(_ marca: MarcaFrescura?) -> String? {
        guard let marca else { return nil }
        return activo ? marca.resumen(ahora: ArgumentosCaptura.fechaCongelada) : marca.resumen()
    }
}
