//
//  AtajosEditables.swift — modelo puro de los atajos reasignables
//
//  Sin SwiftUI ni AppKit: combinaciones, los 26 comandos del catálogo con su
//  ámbito, atajos reservados por la app o por macOS, detección de conflictos y
//  el formato de la copia de atajos. La app los persiste y los aplica al menú
//  y a las superficies sin reiniciar (`AlmacenAtajos`).
//

import Foundation
import Synchronization

/// Dónde vale un atajo: en toda la app (menú o global) o solo con el foco en
/// una tarjeta de la galería. Las teclas de tarjeta pueden ir sin modificador
/// porque ninguna tarjeta tiene campo de texto que pudieran robar.
public enum AmbitoAtajo: Sendable, Equatable {
    case aplicacion
    case tarjeta
}

/// Una tecla con sus modificadores. La tecla se guarda en minúscula; las teclas
/// con nombre (`retorno`, `espacio`, `esc`, `izquierda`, `derecha`) se guardan por
/// nombre. El modificador ⇧ va aparte, como en `KeyboardShortcut`.
public struct CombinacionAtajo: Codable, Sendable, Hashable {
    /// Teclas con nombre y su texto para mostrar.
    public static var nombresTecla: [String: String] { [
        "retorno": TextosZona02e.t("core.atajos-editables.retorno"), "espacio": TextosZona02e.t("core.atajos-editables.espacio"), "esc": "Esc", "izquierda": "←", "derecha": "→",
    ] }

    public var tecla: String
    public var comando: Bool
    public var control: Bool
    public var opcion: Bool
    public var mayusculas: Bool

    public init(_ tecla: String, comando: Bool = false, control: Bool = false,
                opcion: Bool = false, mayusculas: Bool = false) {
        self.tecla = tecla.lowercased()
        self.comando = comando
        self.control = control
        self.opcion = opcion
        self.mayusculas = mayusculas
    }

    /// Texto para mostrar: ⌘, ⌃, ⌥, ⇧ y la tecla.
    public var visible: String {
        var texto = ""
        if comando { texto += "⌘" }
        if control { texto += "⌃" }
        if opcion { texto += "⌥" }
        if mayusculas { texto += "⇧" }
        return texto + (Self.nombresTecla[tecla] ?? tecla.uppercased())
    }

    /// Válida para un comando de ese ámbito. En la app exige ⌘ y un único carácter
    /// imprimible: sin ⌘, una tecla robaría texto (⌥2 escribe «@» en teclado ISO;
    /// ⌃A y ⌃E son edición de línea). En una tarjeta basta con una tecla sola.
    /// Quedan fuera las teclas de función (caracteres privados U+F700–U+F8FF), los
    /// controles menores de 0x20, DEL y los espacios en blanco.
    public func valida(en ambito: AmbitoAtajo) -> Bool {
        if Self.nombresTecla[tecla] == nil {
            guard tecla.unicodeScalars.count == 1, let escalar = tecla.unicodeScalars.first else { return false }
            let valor = escalar.value
            if valor < 0x20 || valor == 0x7F || (0xF700...0xF8FF).contains(valor) { return false }
            if escalar.properties.isWhitespace { return false }
        }
        switch ambito {
        case .aplicacion: return comando
        case .tarjeta: return true
        }
    }
}

/// Lo que el usuario dejó escrito para un comando: una combinación, o `nil`
/// cuando lo quitó a propósito («Sin atajo»). Su ausencia en el mapa significa
/// «valor de fábrica».
public struct AsignacionAtajo: Codable, Sendable, Equatable {
    public var combinacion: CombinacionAtajo?

    public init(_ combinacion: CombinacionAtajo?) {
        self.combinacion = combinacion
    }
}

/// Comando de Brida que el usuario puede reasignar.
public struct ComandoAtajo: Sendable, Equatable {
    public let id: String
    public let titulo: String
    public let grupo: String
    public let ambito: AmbitoAtajo
    public let defecto: CombinacionAtajo
    /// Contexto para la Ayuda, si lo necesita («con foco en una tarjeta»).
    public let detalle: String?
}

/// Atajo que no se puede asignar a un comando de Brida: lo usa la app en otro
/// punto (Estudio, galería, edición de texto) o lo reserva macOS.
public struct AtajoReservado: Sendable, Equatable {
    public enum Origen: Sendable, Equatable { case app, sistema }

    public let combinacion: CombinacionAtajo
    public let origen: Origen
    /// Para quien ve el conflicto: «la galería», «macOS para cambiar de ventana»…
    public let uso: String
}

/// Explica por qué una combinación no se puede guardar.
public struct ConflictoAtajo: Equatable, Sendable {
    /// Id del comando reasignable con el que choca; `nil` si choca con un atajo reservado.
    public let comandoId: String?
    public let explicacion: String
}

public enum ErrorCopiaAtajos: Error, Equatable, Sendable {
    case tamano
    case formato
    case version
    /// Ids de los comandos cuyos atajos chocan entre sí o con uno reservado.
    case conflictos([String])
}

/// Resultado de leer una copia: lo aceptado y los ids que no existen en esta versión.
public struct ResultadoCopiaAtajos: Equatable, Sendable {
    public let asignaciones: [String: AsignacionAtajo]
    public let ignorados: [String]
}

public enum CatalogoAtajos {

    /// Los comandos de Brida con atajo. Cada uno tiene una sola definición aquí y
    /// todas las superficies (menú, galería, hoja, cromo, intenciones) la leen de
    /// esta lista. La flecha ← y la flecha → son acciones distintas: cada una es
    /// su propio comando.
    public static var editables: [ComandoAtajo] { listas().editables }

    /// Los títulos van traducidos: las listas se componen una vez por idioma.
    private static let porIdioma = Mutex<[String: (editables: [ComandoAtajo], reservados: [AtajoReservado])]>([:])

    private static func listas() -> (editables: [ComandoAtajo], reservados: [AtajoReservado]) {
        let idioma = IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva)
        return porIdioma.withLock { guardadas in
            if let compuestas = guardadas[idioma] { return compuestas }
            let nuevas = (editables: componerEditables(), reservados: componerReservados())
            guardadas[idioma] = nuevas
            return nuevas
        }
    }

    private static func componerEditables() -> [ComandoAtajo] {
        var lista: [ComandoAtajo] = [
            ComandoAtajo(id: "app.ajustes", titulo: TextosZona02e.t("core.atajos-editables.ajustes"), grupo: "Brida", ambito: .aplicacion,
                         defecto: CombinacionAtajo(",", comando: true), detalle: nil),
            ComandoAtajo(id: "archivo.ventana-ficha", titulo: TextosZona02e.t("core.atajos-editables.nueva-ventana-ficha"), grupo: "Archivo",
                         ambito: .aplicacion, defecto: CombinacionAtajo("o", comando: true, mayusculas: true),
                         detalle: nil),
            ComandoAtajo(id: "archivo.pegar-modelo", titulo: TextosZona02e.t("core.atajos-editables.soltar-o-pegar-modelo"), grupo: "Archivo",
                         ambito: .aplicacion, defecto: CombinacionAtajo("v", comando: true),
                         detalle: TextosZona02e.t("core.atajos-editables.con-foco-fuera-campo-texto")),
            ComandoAtajo(id: "ventana.minimizar", titulo: TextosZona02e.t("core.atajos-editables.minimizar"), grupo: "Ventana", ambito: .aplicacion,
                         defecto: CombinacionAtajo("m", comando: true), detalle: nil),
            ComandoAtajo(id: "ayuda.manual", titulo: TextosZona02e.t("core.atajos-editables.manual-atajos"), grupo: "Ayuda", ambito: .aplicacion,
                         defecto: CombinacionAtajo("?", comando: true, mayusculas: true), detalle: nil),
            ComandoAtajo(id: "ver.buscar", titulo: TextosZona02e.t("core.atajos-editables.buscar-brida"), grupo: "Ver", ambito: .aplicacion,
                         defecto: CombinacionAtajo("k", comando: true), detalle: nil),
            ComandoAtajo(id: "ver.alternar-navegacion", titulo: TextosZona02e.t("core.atajos-editables.mostrar-u-ocultar-navegacion"), grupo: "Ver",
                         ambito: .aplicacion, defecto: CombinacionAtajo("0", comando: true), detalle: nil),
        ]
        for seccion in Seccion.todas where seccion.numeroAtajo != nil {
            lista.append(ComandoAtajo(id: "ver.seccion.\(seccion.id)", titulo: TextosZona02e.t("core.atajos-editables.ir", seccion.titulo),
                                      grupo: "Ver", ambito: .aplicacion,
                                      defecto: CombinacionAtajo("\(seccion.numero)", comando: true), detalle: nil))
        }
        for (id, combinacion) in [("nueva", CombinacionAtajo("n", comando: true)), ("historial", CombinacionAtajo("h", comando: true, mayusculas: true))] {
            lista.append(ComandoAtajo(id: "asistente.\(id)", titulo: TextosZona02e.t("core.atajos-editables.asistente-\(id)"), grupo: "Asistente",
                                      ambito: .aplicacion, defecto: combinacion, detalle: TextosZona02e.t("core.atajos-editables.asistente-delante")))
        }
        // Los de Trabajar que no tienen un botón a la vista.
        if Seccion.todasPorId["trabajar"] != nil {
            for (id, tecla) in [("anterior", "["), ("siguiente", "]"), ("espera", "u")] {
                lista.append(ComandoAtajo(id: "trabajar.\(id)", titulo: TextosZona02e.t("core.atajos-editables.trabajar-\(id)"), grupo: "Trabajar",
                                          ambito: .aplicacion, defecto: CombinacionAtajo(tecla, comando: true, mayusculas: true), detalle: nil))
            }
        }
        lista += [
            ComandoAtajo(id: "galeria.abrir", titulo: TextosZona02e.t("core.atajos-editables.abrir-ficha"), grupo: "Galería", ambito: .tarjeta,
                         defecto: CombinacionAtajo("retorno"), detalle: TextosZona02e.t("core.atajos-editables.con-foco-tarjeta")),
            ComandoAtajo(id: "galeria.ver", titulo: TextosZona02e.t("core.atajos-editables.ver-muestra"), grupo: "Galería", ambito: .tarjeta,
                         defecto: CombinacionAtajo("espacio"), detalle: TextosZona02e.t("core.atajos-editables.con-foco-tarjeta")),
            ComandoAtajo(id: "galeria.planificar", titulo: TextosZona02e.t("core.atajos-editables.planificar-descarga"), grupo: "Galería", ambito: .tarjeta,
                         defecto: CombinacionAtajo("p", comando: true, mayusculas: true),
                         detalle: TextosZona02e.t("core.atajos-editables.abre-ficha-con-boton-planificar-descarga")),
            ComandoAtajo(id: "galeria.copiar", titulo: TextosZona02e.t("core.atajos-editables.copiar-identificador"), grupo: "Galería", ambito: .tarjeta,
                         defecto: CombinacionAtajo("c", comando: true), detalle: TextosZona02e.t("core.atajos-editables.con-foco-tarjeta")),
            ComandoAtajo(id: "galeria.filtrar", titulo: TextosZona02e.t("core.atajos-editables.filtrar"), grupo: "Galería", ambito: .tarjeta,
                         defecto: CombinacionAtajo("f", comando: true), detalle: TextosZona02e.t("core.atajos-editables.enfoca-busqueda-galeria")),
            ComandoAtajo(id: "galeria.anterior", titulo: TextosZona02e.t("core.atajos-editables.muestra-anterior"), grupo: "Galería", ambito: .tarjeta,
                         defecto: CombinacionAtajo("izquierda"), detalle: TextosZona02e.t("core.atajos-editables.con-foco-tarjeta")),
            ComandoAtajo(id: "galeria.siguiente", titulo: TextosZona02e.t("core.atajos-editables.muestra-siguiente"), grupo: "Galería", ambito: .tarjeta,
                         defecto: CombinacionAtajo("derecha"), detalle: TextosZona02e.t("core.atajos-editables.con-foco-tarjeta")),
            ComandoAtajo(id: "galeria.cancelar", titulo: TextosZona02e.t("core.atajos-editables.cancelar-o-cerrar-ficha"), grupo: "Galería", ambito: .tarjeta,
                         defecto: CombinacionAtajo("esc"), detalle: TextosZona02e.t("core.atajos-editables.con-foco-tarjeta")),
        ]
        return lista
    }

    /// Atajos fijos de la app o de macOS que un comando no puede tomar. Los de
    /// fábrica de los propios comandos no se comparan con esta lista (ver `conflictos`).
    public static var reservados: [AtajoReservado] { listas().reservados }

    private static func componerReservados() -> [AtajoReservado] {
        var lista: [AtajoReservado] = [
            AtajoReservado(combinacion: CombinacionAtajo("retorno", comando: true), origen: .app,
                           uso: TextosZona02e.t("core.atajos-editables.encolar-generacion-estudio")),
            AtajoReservado(combinacion: CombinacionAtajo(".", comando: true), origen: .app,
                           uso: TextosZona02e.t("core.atajos-editables.detener-generacion")),
            AtajoReservado(combinacion: CombinacionAtajo("r", comando: true), origen: .app,
                           uso: TextosZona02e.t("core.atajos-editables.actualizar-seccion")),
            AtajoReservado(combinacion: CombinacionAtajo("c", comando: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.copiar-texto")),
            AtajoReservado(combinacion: CombinacionAtajo("q", comando: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.salir-aplicacion")),
            AtajoReservado(combinacion: CombinacionAtajo("h", comando: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.ocultar-aplicacion")),
            AtajoReservado(combinacion: CombinacionAtajo("h", comando: true, opcion: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.ocultar-demas-aplicaciones")),
            AtajoReservado(combinacion: CombinacionAtajo("q", comando: true, mayusculas: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.cerrar-sesion")),
            AtajoReservado(combinacion: CombinacionAtajo("q", comando: true, control: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.bloquear-pantalla")),
            // Cerrar ventana no es reasignable: macOS lo sirve con su Close estándar, que SwiftUI
            // no deja sustituir. Por eso ⌘W y ⌘⌥W quedan reservados para cualquier comando.
            AtajoReservado(combinacion: CombinacionAtajo("w", comando: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.cerrar-ventana")),
            AtajoReservado(combinacion: CombinacionAtajo("w", comando: true, opcion: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.cerrar-todas-ventanas")),
            AtajoReservado(combinacion: CombinacionAtajo("f", comando: true, control: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.pantalla-completa")),
            AtajoReservado(combinacion: CombinacionAtajo("`", comando: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.cambiar-ventana-aplicacion")),
            AtajoReservado(combinacion: CombinacionAtajo("3", comando: true, mayusculas: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.captura-pantalla")),
            AtajoReservado(combinacion: CombinacionAtajo("4", comando: true, mayusculas: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.captura-pantalla")),
            AtajoReservado(combinacion: CombinacionAtajo("5", comando: true, mayusculas: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.captura-pantalla")),
            AtajoReservado(combinacion: CombinacionAtajo("s", comando: true), origen: .sistema, uso: TextosZona02e.t("core.orden-backend-analisis.guardar")),
            AtajoReservado(combinacion: CombinacionAtajo("a", comando: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.seleccionar-todo")),
            AtajoReservado(combinacion: CombinacionAtajo("x", comando: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.cortar")),
            AtajoReservado(combinacion: CombinacionAtajo("v", comando: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.pegar-texto")),
            AtajoReservado(combinacion: CombinacionAtajo("z", comando: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.deshacer")),
            AtajoReservado(combinacion: CombinacionAtajo("z", comando: true, mayusculas: true), origen: .sistema, uso: TextosZona02e.t("core.atajos-editables.rehacer")),
        ]
        if Seccion.todasPorId["trabajar"] != nil {
            lista += [
                AtajoReservado(combinacion: CombinacionAtajo("t", comando: true), origen: .app, uso: TextosZona02e.t("core.atajos-editables.trabajar-nueva")),
                AtajoReservado(combinacion: CombinacionAtajo("w", comando: true, mayusculas: true), origen: .app,
                               uso: TextosZona02e.t("core.atajos-editables.trabajar-cerrar")),
            ]
        }
        // ⌘⌥1…⌘⌥9: los usan la galería y las modalidades del Estudio.
        for numero in 1...9 {
            lista.append(AtajoReservado(combinacion: CombinacionAtajo("\(numero)", comando: true, opcion: true),
                                        origen: .app, uso: TextosZona02e.t("core.atajos-editables.galeria-o-estudio")))
        }
        return lista
    }

    public static func comando(_ id: String) -> ComandoAtajo? {
        editables.first { $0.id == id }
    }

    public static func esEditable(_ id: String) -> Bool {
        comando(id) != nil
    }

    /// Combinación vigente de un comando; `nil` si el usuario lo quitó.
    public static func combinacion(de id: String, asignaciones: [String: AsignacionAtajo]) -> CombinacionAtajo? {
        if let asignacion = asignaciones[id] { return asignacion.combinacion }
        return comando(id)?.defecto
    }

    /// Todos los comandos con su valor vigente, para validar un conjunto completo.
    public static func completar(_ asignaciones: [String: AsignacionAtajo]) -> [String: AsignacionAtajo] {
        var completo: [String: AsignacionAtajo] = [:]
        for comando in editables {
            completo[comando.id] = asignaciones[comando.id] ?? AsignacionAtajo(comando.defecto)
        }
        return completo
    }

    /// Conflictos de asignar `nueva` a `id`: con otro comando o con un atajo reservado.
    /// El valor de fábrica del propio comando no se compara con lo reservado, porque
    /// ya es suyo por definición (⌘C, ⌘V y ⌘⏎ son de fábrica en comandos de Brida).
    public static func conflictos(para id: String, _ nueva: CombinacionAtajo,
                                  asignaciones: [String: AsignacionAtajo]) -> [ConflictoAtajo] {
        var resultado: [ConflictoAtajo] = []
        for comando in editables where comando.id != id {
            guard combinacion(de: comando.id, asignaciones: asignaciones) == nueva else { continue }
            resultado.append(ConflictoAtajo(
                comandoId: comando.id,
                explicacion: TextosZona02e.t("core.atajos-editables.ya-usa-elige-otra-combinacion-o", comando.titulo)))
        }
        guard nueva != comando(id)?.defecto else { return resultado }
        for reservado in reservados where reservado.combinacion == nueva {
            let motivo = reservado.origen == .sistema
                ? TextosZona02e.t("core.atajos-editables.reserva-macos-para", reservado.uso)
                : TextosZona02e.t("core.atajos-editables.usa-brida-para", reservado.uso)
            resultado.append(ConflictoAtajo(comandoId: nil, explicacion: motivo + TextosZona02e.t("core.atajos-editables.elige-otra-combinacion")))
        }
        return resultado
    }
}

/// Formato del archivo de atajos exportados. Lleva versión para poder rechazar
/// formatos futuros, y solo se acepta si todo lo que contiene es válido.
public enum CopiaAtajos {
    public static let versionActual = 1
    /// Límite de tamaño de lectura: un archivo de atajos no pasa de unos pocos KB.
    public static let tamanoMaximo = 64 * 1024

    private struct Documento: Codable {
        let version: Int
        let asignaciones: [String: AsignacionAtajo]
    }

    public static func codificar(_ asignaciones: [String: AsignacionAtajo]) throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try codificador.encode(Documento(version: versionActual, asignaciones: asignaciones))
    }

    /// Lee un archivo exportado. Ignora los ids que ya no existen y rechaza el archivo
    /// entero si una combinación es inválida o si dos comandos chocan.
    public static func analizar(_ datos: Data) throws -> ResultadoCopiaAtajos {
        guard datos.count <= tamanoMaximo else { throw ErrorCopiaAtajos.tamano }
        guard let documento = try? JSONDecoder().decode(Documento.self, from: datos) else {
            throw ErrorCopiaAtajos.formato
        }
        guard documento.version == versionActual else { throw ErrorCopiaAtajos.version }
        return try validar(documento.asignaciones)
    }

    /// Valida un mapa de asignaciones, venga de un archivo o de una copia de seguridad.
    /// Un mapa vacío es válido y significa «valores de fábrica».
    public static func validar(_ asignaciones: [String: AsignacionAtajo]) throws -> ResultadoCopiaAtajos {
        var aceptadas: [String: AsignacionAtajo] = [:]
        var ignorados: [String] = []
        for (id, asignacion) in asignaciones.sorted(by: { $0.key < $1.key }) {
            guard let comando = CatalogoAtajos.comando(id) else { ignorados.append(id); continue }
            if let combinacion = asignacion.combinacion, !combinacion.valida(en: comando.ambito) {
                throw ErrorCopiaAtajos.formato
            }
            aceptadas[id] = asignacion
        }
        let completo = CatalogoAtajos.completar(aceptadas)
        var chocan: [String] = []
        for comando in CatalogoAtajos.editables {
            guard let combinacion = completo[comando.id]?.combinacion else { continue }
            if !CatalogoAtajos.conflictos(para: comando.id, combinacion, asignaciones: completo).isEmpty {
                chocan.append(comando.id)
            }
        }
        guard chocan.isEmpty else { throw ErrorCopiaAtajos.conflictos(chocan) }
        return ResultadoCopiaAtajos(asignaciones: aceptadas, ignorados: ignorados)
    }
}
