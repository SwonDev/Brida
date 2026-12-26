//
//  PresupuestoCacheMiniaturas.swift — tope configurable de la caché de miniaturas
//
//  El tope se guarda en `cache/brida-presupuesto.json`, junto a la carpeta de
//  miniaturas y nunca dentro de ella: así no se indexa ni se purga como si fuera
//  una miniatura. Sin archivo o con un valor fuera de rango, vale el de omisión.
//

import Foundation

public enum PresupuestoCacheMiniaturas {
    /// Nombre del fichero del tope, dentro de la carpeta `cache/`.
    private static let nombreArchivo = "brida-presupuesto.json"
    private static let mega = 1_000_000
    /// Topes que ofrece el panel de Ajustes, de menor a mayor. Redondos como se leen: macOS cuenta en decimal.
    public static let opciones = [125, 250, 500, 1000, 2000, 4000, 8000].map { $0 * mega }
    public static let minimo = opciones[0]
    /// Hasta donde llegaban los topes guardados por versiones anteriores (8 GiB).
    public static let maximo = 8 * 1024 * 1024 * 1024
    public static let porOmision = 500 * mega

    public enum ErrorPresupuesto: Error, Equatable {
        case fueraDeRango
        case rutaNoSegura
    }

    public static func archivo(paraMiniaturas directorio: URL) -> URL {
        directorio.deletingLastPathComponent()
            .appendingPathComponent("brida-presupuesto.json", isDirectory: false)
    }

    public static func rangoValido(_ bytes: Int) -> Bool {
        (minimo...maximo).contains(bytes)
    }

    /// Tope guardado, o el de omisión si no hay archivo o su valor no es válido.
    public static func leer(paraMiniaturas directorio: URL) -> Int {
        guard let carpeta = CarpetaAnclada.abrir(directorio.deletingLastPathComponent()),
              let datos = carpeta.leer(nombreArchivo),
              let objeto = try? JSONDecoder().decode([String: Int].self, from: datos),
              let bytes = objeto["tope_bytes"],
              rangoValido(bytes) else { return porOmision }
        // Antes se guardaban en binario (536,9 MB): se queda en el redondo de al lado.
        return opciones.min { abs($0 - bytes) < abs($1 - bytes) } ?? bytes
    }

    /// Guarda el tope en la carpeta `cache/` anclada: se crea por componente desde `/` y el JSON se
    /// escribe con `openat`, sin rutas completas.
    public static func guardar(_ bytes: Int, paraMiniaturas directorio: URL) throws {
        guard rangoValido(bytes) else { throw ErrorPresupuesto.fueraDeRango }
        guard let carpeta = CarpetaAnclada.abrir(directorio.deletingLastPathComponent(), crear: true) else {
            throw ErrorPresupuesto.rutaNoSegura
        }
        let datos = try JSONEncoder().encode(["tope_bytes": bytes])
        guard carpeta.escribir(datos, como: nombreArchivo) else { throw ErrorPresupuesto.rutaNoSegura }
    }
}
