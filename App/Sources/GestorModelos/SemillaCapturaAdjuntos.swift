#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaAdjuntos.swift — estados del selector para capturas.
//
//  Solo evidencia: la app normal no lo lee. El script crea archivos reales en
//  BRIDA_TMP y los pasa por `--adjuntos-ficheros=`; así la captura enseña la
//  validación de verdad, no una lista inventada.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaAdjuntos {
    static func estadoInicial() -> EstadoAdjuntosAsistente {
        var estado = EstadoAdjuntosAsistente()
        let modo = ArgumentosCaptura.valor("captura-adjuntos")?.lowercased() ?? ""
        if modo == "cancelado" { estado.cancelar() }
        else if modo == "lleno" || modo == "error" {
            estado.agregar(archivos: (ArgumentosCaptura.valor("adjuntos-ficheros") ?? "")
                .split(separator: ",").map { URL(fileURLWithPath: String($0)) })
        }
        return estado
    }
}
#endif
