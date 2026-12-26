//
//  ReduccionMovimientoBrida.swift — el movimiento que pide una captura
//
//  La respuesta de verdad la da `MovimientoActivo`: el ajuste de la persona y lo que diga macOS. Una
//  captura puede fijarla para esa ejecución sin guardar nada ni tocar el Mac.
//

import GestorModelosCore

enum ReduccionMovimientoBrida {
    /// `--movimiento=completo|reducido`, o el antiguo `--reducir-movimiento=1`. `nil` si no se pidió.
    static func pedida(en argumentos: [String] = CommandLine.arguments) -> Bool? {
        if ArgumentosCaptura.valor("reducir-movimiento", en: argumentos) == "1" { return true }
        guard ArgumentosCaptura.esCaptura(en: argumentos) else { return nil }
        return switch ArgumentosCaptura.valor("movimiento", en: argumentos) {
        case "completo": false
        case "reducido": true
        default: nil
        }
    }

    static var forzadaPorCaptura: Bool { pedida() == true }
}
