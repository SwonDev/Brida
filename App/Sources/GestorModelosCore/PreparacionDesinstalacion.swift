//
//  PreparacionDesinstalacion.swift — si la persona dejó esta copia de Brida lista para tirarla a la Papelera
//
//  Lo apunta el backend al retirar las tareas (`agentes_brida._marca_retiradas`) y lo borra al volver a activarlas.
//  Solo vale para la copia que se iba a borrar: quien la instala de nuevo la quiere entera.
//

import Foundation

public enum PreparacionDesinstalacion {
    private struct Marca: Decodable {
        /// Disco e inodo de la app, o `nil` si solo se apagaron las tareas.
        let desinstalada: [UInt64]?
    }

    public static func marca(en hogar: URL) -> URL {
        hogar.appending(path: ".config/modelos-locales/agentes-retirados.json")
    }

    public static func vigente(
        app: URL, hogar: URL = URL(fileURLWithPath: CuentaSistema.actual.carpetaPersonal, isDirectory: true)
    ) -> Bool {
        guard let datos = try? Data(contentsOf: marca(en: hogar)),
              let copia = try? JSONDecoder().decode(Marca.self, from: datos).desinstalada, copia.count == 2,
              let instalada = IdentidadArchivo(app) else { return false }
        return instalada == IdentidadArchivo(disco: copia[0], inodo: copia[1])
    }
}
