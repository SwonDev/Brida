//
//  AlmacenAtajos.swift — atajos reasignados por el usuario
//
//  Guarda solo las diferencias con los valores de fábrica, en UserDefaults.
//  Todas las superficies (menú, galería, hoja, cromo, intenciones) leen aquí
//  el valor vigente, así que un cambio se aplica al momento sin reiniciar. Las
//  reglas puras (combinaciones, conflictos, formato de copia) están en
//  GestorModelosCore.
//

import AppKit
import GestorModelosCore
import SwiftUI

extension ErrorCopiaAtajos {
    /// La causa en una frase, para ponerla en un mensaje («No se importó nada: …»).
    var motivo: String {
        switch self {
        case .tamano: TextosZona02a.t("zona02a.almacenatajosswift.001", FormatoNumeros.bytes(CopiaAtajos.tamanoMaximo))
        case .formato: TextosZona02a.t("zona02a.almacenatajosswift.002")
        case .version: TextosZona02a.t("zona02a.almacenatajosswift.003")
        case .conflictos(let ids):
            TextosZona02a.t("zona02a.almacenatajosswift.004", String(describing: (ids.compactMap { CatalogoAtajos.comando($0)?.titulo }.joined(separator: ", "))))
        }
    }
}

extension CombinacionAtajo {
    /// La misma combinación como `KeyboardShortcut` de SwiftUI.
    var clave: KeyboardShortcut {
        KeyboardShortcut(equivalente, modifiers: modificadores)
    }

    /// La tecla de SwiftUI; las teclas con nombre tienen su equivalente propio.
    var equivalente: KeyEquivalent {
        switch tecla {
        case "retorno": .return
        case "espacio": .space
        case "esc": .escape
        case "izquierda": .leftArrow
        case "derecha": .rightArrow
        default: KeyEquivalent(tecla.first ?? "?")
        }
    }

    /// ¿Es esta pulsación de SwiftUI (`onKeyPress`) la combinación?
    func coincide(con pulsacion: KeyPress) -> Bool {
        let mismaTecla: Bool
        if Self.nombresTecla[tecla] != nil {
            mismaTecla = pulsacion.key == equivalente
        } else {
            mismaTecla = String(pulsacion.key.character).lowercased() == tecla
        }
        return mismaTecla && modificadoresCoinciden(pulsacion.modifiers)
    }

    /// ¿Es este evento de AppKit la combinación? Usa el mismo criterio que la grabación.
    func coincide(con evento: NSEvent) -> Bool {
        guard let grabada = Self.desde(evento) else { return false }
        return grabada.tecla == tecla && modificadoresCoinciden(evento.modifierFlags.eventModifiers)
    }

    /// La combinación que un evento de AppKit representa; `nil` si no tiene tecla de carácter.
    static func desde(_ evento: NSEvent) -> CombinacionAtajo? {
        let nombre: String? = switch evento.keyCode {
        case 36: "retorno"
        case 49: "espacio"
        case 53: "esc"
        case 123: "izquierda"
        case 124: "derecha"
        default: nil
        }
        guard let tecla = nombre ?? evento.charactersIgnoringModifiers?.lowercased(), !tecla.isEmpty else {
            return nil
        }
        let mods = evento.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return CombinacionAtajo(tecla,
                                comando: mods.contains(.command),
                                control: mods.contains(.control),
                                opcion: mods.contains(.option),
                                mayusculas: mods.contains(.shift))
    }

    private var modificadores: EventModifiers {
        var resultado: EventModifiers = []
        if comando { resultado.insert(.command) }
        if control { resultado.insert(.control) }
        if opcion { resultado.insert(.option) }
        if mayusculas { resultado.insert(.shift) }
        return resultado
    }

    private func modificadoresCoinciden(_ pulsados: EventModifiers) -> Bool {
        pulsados.contains(.command) == comando
            && pulsados.contains(.control) == control
            && pulsados.contains(.option) == opcion
            && pulsados.contains(.shift) == mayusculas
    }
}

private extension NSEvent.ModifierFlags {
    /// Los modificadores de AppKit en el mismo tipo que usa SwiftUI.
    var eventModifiers: EventModifiers {
        let limpios = intersection(.deviceIndependentFlagsMask)
        var resultado: EventModifiers = []
        if limpios.contains(.command) { resultado.insert(.command) }
        if limpios.contains(.control) { resultado.insert(.control) }
        if limpios.contains(.option) { resultado.insert(.option) }
        if limpios.contains(.shift) { resultado.insert(.shift) }
        return resultado
    }
}

@Observable
@MainActor
final class AlmacenAtajos {
    nonisolated static let clave = "atajosPersonalizados"

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var asignaciones: [String: AsignacionAtajo]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        asignaciones = Self.guardadas(en: defaults)
    }

    /// Las asignaciones guardadas, sin estado de actor: las leen las intenciones de
    /// Siri y Atajos, que no viven en la interfaz.
    nonisolated static func guardadas(en defaults: UserDefaults = .standard) -> [String: AsignacionAtajo] {
        let datos = defaults.data(forKey: clave) ?? Data()
        return (try? JSONDecoder().decode([String: AsignacionAtajo].self, from: datos)) ?? [:]
    }

    /// Combinación vigente de un comando; `nil` si lo quitó.
    func combinacion(de id: String) -> CombinacionAtajo? {
        CatalogoAtajos.combinacion(de: id, asignaciones: asignaciones)
    }

    /// Texto del atajo para la interfaz. «Sin atajo» cuando el usuario lo quitó.
    func texto(de id: String) -> String {
        combinacion(de: id)?.visible ?? TextosZona02a.t("zona02a.almacenatajosswift.005")
    }

    /// Atajo de SwiftUI para un comando de menú; `nil` si lo quitó.
    func clave(de id: String) -> KeyboardShortcut? {
        combinacion(de: id)?.clave
    }

    /// Conflictos de asignar `combinacion` a `id`, para explicarlos antes de guardar.
    func conflictos(para id: String, _ combinacion: CombinacionAtajo) -> [ConflictoAtajo] {
        CatalogoAtajos.conflictos(para: id, combinacion, asignaciones: asignaciones)
    }

    /// Asigna una combinación, o la quita con `nil`. Si hay conflictos no guarda nada
    /// y los devuelve.
    @discardableResult
    func asignar(_ combinacion: CombinacionAtajo?, a id: String) -> [ConflictoAtajo] {
        guard let comando = CatalogoAtajos.comando(id) else { return [] }
        if let combinacion {
            guard combinacion.valida(en: comando.ambito) else { return [] }
            let encontrados = conflictos(para: id, combinacion)
            guard encontrados.isEmpty else { return encontrados }
        }
        var nuevas = asignaciones
        nuevas[id] = AsignacionAtajo(combinacion)
        guardar(nuevas)
        return []
    }

    /// Vuelve a la combinación de fábrica de un comando.
    func restablecer(_ id: String) {
        var nuevas = asignaciones
        nuevas[id] = nil
        guardar(nuevas)
    }

    /// Vuelve a los valores de fábrica de todos los comandos.
    func restablecerTodos() {
        guardar([:])
    }

    func exportar() throws -> Data {
        try CopiaAtajos.codificar(asignaciones)
    }

    /// Importa un archivo exportado. Sustituye la configuración actual solo si el
    /// archivo es válido y no tiene conflictos.
    func importar(_ datos: Data) throws -> ResultadoCopiaAtajos {
        let resultado = try CopiaAtajos.analizar(datos)
        guardar(resultado.asignaciones)
        return resultado
    }

    /// Aplica las asignaciones de una copia de seguridad ya verificada. Un mapa vacío
    /// vuelve a los valores de fábrica.
    func restaurar(_ copia: [String: AsignacionAtajo]) throws {
        guardar(try CopiaAtajos.validar(copia).asignaciones)
    }

    /// Texto de la documentación del archivo de copia, con los valores vigentes. Las
    /// secciones se resumen: un rango «⌘1 … ⌘9» solo si todas conservan su valor.
    var documentacion: [String: String] {
        let secciones = Seccion.todas.filter { $0.numeroAtajo != nil }
        let personalizadas = secciones.filter { asignaciones["ver.seccion.\($0.id)"] != nil }.count
        let seccion: String
        if personalizadas == 0, let primera = secciones.first, let ultima = secciones.last {
            seccion = "\(texto(de: "ver.seccion.\(primera.id)")) … \(texto(de: "ver.seccion.\(ultima.id)"))"
        } else {
            seccion = TextosZona02a.t("zona02a.almacenatajosswift.006", String(describing: (personalizadas)))
        }
        return [
            "seccion": seccion,
            "buscar": texto(de: "ver.buscar"),
            "columnas": texto(de: "ver.alternar-navegacion"),
            "actualizar": "⌘R",
            "ajustes": texto(de: "app.ajustes"),
        ]
    }

    private func guardar(_ nuevas: [String: AsignacionAtajo]) {
        asignaciones = nuevas
        if nuevas.isEmpty {
            defaults.removeObject(forKey: Self.clave)
        } else if let datos = try? JSONEncoder().encode(nuevas) {
            defaults.set(datos, forKey: Self.clave)
        }
    }
}
