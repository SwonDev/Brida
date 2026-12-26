//
//  CatalogosMudados.swift — lo que nombra la biblioteca desde fuera de ella
//
//  Los catálogos del backend guardan la ruta absoluta de los pesos y del motor de cada modelo, y los motores que
//  buscan un modelo por su nombre usan carpetas de enlaces en la carpeta personal. Si la biblioteca se mueve, todo eso
//  se mueve con ella; si no, los modelos desaparecen en cuanto se borra el origen.
//

import Darwin
import Foundation

enum CatalogosMudados {
    /// `~/.gestor-modelos-app` es la carpeta propia y `~/.minimax`, la heredada (`rutas.DIR_PROPIO`, `rutas.DIR_HEREDADO`).
    private static let catalogos = [
        ".gestor-modelos-app/modelos-locales.overrides.json", ".minimax/modelos-locales.overrides.json",
        ".gestor-modelos-app/modelos-locales.json", ".minimax/modelos-locales.json",
        ".gestor-modelos-app/modelos-imagen.json", ".minimax/modelos-imagen.json",
        ".config/modelos-locales/modalidades.json", ".config/modelos-locales/mlx-entornos.json",
    ]

    /// Ejecuta `cuerpo` con el cerrojo que toma el backend para escribir los modelos de la persona (`util.cerrojo`). Lo
    /// tiene unos milisegundos cada vez: si en dos segundos no lo suelta, se sigue sin él.
    static func conCerrojo<T>(carpetaPersonal: URL, _ cuerpo: () throws -> T) rethrows -> T {
        let descriptores = catalogos.prefix(2).compactMap { relativa -> Int32? in
            let catalogo = carpetaPersonal.appendingPathComponent(relativa)
            guard FileManager.default.fileExists(atPath: catalogo.path) else { return nil }
            let descriptor = open(catalogo.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { return nil }
            for _ in 0..<40 where flock(descriptor, LOCK_EX | LOCK_NB) != 0 { usleep(50_000) }
            return descriptor
        }
        defer { descriptores.forEach { close($0) } }
        return try cuerpo()
    }

    /// Los catálogos que cambian, para escribirlos en el mismo compromiso que la configuración.
    static func cambios(_ mudanzas: [Mudanza], carpetaPersonal: URL) -> [CambioArchivo] {
        let rutas = Mudanzas(mudanzas)
        return catalogos.compactMap { relativa in
            // Un catálogo que es un enlace se escribe en su archivo, no encima del enlace.
            let archivo = carpetaPersonal.appendingPathComponent(relativa).resolvingSymlinksInPath()
            guard let texto = try? String(contentsOf: archivo, encoding: .utf8),
                  let nuevo = rutas.json(texto, carpetaPersonal: carpetaPersonal.path) else { return nil }
            return CambioArchivo(destino: archivo, contenido: Data(nuevo.utf8))
        }
    }

    /// Los enlaces de fuera de la biblioteca que aún llevan a su sitio anterior.
    static func enlacesPendientes(_ mudanzas: [Mudanza], bibliotecas: [URL], carpetaPersonal: URL) -> [String] {
        let carpetas = [carpetaPersonal.appendingPathComponent(".minimax/modelos-mlx")]
            + bibliotecas.flatMap { [$0.appendingPathComponent("imagen"), $0.appendingPathComponent("models")] }
        return carpetas.flatMap { MigracionAlmacenamiento.enlacesAlOrigen(en: $0, mudanzas: mudanzas) }
    }

    /// Pasa a la ruta nueva los enlaces de los motores y los de `imagen/` y `models/` de las bibliotecas anteriores.
    static func rehacerEnlaces(_ mudanzas: [Mudanza], bibliotecas: [URL], carpetaPersonal: URL) {
        let rutas = Mudanzas(mudanzas)
        for enlace in enlacesPendientes(mudanzas, bibliotecas: bibliotecas, carpetaPersonal: carpetaPersonal) {
            let url = URL(fileURLWithPath: enlace)
            guard let apunta = MigracionAlmacenamiento.apunta(url),
                  let nueva = rutas.nueva(apunta.hasPrefix("/") ? apunta : url.deletingLastPathComponent().path + "/" + apunta)
            else { continue }
            let temporal = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
            guard symlink(nueva, temporal.path) == 0 else { continue }
            if rename(temporal.path, enlace) != 0 { unlink(temporal.path) }
        }
    }
}
