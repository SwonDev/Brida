//
//  EquipoRemoto.swift — el segundo equipo que comparte los modelos de este Mac
//
//  La primera línea de `~/.config/modelos-locales/sincronizar-remoto` es su alias de SSH, el mismo que lee el
//  backend (`equipo_remoto.py`). Sin archivo, vacío o con un alias que no se podría pasar a `ssh`, no hay
//  segundo equipo.
//

import Foundation

public enum EquipoRemoto {
    private static let archivo = ".config/modelos-locales/sincronizar-remoto"

    /// El alias configurado, o `nil` si no hay segundo equipo.
    public static func nombre(hogar: URL) -> String? {
        guard let datos = FileManager.default.contents(atPath: hogar.appending(path: archivo).path) else { return nil }
        let alias = String(decoding: datos.prefix { $0 != UInt8(ascii: "\n") }, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\u{0B}\u{0C}"))
        let validos = CharacterSet(charactersIn: "a"..."z").union(CharacterSet(charactersIn: "A"..."Z"))
            .union(CharacterSet(charactersIn: "0"..."9")).union(CharacterSet(charactersIn: "._-"))
        guard !alias.isEmpty, !alias.hasPrefix("-"), alias.unicodeScalars.allSatisfy(validos.contains) else { return nil }
        return alias
    }

    /// Cómo se llama en pantalla: su alias o, sin configurar, un nombre genérico en el idioma activo.
    public static func nombreVisible(
        hogar: URL = URL(fileURLWithPath: CuentaSistema.actual.carpetaPersonal, isDirectory: true)
    ) -> String {
        nombre(hogar: hogar) ?? TextosBrida.texto("harness.equipo-remoto", respaldo: "Equipo remoto")
    }
}
