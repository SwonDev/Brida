//
//  ErrorLegible.swift — causa visible en español y detalle técnico aparte
//
//  Ninguna pantalla pinta un error en crudo: `DecodingError`, rutas de
//  `codingPath`, dominios de `NSError` o «código de salida» se traducen a una
//  causa clara y el texto original solo viaja en «Copiar diagnóstico»
//  (`DiagnosticoBrida`, que además redacta rutas y claves). Los mensajes
//  humanos del gestor de modelos pasan tal cual.
//

import Foundation
import GestorModelosCore

enum ErrorLegible {
    /// Lo que ve la persona (`causa`) y lo que se copia al diagnóstico (`detalle`).
    struct Presentacion: Sendable, Equatable {
        let causa: String
        let detalle: String?
    }

    static var causaFormato: String {
        TextosZona02a.t("zona02a.errorlegibleswift.006")
    }
    static var causaSalida: String { TextosZona02a.t("zona02a.errorlegibleswift.007") }
    static var causaGenerica: String { TextosZona02a.t("zona02a.errorlegibleswift.001") }

    // MARK: Errores tipados

    /// Causa visible de un error; `respaldo` sustituye a la genérica cuando no hay nada mejor.
    static func presentar(_ error: Error, respaldo: String = causaGenerica) -> Presentacion {
        let tecnico = detalleTecnico(error)
        return Presentacion(causa: causa(de: error, respaldo: respaldo), detalle: tecnico)
    }

    static func causa(_ error: Error, respaldo: String = causaGenerica) -> String {
        causa(de: error, respaldo: respaldo)
    }

    /// La causa para seguir una frase («No se guardó la copia: no queda espacio…»).
    static func causaEnFrase(_ error: Error) -> String {
        let texto = causa(error)
        return texto.prefix(1).lowercased() + texto.dropFirst()
    }

    /// Texto técnico completo para el diagnóstico (nunca para la vista).
    static func detalleTecnico(_ error: Error) -> String {
        switch error {
        case let backend as ErrorBackend:
            switch backend {
            case let .fallo(codigo, mensaje): return "fallo(\(codigo)): \(mensaje)"
            case let .datosNoValidos(mensaje): return mensaje
            case .confirmacionInvalida: return "confirmacionInvalida"
            }
        case let catalogo as ErrorCatalogo:
            switch catalogo {
            case let .cuenta(mensaje), let .noDisponible(mensaje), let .datosInvalidos(mensaje):
                return mensaje
            case let .fallo(codigo, mensaje): return "fallo(\(codigo)): \(mensaje)"
            case let .limite(reintentarEn, mensaje):
                return TextosZona02a.t("zona02a.errorlegibleswift.008", String(describing: (reintentarEn.map(String.init) ?? TextosZona02a.t("zona02a.errorlegibleswift.026"))), String(describing: (mensaje)))
            }
        default:
            return String(describing: error)
        }
    }

    private static func causa(de error: Error, respaldo: String) -> String {
        switch error {
        case let backend as ErrorBackend:
            switch backend {
            case let .fallo(_, mensaje): return legible(mensaje, respaldo: respaldo)
            case let .datosNoValidos(mensaje): return legible(mensaje, respaldo: respaldo)
            case .confirmacionInvalida: return TextosZona02a.t("zona02a.errorlegibleswift.002")
            }
        case let catalogo as ErrorCatalogo:
            switch catalogo {
            case let .cuenta(mensaje), let .noDisponible(mensaje),
                 let .fallo(_, mensaje), let .datosInvalidos(mensaje), let .limite(_, mensaje):
                return legible(mensaje, respaldo: respaldo)
            }
        case let runner as RunnerError:
            return causa(runner)
        case is DecodingError, is EncodingError:
            return causaFormato
        case let url as URLError:
            return causa(url)
        case let cocoa as CocoaError:
            return causa(cocoa)
        case is CancellationError:
            return TextosZona02a.t("zona02a.errorlegibleswift.003")
        default:
            if let localizado = (error as? LocalizedError)?.errorDescription,
               !localizado.isEmpty, !esTecnico(localizado) {
                return localizado
            }
            return respaldo
        }
    }

    /// Se dejó de leer porque la persona cambió de pantalla: no es un fallo y no hay nada que contar.
    static func esCancelacion(_ error: Error) -> Bool {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return true }
        if case RunnerError.cancelado = error { return true }
        return false
    }

    private static func causa(_ runner: RunnerError) -> String {
        switch runner {
        case .tiempoAgotado: return TextosZona02a.t("zona02a.errorlegibleswift.004")
        case .cancelado: return TextosZona02a.t("zona02a.errorlegibleswift.005")
        case .contratoInvalido, .falloContrato: return causaFormato
        case .procesoNoDisponible: return TextosZona02a.t("zona02a.errorlegibleswift.009")
        case .codigoSalida: return causaSalida
        case .salidaExcesiva: return TextosZona02a.t("zona02a.errorlegibleswift.010")
        case .modoSeguro: return TextosZona02a.t("zona02a.errorlegibleswift.011")
        case .ordenDenegada, .ordenDesconocida, .stdinNoPermitido, .stdinExcesivo, .stdinNoEsJSON:
            return TextosZona02a.t("zona02a.errorlegibleswift.012")
        }
    }

    private static func causa(_ url: URLError) -> String {
        switch url.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return TextosZona02a.t("zona02a.errorlegibleswift.013")
        case .timedOut:
            return TextosZona02a.t("zona02a.errorlegibleswift.014")
        case .cancelled:
            return TextosZona02a.t("zona02a.errorlegibleswift.025")
        default:
            return TextosZona02a.t("zona02a.errorlegibleswift.015")
        }
    }

    private static func causa(_ cocoa: CocoaError) -> String {
        switch cocoa.code {
        case .fileNoSuchFile, .fileReadNoSuchFile:
            return TextosZona02a.t("zona02a.errorlegibleswift.016")
        case .fileReadNoPermission, .fileWriteNoPermission:
            return TextosZona02a.t("zona02a.errorlegibleswift.017")
        case .fileWriteOutOfSpace:
            return TextosZona02a.t("zona02a.errorlegibleswift.018")
        case .fileWriteVolumeReadOnly:
            return TextosZona02a.t("zona02a.errorlegibleswift.019")
        case .fileReadCorruptFile, .propertyListReadCorrupt, .coderReadCorrupt:
            return TextosZona02a.t("zona02a.errorlegibleswift.020")
        default:
            return cocoa.isFileError ? TextosZona02a.t("zona02a.errorlegibleswift.021") : causaGenerica
        }
    }

    // MARK: Textos ya convertidos

    /// Para textos que llegan ya formados (fases `.error(String)` y similares).
    /// Si el texto es técnico, la causa es clara y el original pasa a `detalle`.
    static func presentar(texto: String, respaldo: String = causaGenerica) -> Presentacion {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard esTecnico(limpio) else { return Presentacion(causa: limpio, detalle: nil) }
        return Presentacion(causa: causaDeTextoTecnico(limpio, respaldo: respaldo), detalle: limpio)
    }

    /// El mensaje si es legible; si es técnico, una causa clara equivalente.
    static func legible(_ texto: String, respaldo: String = causaGenerica) -> String {
        presentar(texto: texto, respaldo: respaldo).causa
    }

    /// Causa visible de un error del backend según su código. Los fallos de confirmación y de firma
    /// no se muestran con su mensaje técnico («firma», «clave», «huella»): la persona ve qué hacer.
    /// Son dos textos distintos: «confirmacion» significa que la operación cambió desde la preparación;
    /// «firma» significa que esta copia de la app no pudo autorizarla.
    static func legible(codigo: String, mensaje: String) -> String {
        switch codigo {
        case "confirmacion":
            TextosZona02a.t("zona02a.errorlegibleswift.022")
        case "firma":
            TextosZona02a.t("zona02a.errorlegibleswift.023")
        default:
            legible(mensaje)
        }
    }

    /// Causa visible de un fallo de descarga según el proveedor y el detalle del paso del backend. Un 403 de
    /// Hugging Face es una licencia por aceptar, no un fallo de red: se dice así. Solo con origen «hf»: el
    /// mismo 403 de otro proveedor (p. ej. Civitai) no se atribuye a la licencia de Hugging Face. nil si no
    /// hay causa conocida para ese origen y ese detalle.
    static func causaDeDescarga(paso: String?, origen: String?) -> String? {
        guard origen?.lowercased() == "hf", let paso, paso.contains("(403)") else { return nil }
        return causaLicenciaHF
    }

    static var causaLicenciaHF: String {
        TextosZona02a.t("zona02a.errorlegibleswift.024")
    }

    private static func causaDeTextoTecnico(_ texto: String, respaldo: String) -> String {
        if marcasDeFormato.contains(where: { texto.contains($0) }) { return causaFormato }
        if texto.localizedCaseInsensitiveContains("código de salida")
            || texto.localizedCaseInsensitiveContains("exit code") { return causaSalida }
        return respaldo
    }

    /// `true` si el texto es volcado técnico y no una frase para la persona.
    static func esTecnico(_ texto: String) -> Bool {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return false }
        if marcasDeFormato.contains(where: { limpio.contains($0) }) { return true }
        if marcasTecnicas.contains(where: { limpio.localizedCaseInsensitiveContains($0) }) { return true }
        // Volcado de un caso de enum: «typeMismatch(…», «fallo(codigo: …».
        return limpio.range(of: #"^[a-z][A-Za-z0-9]*\("#, options: .regularExpression) != nil
    }

    private static let marcasDeFormato = [
        "DecodingError", "EncodingError", "typeMismatch", "keyNotFound", "valueNotFound",
        "dataCorrupted", "codingPath", "CodingKeys", "Debug description", "debugDescription",
        "JSON text", "Unexpected character", "The data couldn’t be read", "The data couldn't be read",
        "is not valid JSON",
    ]

    private static let marcasTecnicas = [
        "Error Domain=", "NSCocoaErrorDomain", "NSURLErrorDomain", "NSOSStatusErrorDomain",
        "OSStatus", "underlyingError", "Swift.", "GestorModelosCore.", "Foundation.",
        "Context(", "Optional(", "ErrorBackend", "ErrorCatalogo", "RunnerError",
        "código de salida", "exit code", "Traceback", "stack trace",
        "The operation couldn’t be completed", "The operation couldn't be completed",
    ]
}
