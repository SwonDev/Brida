//
//  Secciones.swift
//  GestorModelos
//
//  Catálogo estático de secciones con IDs estables, textos de estado vacío y
//  accesibilidad. Los mensajes describen la vista sin exponer detalles internos.
//

import Foundation

/// Grupo de secciones mostrado en el sidebar.
public enum GrupoSeccion: String, Sendable, CaseIterable {
    /// Inicio queda fijado arriba: es la única fila de su grupo y no lleva etiqueta.
    case inicio = "Inicio"
    case crear = "Crear"
    case modelos = "Modelos"
    case sistema = "Sistema"
    case cuenta = "Cuenta"
    case buscar = "Buscar"
}

/// Estado de disponibilidad de una sección. Las funciones aplazadas quedan
/// deshabilitadas con motivo visible; es una decisión de alcance, no una lectura.
public enum DisponibilidadSeccion: Hashable, Sendable {
    case disponible
    case p1(motivo: String)
}

/// Sección del shell. `id` es estable y sirve como clave persistida.
public struct Seccion: Identifiable, Hashable, Sendable {
    public let id: String
    public let grupo: GrupoSeccion
    public let disponibilidad: DisponibilidadSeccion

    private init(id: String, grupo: GrupoSeccion, disponibilidad: DisponibilidadSeccion) {
        self.id = id
        self.grupo = grupo
        self.disponibilidad = disponibilidad
    }

    public var vacioTitulo: String { texto("vacio") }
    public var vacioDescripcion: String { texto("ayuda") }

    /// Texto de la sección en el idioma activo: `core.seccion.<id>.<parte>`.
    private func texto(_ parte: String) -> String {
        let clave = "core.seccion." + id + "." + parte
        return TextosBrida.texto(clave, respaldo: clave)
    }

    /// Título visible de la sección.
    public var titulo: String { texto("titulo") }

    /// Orden fijo de la barra lateral: genera posición, número visible y
    /// atajo ⌘1…⌘9. Los grupos se derivan de aquí, no al revés.
    public static let todas = conjunto(conTerminal: PiezasTerminal.deEstaApp != nil)

    /// «Trabajar» va la última, para no renumerar las demás, y solo está si esta copia de Brida lleva su terminal.
    public static func conjunto(conTerminal: Bool) -> [Seccion] { conTerminal ? completas : fijas }

    private static let completas = fijas + [Seccion(id: "trabajar", grupo: .crear, disponibilidad: .disponible)]

    private static let fijas: [Seccion] = [
        Seccion(id: "inicio", grupo: .inicio, disponibilidad: .disponible),
        Seccion(id: "inventario", grupo: .modelos, disponibilidad: .disponible),
        Seccion(id: "recomendados", grupo: .modelos, disponibilidad: .disponible),
        Seccion(id: "estudio", grupo: .crear, disponibilidad: .disponible),
        Seccion(id: "galeria", grupo: .crear, disponibilidad: .disponible),
        Seccion(id: "descargas", grupo: .modelos, disponibilidad: .disponible),
        Seccion(id: "hf", grupo: .modelos, disponibilidad: .disponible),
        Seccion(id: "civitai", grupo: .modelos, disponibilidad: .disponible),
        Seccion(id: "asistente", grupo: .crear, disponibilidad: .disponible),
        Seccion(id: "motores", grupo: .sistema, disponibilidad: .disponible),
        Seccion(id: "harnesses", grupo: .sistema, disponibilidad: .disponible),
        Seccion(id: "perfiles", grupo: .sistema, disponibilidad: .disponible),
        Seccion(id: "actividad", grupo: .sistema, disponibilidad: .disponible),
        Seccion(id: "uso", grupo: .sistema, disponibilidad: .disponible),
        Seccion(id: "almacenamiento", grupo: .sistema, disponibilidad: .disponible),
        Seccion(id: "cuentas", grupo: .cuenta, disponibilidad: .disponible),
        Seccion(id: "ajustes", grupo: .cuenta, disponibilidad: .disponible),
        Seccion(id: "semantica", grupo: .buscar, disponibilidad: .disponible),
        Seccion(id: "favoritos", grupo: .modelos, disponibilidad: .disponible),
        Seccion(id: "x", grupo: .modelos, disponibilidad: .disponible),
        Seccion(id: "proyectos", grupo: .crear, disponibilidad: .disponible),
    ]

    public static let todasPorId: [String: Seccion] = Dictionary(uniqueKeysWithValues: todas.map { ($0.id, $0) })

    /// Orden real de la barra lateral: los grupos aparecen en el orden declarado
    /// por `GrupoSeccion` y cada fila conserva su número y su atajo de `todas`.
    /// Agrupar no renumera: `[04] Estudio` sigue siendo ⌘4 aunque viva en Crear.
    public static var gruposEnOrden: [(grupo: GrupoSeccion, secciones: [Seccion])] {
        GrupoSeccion.allCases.compactMap { grupo in
            let secciones = todas.filter { $0.grupo == grupo }
            return secciones.isEmpty ? nil : (grupo, secciones)
        }
    }

    /// Si dos secciones ocupan filas seguidas del mismo grupo en la barra lateral.
    public static func sonContiguas(_ una: Seccion, _ otra: Seccion) -> Bool {
        guard let grupo = gruposEnOrden.first(where: { $0.grupo == una.grupo })?.secciones,
              let a = grupo.firstIndex(of: una), let b = grupo.firstIndex(of: otra) else { return false }
        return abs(a - b) == 1
    }

    /// Secciones con datos reales (evita índices mágicos).
    public static let inicio = todasPorId["inicio"]!
    public static let inventario = todasPorId["inventario"]!
    public static let almacenamiento = todasPorId["almacenamiento"]!

    /// Posición 1-based en `todas`, la misma que ve el usuario en la barra
    /// lateral. De aquí salen el número visible y el atajo ⌘1…⌘9.
    public var numero: Int {
        (Seccion.completas.firstIndex(of: self) ?? Seccion.completas.count - 1) + 1
    }

    /// Número con dos cifras que se dibuja en la fila: `[01]` … `[16]`.
    public var etiquetaNumero: String {
        String(format: "[%02d]", numero)
    }

    /// Atajo ⌘1…⌘9: las primeras nueve posiciones de `todas`.
    public var numeroAtajo: Int? {
        numero <= 9 ? numero : nil
    }

    /// Nombre de la fila del sidebar (sin repetir el tipo de control).
    public var accesibilidad: String { TextosBrida.texto("core.seccion.etiqueta-accesible", respaldo: "Sección: %@", causa: titulo) }

    /// La fila del almacenamiento sigue su nombre de producto estable, pero
    /// refleja el volumen configurado sin depender del nombre de una instalación.
    public var tituloSidebar: String {
        titulo
    }

    /// Etiqueta del detalle: sección, estado vacío y motivo cuando existe.
    public var etiquetaDetalle: String {
        var partes = [TextosBrida.texto("core.seccion.etiqueta-detalle", respaldo: "Sección %@", causa: titulo),
                      vacioTitulo, vacioDescripcion]
        if case .p1(let motivo) = disponibilidad { partes.append(motivo) }
        let limpias = partes.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
        return limpias.joined(separator: ". ") + "."
    }
}
