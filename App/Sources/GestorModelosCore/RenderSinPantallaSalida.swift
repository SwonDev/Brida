import Foundation

/// Decisiones del modo `--render-sin-pantalla`, separadas para poder probarlas.
public enum RenderSinPantallaSalida {
    /// Código de salida del render: un volcado fallido (5) tiene prioridad sobre un PNG
    /// fallido (4). Éxito total, 0.
    public static func codigo(pngEscrito: Bool, volcadoFallido: Bool) -> Int32 {
        if volcadoFallido { return 5 }
        return pngEscrito ? 0 : 4
    }

    /// Borra el temporal propio del render. Si el borrado falla, lo deja visible en stderr y
    /// devuelve `false`; no interrumpe la salida del proceso.
    @discardableResult
    public static func limpiarTemporal(
        _ url: URL,
        borrar: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) -> Bool {
        do {
            try borrar(url)
            return true
        } catch {
            let aviso = "aviso: no se pudo borrar el temporal del render \(url.path): \(error)\n"
            FileHandle.standardError.write(Data(aviso.utf8))
            return false
        }
    }
}
