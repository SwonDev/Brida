//
//  Frescura.swift — marca de captura del backend y cálculo de obsolescencia
//
//  La frescura nunca se inventa: se toma de `capturado` del backend o de la
//  fecha del archivo local permitido. No hay temporizadores: el estado se
//  recalcula cuando la vista entra, vuelve la ventana o se pulsa «Actualizar».
//

import Foundation

/// Tipo de lectura declarado: cada cifra sabe si es viva, archivo o última ejecución.
public enum TipoLectura: String, Sendable, Equatable {
    case lecturaViva = "lectura viva"
    case archivoGuardado = "archivo guardado"
    case ultimaEjecucion = "última ejecución"

    public var etiqueta: String {
        switch self {
        case .lecturaViva: TextosZona02e.t("core.lectura.lecturaViva")
        case .archivoGuardado: TextosZona02e.t("core.lectura.archivoGuardado")
        case .ultimaEjecucion: TextosZona02e.t("core.lectura.ultimaEjecucion")
        }
    }
}

/// Procedencia y antigüedad de un dato. `capturado` es la hora del productor, no de la app.
/// `nil` significa «antigüedad desconocida»: una fecha vacía o malformada nunca se
/// convierte en «ahora».
public struct MarcaFrescura: Sendable, Equatable {
    public let capturado: Date?
    public let fuente: String
    public let tipo: TipoLectura

    public init(capturado: Date?, fuente: String, tipo: TipoLectura) {
        self.capturado = capturado
        self.fuente = fuente
        self.tipo = tipo
    }

    /// Umbral: una instantánea con más de 15 min de antigüedad es obsoleta.
    public static let umbralObsolecia: TimeInterval = 15 * 60

    /// Una antigüedad desconocida no puede garantizar frescura: cuenta como obsoleta.
    public func esObsoleta(ahora: Date = Date(), plazo: TimeInterval = Self.umbralObsolecia) -> Bool {
        guard let capturado else { return true }
        return ahora.timeIntervalSince(capturado) > plazo
    }

    public static var textoAntiguedadDesconocida: String {
        TextosBrida.texto("frescura.desconocida", respaldo: "antigüedad desconocida")
    }

    /// Marca a partir del texto del productor; si no se puede interpretar, queda sin fecha.
    public static func desde(texto: String?, fuente: String, tipo: TipoLectura) -> MarcaFrescura {
        MarcaFrescura(capturado: parsear(texto), fuente: fuente, tipo: tipo)
    }

    /// Texto para la UI: sin jerga de archivos ni de contrato, solo cuánto hace.
    public func resumen(ahora: Date = Date()) -> String {
        guard let capturado else {
            return tipo == .ultimaEjecucion
                ? TextosBrida.texto("frescura.ejecucion.desconocida", respaldo: "Última ejecución con antigüedad desconocida")
                : TextosBrida.texto("frescura.desconocida.titulo", respaldo: "Antigüedad desconocida")
        }
        let hace = Self.antiguedad(capturado, ahora: ahora)
        switch tipo {
        case .lecturaViva, .archivoGuardado:
            return TextosBrida.texto("frescura.actualizado", respaldo: "Actualizado %@", causa: hace)
        case .ultimaEjecucion:
            return TextosBrida.texto("frescura.ejecucion", respaldo: "Última ejecución %@", causa: hace)
        }
    }

    /// Frase del aviso de datos antiguos: «Datos capturados a las 07:32 (hace 10 h)».
    public func frasePendiente(
        ahora: Date = Date(),
        calendario: Calendar = .current,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        guard let capturado else {
            return FormatoNumeros.textoCatalogo("frescura.sin-captura",
                                                respaldo: "No consta cuándo se capturaron estos datos.", locale: locale)
        }
        let hora = FormatoNumeros.hora(capturado, locale: locale, zonaHoraria: calendario.timeZone)
        let hace = Self.antiguedad(capturado, ahora: ahora, locale: locale)
        if calendario.isDate(capturado, inSameDayAs: ahora) {
            let plantilla = FormatoNumeros.textoCatalogo("frescura.capturado-hoy",
                                                       respaldo: "Datos de las %1$@ (%2$@).",
                                                       locale: locale)
            return String(format: plantilla, locale: locale,
                          arguments: [hora as NSString, hace as NSString])
        }
        if let ayer = calendario.date(byAdding: .day, value: -1, to: ahora),
           calendario.isDate(capturado, inSameDayAs: ayer) {
            let plantilla = FormatoNumeros.textoCatalogo("frescura.capturado-ayer",
                                                       respaldo: "Datos de ayer a las %1$@ (%2$@).", locale: locale)
            return String(format: plantilla, locale: locale, arguments: [hora as NSString, hace as NSString])
        }
        let fecha = FormatoNumeros.fecha(capturado, locale: locale, zonaHoraria: calendario.timeZone)
        let plantilla = FormatoNumeros.textoCatalogo("frescura.capturado-fecha",
                                                   respaldo: "Datos del %1$@ (%2$@).", locale: locale)
        return String(format: plantilla, locale: locale, arguments: [fecha as NSString, hace as NSString])
    }

    /// Frescura de un grupo de cifras: «Disco · hace 3 h» o «Servicios · antigüedad desconocida».
    public func etiqueta(_ nombre: String, ahora: Date = Date()) -> String {
        let hace = capturado.map { Self.antiguedad($0, ahora: ahora) } ?? Self.textoAntiguedadDesconocida
        return "\(nombre) · \(hace)"
    }

    /// «ahora», «hace 12 min», «hace 10 h», «hace 3 días»: pasa a horas a partir de 90 min
    /// y a días a partir de 48 h.
    public static func antiguedad(
        _ fecha: Date, ahora: Date = Date(), locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        let minutos = max(0, Int(ahora.timeIntervalSince(fecha) / 60))
        switch minutos {
        case 0: return FormatoNumeros.textoCatalogo("frescura.ahora", respaldo: "ahora", locale: locale)
        case 1..<90: return hace("frescura.hace-minutos", "hace %@ min", minutos, locale)
        case 90..<(48 * 60):
            return hace("frescura.hace-horas", "hace %@ h", Int((Double(minutos) / 60).rounded()), locale)
        default: return hace("frescura.hace-dias", "hace %@ días", minutos / (24 * 60), locale)
        }
    }

    private static func hace(_ clave: String, _ respaldo: String, _ cantidad: Int, _ locale: Locale) -> String {
        String(format: FormatoNumeros.textoCatalogo(clave, respaldo: respaldo, locale: locale),
               locale: locale, arguments: [String(cantidad) as NSString])
    }

    /// Primer instante admisible de una marca. Los productores que no tienen
    /// reloj escriben 0 (1970-01-01); tratarlo como fecha real mostraba «hace
    /// 20782 días». Cualquier marca anterior se trata como antigüedad desconocida.
    public static let primeraMarcaAdmisible = Date(timeIntervalSince1970: 946_684_800) // 2000-01-01T00:00:00Z

    /// ISO-8601 con o sin fracciones y con `Z` o desplazamiento; `nil` nunca se inventa.
    public static func parsear(_ texto: String?) -> Date? {
        guard let texto else { return nil }
        if let fecha = LectorFechas.iso(texto) { return fecha >= primeraMarcaAdmisible ? fecha : nil }
        let formato = ISO8601DateFormatter()
        formato.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fecha = formato.date(from: texto)
            ?? {
                formato.formatOptions = .withInternetDateTime
                return formato.date(from: texto)
            }()
        guard let fecha, fecha >= primeraMarcaAdmisible else { return nil }
        return fecha
    }
}
