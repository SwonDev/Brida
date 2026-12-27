//
//  NotificacionesBrida.swift — contrato puro de avisos locales
//
//  Mapeo cerrado de aviso → acciones → destino. Sin UserNotifications, sin
//  red y sin estado: se puede probar por completo. Los textos son fijos y no
//  incluyen prompts, ids, rutas ni ningún otro dato del trabajo.
//
//  Los tipos y acciones siguen el contrato vivo: el aviso del vigilante
//  conserva su severidad y su acción (`reintentar:<caso>` o `recargar:<chat>`)
//  y el centro y el sistema ofrecen lo mismo que el panel de la barra.
//

import Foundation

public enum TipoAvisoBrida: String, Codable, Sendable, CaseIterable {
    case descargaTerminada
    case descargaFallida
    /// Una descarga activa o pausada: el aviso permite pausarla o reanudarla.
    case descargaEnCurso
    case benchmarkTerminado
    case motorNuevo
    case generacionTerminada
    case avisoVigilante
    case actualizacionDisponible
    /// Una sesión de Trabajar pide permiso, pregunta algo o necesita una cuenta.
    case trabajoEspera
    case trabajoTerminado
    /// Han salido novedades de lo que la persona guarda de X.
    case novedadesX
    /// Los marcadores de X no se pueden poner al día sin la persona.
    case atencionX

    /// Los que esta copia de Brida puede llegar a dar.
    public static let disponibles = allCases.filter { ![.trabajoEspera, .trabajoTerminado].contains($0) || PiezasTerminal.deEstaApp != nil }

    /// Tipos que se resumen en un solo aviso cuando hay varios pendientes.
    public var seResume: Bool { [.avisoVigilante, .actualizacionDisponible, .novedadesX].contains(self) }

    /// Etiqueta corta del interruptor de Ajustes.
    public var etiqueta: String {
        switch self {
        case .descargaTerminada: return TextosZona02e.t("core.notificacion.tipo.descargas-terminadas")
        case .descargaFallida: return TextosZona02e.t("core.notificacion.tipo.descargas-fallidas")
        case .descargaEnCurso: return TextosZona02e.t("core.notificacion.tipo.descargas-en-curso")
        case .generacionTerminada: return TextosZona02e.t("core.notificacion.tipo.generaciones")
        case .benchmarkTerminado: return TextosZona02e.t("core.notificacion.tipo.benchmarks")
        case .motorNuevo: return TextosZona02e.t("core.notificacion.tipo.motores-nuevos")
        case .avisoVigilante: return TextosZona02e.t("core.notificacion.tipo.avisos-vigilante")
        case .actualizacionDisponible: return TextosZona02e.t("core.notificacion.tipo.actualizaciones")
        case .trabajoEspera: return TextosZona02e.t("core.notificacion.tipo.trabajo-espera")
        case .trabajoTerminado: return TextosZona02e.t("core.notificacion.tipo.trabajo-terminado")
        case .novedadesX: return TextosZona02e.t("core.notificacion.tipo.novedades-x")
        case .atencionX: return TextosZona02e.t("core.notificacion.tipo.atencion-x")
        }
    }

    /// Qué avisa, en una línea. Sin detalles del trabajo.
    public var detalle: String {
        switch self {
        case .descargaTerminada: return TextosZona02e.t("core.notificacion.detalle.descarga-terminada")
        case .descargaFallida: return TextosZona02e.t("core.notificacion.detalle.descarga-fallida")
        case .descargaEnCurso: return TextosZona02e.t("core.notificacion.detalle.descarga-en-curso")
        case .generacionTerminada: return TextosZona02e.t("core.notificacion.detalle.generacion")
        case .benchmarkTerminado: return TextosZona02e.t("core.notificacion.detalle.benchmark")
        case .motorNuevo: return TextosZona02e.t("core.notificacion.detalle.motor-nuevo")
        case .avisoVigilante: return TextosZona02e.t("core.notificacion.detalle.vigilante")
        case .actualizacionDisponible: return TextosZona02e.t("core.notificacion.detalle.actualizacion")
        case .trabajoEspera: return TextosZona02e.t("core.notificacion.detalle.trabajo-espera")
        case .trabajoTerminado: return TextosZona02e.t("core.notificacion.detalle.trabajo-terminado")
        case .novedadesX: return TextosZona02e.t("core.notificacion.detalle.novedades-x")
        case .atencionX: return TextosZona02e.t("core.notificacion.detalle.atencion-x")
        }
    }
}

public enum AccionAvisoBrida: String, Codable, Sendable, CaseIterable {
    case abrir
    case reintentar
    case recargar
    case reparar
    case repetir
    case pausar
    case reanudar
    case descartar

    public var titulo: String {
        switch self {
        case .abrir: return TextosZona02e.t("core.notificacion.accion.abrir")
        case .reintentar: return TextosZona02e.t("core.notificacion.accion.reintentar")
        case .recargar: return TextosZona02e.t("core.notificacion.accion.recargar")
        case .reparar: return TextosZona02e.t("core.notificacion.accion.reparar")
        case .repetir: return TextosZona02e.t("core.notificacion.accion.repetir")
        case .pausar: return TextosZona02e.t("core.notificacion.accion.pausar")
        case .reanudar: return TextosZona02e.t("core.notificacion.accion.reanudar")
        case .descartar: return TextosZona02e.t("core.notificacion.accion.descartar")
        }
    }
}

/// Variante de una categoría de notificación. El sistema no admite cambiar los
/// botones de una categoría ya registrada, así que cada estado con acciones
/// distintas tiene la suya.
public enum VarianteAvisoBrida: String, Codable, Sendable, CaseIterable {
    case normal
    /// Un único caso agotado del vigilante: Reintentar y Descartar.
    case vigilanteCaso
    /// Un único chat que no responde: Recargar (sin Descartar).
    case vigilanteChat
    /// Un único aviso de rutas muertas: Reparar.
    case vigilanteRutas
    /// Descarga activa: Pausar.
    case descargaActiva
    /// Descarga pausada: Reanudar.
    case descargaPausada
}

public struct CategoriaAvisoBrida: Sendable, Equatable, Hashable {
    public let tipo: TipoAvisoBrida
    public let variante: VarianteAvisoBrida

    public init(tipo: TipoAvisoBrida, variante: VarianteAvisoBrida = .normal) {
        self.tipo = tipo
        self.variante = variante
    }
}

public enum NotificacionesBridaMapa {
    public static let claveTipo = "brida.tipo"
    public static let claveId = "brida.id"
    /// Acción del productor (`reintentar:<caso>` o `recargar:<chat>`), solo para el vigilante.
    public static let claveAccionVigilante = "brida.accion.vigilante"

    /// Acciones reales de cada tipo y variante. Nunca se ofrece un botón que no
    /// tenga una orden detrás: el chat del vigilante se recarga, no se descarta;
    /// la descarga en curso se pausa o reanuda, no se cierra.
    public static func acciones(para tipo: TipoAvisoBrida,
                                variante: VarianteAvisoBrida = .normal) -> [AccionAvisoBrida] {
        switch tipo {
        case .descargaTerminada:
            return [.abrir, .descartar]
        case .descargaFallida:
            return [.reintentar, .abrir, .descartar]
        case .descargaEnCurso:
            return variante == .descargaPausada ? [.reanudar, .abrir] : [.pausar, .abrir]
        case .benchmarkTerminado, .motorNuevo, .actualizacionDisponible, .trabajoEspera, .trabajoTerminado, .novedadesX, .atencionX:
            return [.abrir, .descartar]
        case .generacionTerminada:
            return [.abrir, .repetir, .descartar]
        case .avisoVigilante:
            switch variante {
            case .vigilanteCaso: return [.reintentar, .abrir, .descartar]
            case .vigilanteChat: return [.recargar, .abrir]
            case .vigilanteRutas: return [.reparar, .abrir]
            default: return [.abrir]
            }
        }
    }

    /// Identificador de la categoría del sistema. Cada variante con acciones
    /// distintas tiene su propia categoría; una notificación nunca muestra un
    /// botón que la categoría no declare.
    public static func categoria(para tipo: TipoAvisoBrida,
                                 variante: VarianteAvisoBrida = .normal) -> String {
        switch variante {
        case .normal: return tipo.rawValue
        case .vigilanteCaso: return "\(tipo.rawValue).reintentar"
        case .vigilanteChat: return "\(tipo.rawValue).recargar"
        case .vigilanteRutas: return "\(tipo.rawValue).reparar"
        case .descargaActiva: return "\(tipo.rawValue).pausar"
        case .descargaPausada: return "\(tipo.rawValue).reanudar"
        }
    }

    /// Las categorías que se registran en el sistema, sin combinaciones muertas.
    public static let combinaciones: [CategoriaAvisoBrida] = [
        CategoriaAvisoBrida(tipo: .descargaTerminada),
        CategoriaAvisoBrida(tipo: .descargaFallida),
        CategoriaAvisoBrida(tipo: .descargaEnCurso, variante: .descargaActiva),
        CategoriaAvisoBrida(tipo: .descargaEnCurso, variante: .descargaPausada),
        CategoriaAvisoBrida(tipo: .benchmarkTerminado),
        CategoriaAvisoBrida(tipo: .motorNuevo),
        CategoriaAvisoBrida(tipo: .generacionTerminada),
        CategoriaAvisoBrida(tipo: .avisoVigilante),
        CategoriaAvisoBrida(tipo: .avisoVigilante, variante: .vigilanteCaso),
        CategoriaAvisoBrida(tipo: .avisoVigilante, variante: .vigilanteChat),
        CategoriaAvisoBrida(tipo: .avisoVigilante, variante: .vigilanteRutas),
        CategoriaAvisoBrida(tipo: .actualizacionDisponible),
        CategoriaAvisoBrida(tipo: .trabajoEspera),
        CategoriaAvisoBrida(tipo: .trabajoTerminado),
        CategoriaAvisoBrida(tipo: .novedadesX),
        CategoriaAvisoBrida(tipo: .atencionX),
    ]

    public static var categorias: [String] {
        combinaciones.map { categoria(para: $0.tipo, variante: $0.variante) }
    }

    /// Un hilo por tipo: macOS agrupa los avisos del mismo asunto y nunca
    /// apila uno por trabajo.
    public static func hilo(tipo: TipoAvisoBrida) -> String {
        "brida.\(tipo.rawValue)"
    }

    /// Identificador estable por trabajo y tipo: sustituye al anterior del
    /// mismo trabajo en lugar de duplicarlo.
    public static func identificador(tipo: TipoAvisoBrida, id: String) -> String {
        "\(hilo(tipo: tipo)).\(idSeguro(id) ?? "sin-id")"
    }

    /// Identificador de un resumen agrupado (avisos del vigilante o actualizaciones).
    public static func identificadorResumen(tipo: TipoAvisoBrida) -> String {
        "\(hilo(tipo: tipo)).resumen"
    }

    /// Huella estable de un conjunto de ids: cambia solo cuando cambia el
    /// conjunto, nunca por el orden de llegada (FNV-1a de 64 bits).
    public static func huella(_ ids: [String]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in ids.sorted().joined(separator: "|").utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// Destino al abrir o reintentar. Descartar no navega. `id`: el del aviso; solo cuenta en los de Trabajar, que abren su sesión.
    public static func enlace(tipo: TipoAvisoBrida, accion: AccionAvisoBrida, id: String = "") -> String? {
        switch accion {
        case .descartar: return nil
        case .abrir, .reintentar, .recargar, .reparar, .repetir, .pausar, .reanudar:
            switch tipo {
            case .descargaTerminada, .descargaFallida, .descargaEnCurso:
                return "brida://seccion/descargas"
            case .generacionTerminada: return "brida://seccion/galeria"
            case .avisoVigilante: return "brida://avisos"
            case .actualizacionDisponible: return "brida://seccion/inventario"
            case .benchmarkTerminado, .motorNuevo: return "brida://seccion/motores"
            case .novedadesX: return "brida://seccion/x?pestana=descubrir"
            case .atencionX: return "brida://seccion/x?pestana=guardados"
            case .trabajoEspera, .trabajoTerminado:
                if id == EnlaceTrabajar.tareas { return EnlaceTrabajar.urlTareas()?.absoluteString }
                return (UUID(uuidString: id).map(EnlaceTrabajar.url(sesion:)) ?? EnlaceTrabajar.url())?.absoluteString
            }
        }
    }

    public static func texto(tipo: TipoAvisoBrida) -> (titulo: String, cuerpo: String) {
        switch tipo {
        case .descargaTerminada:
            return (TextosZona02e.t("core.notificacion.descarga-terminada.titulo"), TextosZona02e.t("core.notificacion.descarga-terminada.cuerpo"))
        case .descargaFallida:
            return (TextosZona02e.t("core.notificacion.descarga-fallida.titulo"), TextosZona02e.t("core.notificacion.descarga-fallida.cuerpo"))
        case .descargaEnCurso:
            return (TextosZona02e.t("core.notificacion.descarga-en-curso.titulo"), TextosZona02e.t("core.notificacion.descarga-en-curso.cuerpo"))
        case .benchmarkTerminado:
            return (TextosZona02e.t("core.notificacion.benchmark.titulo"), TextosZona02e.t("core.notificacion.benchmark.cuerpo"))
        case .motorNuevo:
            return (TextosZona02e.t("core.notificacion.motor-nuevo.titulo"), TextosZona02e.t("core.notificacion.motor-nuevo.cuerpo"))
        case .generacionTerminada:
            return (TextosZona02e.t("core.notificacion.generacion.titulo"), TextosZona02e.t("core.notificacion.generacion.cuerpo"))
        case .avisoVigilante:
            return (TextosZona02e.t("core.notificacion.vigilante.titulo"), TextosZona02e.t("core.notificacion.vigilante.cuerpo"))
        case .actualizacionDisponible:
            return (TextosZona02e.t("core.notificacion.actualizacion.titulo"), TextosZona02e.t("core.notificacion.actualizacion.cuerpo"))
        case .trabajoEspera:
            return (TextosZona02e.t("core.notificacion.trabajo-espera.titulo"), TextosZona02e.t("core.notificacion.trabajo-espera.cuerpo"))
        case .trabajoTerminado:
            return (TextosZona02e.t("core.notificacion.trabajo-terminado.titulo"), TextosZona02e.t("core.notificacion.trabajo-terminado.cuerpo"))
        case .novedadesX:
            return (TextosZona02e.t("core.notificacion.novedades-x.titulo"), TextosZona02e.t("core.notificacion.novedades-x.cuerpo"))
        case .atencionX:
            return (TextosZona02e.t("core.notificacion.atencion-x.titulo"), TextosZona02e.t("core.notificacion.atencion-x.cuerpo"))
        }
    }

    /// Texto del aviso de una descarga en curso: pausar y reanudar dicen qué
    /// hará el botón, sin nombrar el modelo ni la ruta.
    public static func textoDescargaEnCurso(pausada: Bool) -> (titulo: String, cuerpo: String) {
        pausada
            ? (TextosZona02e.t("core.notificacion.descarga-pausada.titulo"), TextosZona02e.t("core.notificacion.descarga-pausada.cuerpo"))
            : (TextosZona02e.t("core.notificacion.descarga-en-curso.titulo"), TextosZona02e.t("core.notificacion.descarga-en-curso.cuerpo"))
    }

    /// Texto de un aviso agrupado: mismo titular, cuerpo con la cuenta exacta.
    public static func texto(tipo: TipoAvisoBrida, cantidad: Int) -> (titulo: String, cuerpo: String) {
        let total = max(1, cantidad)
        switch tipo {
        case .avisoVigilante:
            return (
                TextosZona02e.t(total == 1 ? "core.notificacion.vigilante.uno" : "core.notificacion.vigilante.varios"),
                TextosZona02e.t(total == 1 ? "core.notificacion.vigilante.cuerpo-uno" : "core.notificacion.vigilante.cuerpo-varios",
                                FormatoNumeros.entero(total))
            )
        case .actualizacionDisponible:
            return (
                TextosZona02e.t(total == 1 ? "core.notificacion.actualizacion.titulo" : "core.notificacion.actualizaciones.titulo"),
                TextosZona02e.t(total == 1 ? "core.notificacion.actualizaciones.cuerpo-uno" : "core.notificacion.actualizaciones.cuerpo-varios", FormatoNumeros.entero(total))
            )
        case .novedadesX:
            return (
                TextosZona02e.t("core.notificacion.novedades-x.titulo"),
                TextosZona02e.t(total == 1 ? "core.notificacion.novedades-x.cuerpo-una" : "core.notificacion.novedades-x.cuerpo-varias", FormatoNumeros.entero(total))
            )
        default:
            return texto(tipo: tipo)
        }
    }

    public static func idSeguro(_ id: String) -> String? {
        guard (1...128).contains(id.count),
              let primero = id.first, let ultimo = id.last,
              esAlfanumerico(primero), esAlfanumerico(ultimo) else { return nil }
        var punto = false
        for escalar in id.unicodeScalars {
            let byte = escalar.value
            if byte == 0x2E {
                if punto { return nil }
                punto = true
            } else if byte == 0x2D {
                punto = false
            } else if esAlfanumerico(Character(escalar)) {
                punto = false
            } else {
                return nil
            }
        }
        return id
    }

    private static func esAlfanumerico(_ caracter: Character) -> Bool {
        guard let byte = caracter.asciiValue else { return false }
        return (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
            || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
    }
}
