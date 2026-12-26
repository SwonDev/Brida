import Foundation

/// Volcado de solo lectura de las respuestas del backend que componen el Inventario.
/// `--volcar-inventario=<ruta>` lo escribe en un fichero JSON dentro del temporal del
/// sistema. No vuelve a pedir nada al backend ni toca el almacén de Brida. Sirve de
/// fixture: `fuentes` reconstruye las entradas de `InventarioModelos.construir`.
public struct VolcadoInventario: Codable, Sendable {
    public let estado: RespuestaEstadoApp
    public let motores: [MotorCatalogo]
    public let capacidad: RespuestaCapacidad?
    public let multimedia: RespuestaMedidaMultimedia?
    public let medidas: RespuestaMedidas?
    public let pruebas: [MedicionPrueba]
    public let lectura: LecturaMedidas
    /// Ausente en los volcados anteriores a la ejecución de modelos sin motor propio.
    public let ejecutables: [ModeloEjecutable]?

    public init(_ fuentes: FuentesInventario) {
        estado = fuentes.estado
        motores = fuentes.motores
        capacidad = fuentes.capacidad
        multimedia = fuentes.multimedia
        medidas = fuentes.medidas
        pruebas = fuentes.pruebas
        lectura = fuentes.lectura
        ejecutables = fuentes.ejecutables
    }

    /// Fuentes equivalentes, listas para `InventarioModelos.construir`.
    public var fuentes: FuentesInventario {
        FuentesInventario(
            estado: estado, motores: motores, capacidad: capacidad,
            multimedia: multimedia, medidas: medidas, pruebas: pruebas, lectura: lectura,
            ejecutables: ejecutables ?? []
        )
    }

    /// Raíces temporales permitidas para el volcado: el temporal del sistema, el `TMPDIR`
    /// del entorno (FileManager no siempre lo respeta) y `BRIDA_TMP` si existe.
    public static func raicesTemporales(entorno: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        var raices = [FileManager.default.temporaryDirectory]
        for clave in ["TMPDIR", "BRIDA_TMP"] {
            if let valor = entorno[clave], !valor.isEmpty { raices.append(URL(fileURLWithPath: valor)) }
        }
        return raices
    }

    /// Ruta de destino válida: absoluta, sin componentes `..` y dentro de una de `raices`
    /// (por defecto, `raicesTemporales()`). Devuelve `nil` si no lo es.
    public static func destinoValido(_ ruta: String, raices: [URL] = raicesTemporales()) -> URL? {
        guard ruta.hasPrefix("/"), !ruta.split(separator: "/").contains("..") else { return nil }
        // Se canonizan los enlaces simbólicos de ambos lados antes de comparar: un enlace
        // dentro del temporal que apunte fuera no debe pasar la validación.
        let url = canonica(URL(fileURLWithPath: ruta))
        for raiz in raices {
            var prefijo = canonica(raiz).path
            if !prefijo.hasSuffix("/") { prefijo += "/" }
            if url.path.hasPrefix(prefijo), url.path != prefijo { return url }
        }
        return nil
    }

    /// Ruta canónica con los enlaces resueltos. `resolvingSymlinksInPath` no resuelve un
    /// último componente que aún no existe, así que si el fichero falta se canoniza su
    /// directorio padre (que sí existe) y se añade el nombre.
    static func canonica(_ url: URL) -> URL {
        let estandar = url.standardizedFileURL
        if FileManager.default.fileExists(atPath: estandar.path) {
            return estandar.resolvingSymlinksInPath()
        }
        return estandar.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(estandar.lastPathComponent)
    }

    /// Escribe el volcado de forma atómica: un fallo deja el destino como estaba y lanza error.
    public static func escribir(_ volcado: VolcadoInventario, en destino: URL) throws {
        let datos = try JSONEncoder().encode(volcado)
        try datos.write(to: destino, options: .atomic)
    }
}
