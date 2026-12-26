//
//  AsistenteReparacion.swift — DTOs de la reparación (diagnosticar, plan y reparación
//  reversible)
//
//  El catálogo y los planes los fija el backend; la app no inventa acciones ni objetivos.
//  Este contrato solo transporta lo que la hoja necesita enseñar y confirmar: la instancia
//  detectada, los pasos del plan, la comprobación posterior y la vuelta atrás.
//

import Foundation

/// Aviso que publica cada instancia; el vigilante y el centro de avisos lo reutilizan.
public struct AvisoAsistenteReparacion: Codable, Sendable, Equatable {
    public let texto: String
    public let severidad: String
    public let origen: String
    public let accion: String?

    private enum CodingKeys: String, CodingKey { case texto, severidad, origen, accion }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        texto = try c.decodeIfPresent(String.self, forKey: .texto) ?? ""
        severidad = try c.decodeIfPresent(String.self, forKey: .severidad) ?? "aviso"
        origen = try c.decodeIfPresent(String.self, forKey: .origen) ?? "asistente"
        accion = try c.decodeIfPresent(String.self, forKey: .accion)
    }
}

/// Una instancia del catálogo detectada ahora. `id` es el objetivo que entiende el plan.
public struct InstanciaDiagnosticoAsistente: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let codigo: String
    public let titulo: String
    public let severidad: String
    public let causaProbable: String
    public let huella: String
    public let aviso: AvisoAsistenteReparacion?

    private enum CodingKeys: String, CodingKey {
        case id, codigo, titulo, severidad, huella, aviso
        case causaProbable = "causa_probable"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        codigo = try c.decode(String.self, forKey: .codigo)
        titulo = try c.decodeIfPresent(String.self, forKey: .titulo) ?? codigo
        severidad = try c.decodeIfPresent(String.self, forKey: .severidad) ?? "aviso"
        causaProbable = try c.decodeIfPresent(String.self, forKey: .causaProbable) ?? ""
        huella = try c.decodeIfPresent(String.self, forKey: .huella) ?? ""
        aviso = try c.decodeIfPresent(AvisoAsistenteReparacion.self, forKey: .aviso)
    }

    /// `true` si la instancia pide atención (error) frente a un aviso.
    public var esError: Bool { severidad == "error" }
}

/// Entrada del catálogo completo, para la sección de diagnóstico del Asistente.
public struct CatalogoDiagnosticoAsistente: Codable, Sendable, Equatable, Identifiable {
    public let codigo: String
    public let titulo: String
    public let severidad: String
    public let causa: String

    public var id: String { codigo }

    private enum CodingKeys: String, CodingKey { case codigo, titulo, severidad, causa }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codigo = try c.decodeIfPresent(String.self, forKey: .codigo) ?? ""
        titulo = try c.decodeIfPresent(String.self, forKey: .titulo) ?? codigo
        severidad = try c.decodeIfPresent(String.self, forKey: .severidad) ?? "aviso"
        causa = try c.decodeIfPresent(String.self, forKey: .causa) ?? ""
    }
}

public struct ErrorDiagnosticoAsistente: Codable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String

    private enum CodingKeys: String, CodingKey { case codigo, mensaje }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codigo = try c.decodeIfPresent(String.self, forKey: .codigo) ?? "diagnostico"
        mensaje = try c.decodeIfPresent(String.self, forKey: .mensaje) ?? TextosZona02e.t("core.asistente-reparacion.no-pudo-comprobar")
    }
}

public struct RespuestaDiagnosticoAsistente: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let capturado: String?
    public let diagnosticos: [InstanciaDiagnosticoAsistente]
    public let catalogo: [CatalogoDiagnosticoAsistente]
    public let errores: [ErrorDiagnosticoAsistente]
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case estado, capturado, diagnosticos, catalogo, errores, error
        case versionContrato = "version_contrato"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = try c.decodeIfPresent(String.self, forKey: .estado) ?? "ok"
        capturado = try c.decodeIfPresent(String.self, forKey: .capturado)
        diagnosticos = try c.decodeIfPresent([InstanciaDiagnosticoAsistente].self,
                                             forKey: .diagnosticos) ?? []
        catalogo = try c.decodeIfPresent([CatalogoDiagnosticoAsistente].self, forKey: .catalogo) ?? []
        errores = try c.decodeIfPresent([ErrorDiagnosticoAsistente].self, forKey: .errores) ?? []
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}

/// Paso del plan, de la lista de «qué se deshace» o del resultado ya ejecutado.
public struct PasoReparacionAsistente: Codable, Sendable, Equatable, Identifiable {
    public let orden: Int
    public let accion: String
    public let resumen: String?
    public let detalle: String?
    public let ok: Bool?

    public var id: String { "\(orden)-\(accion)" }

    private enum CodingKeys: String, CodingKey { case orden, accion, resumen, detalle, ok }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        orden = try c.decodeIfPresent(Int.self, forKey: .orden) ?? 0
        accion = try c.decodeIfPresent(String.self, forKey: .accion) ?? ""
        resumen = try c.decodeIfPresent(String.self, forKey: .resumen)
        detalle = try c.decodeIfPresent(String.self, forKey: .detalle)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok)
    }

    /// Texto visible: el resumen del plan o el detalle del resultado.
    public var texto: String { resumen ?? detalle ?? accion }
}

public struct RespuestaPlanReparacionAsistente: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let planId: String?
    public let expiraEn: String?
    public let huella: String?
    public let diagnostico: InstanciaDiagnosticoAsistente?
    public let pasos: [PasoReparacionAsistente]
    public let deshace: [PasoReparacionAsistente]
    public let verificacion: String?
    public let reversible: Bool
    public let requiereConfirmacion: Bool
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case estado, huella, diagnostico, pasos, deshace, verificacion, reversible, error
        case versionContrato = "version_contrato"
        case planId = "plan_id"
        case expiraEn = "expira_en"
        case requiereConfirmacion = "requiere_confirmacion"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = try c.decodeIfPresent(String.self, forKey: .estado) ?? "error"
        planId = try c.decodeIfPresent(String.self, forKey: .planId)
        expiraEn = try c.decodeIfPresent(String.self, forKey: .expiraEn)
        huella = try c.decodeIfPresent(String.self, forKey: .huella)
        diagnostico = try c.decodeIfPresent(InstanciaDiagnosticoAsistente.self, forKey: .diagnostico)
        pasos = try c.decodeIfPresent([PasoReparacionAsistente].self, forKey: .pasos) ?? []
        deshace = try c.decodeIfPresent([PasoReparacionAsistente].self, forKey: .deshace) ?? []
        verificacion = try c.decodeIfPresent(String.self, forKey: .verificacion)
        reversible = try c.decodeIfPresent(Bool.self, forKey: .reversible) ?? false
        requiereConfirmacion = try c.decodeIfPresent(Bool.self, forKey: .requiereConfirmacion) ?? false
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }

    /// Solo un plan preparado, reversible y que exija confirmación puede confirmarse.
    /// La app no aplica un plan que el backend no declare reversible o que se ejecute
    /// sin clic: aunque hoy el backend responda siempre `true`, la UI se niega.
    public var esAplicable: Bool {
        estado == "preparado" && !(planId ?? "").isEmpty && !(huella ?? "").isEmpty
            && reversible && requiereConfirmacion
    }
}

public struct VerificacionReparacionAsistente: Codable, Sendable, Equatable {
    public let ok: Bool
    public let detalle: String?

    private enum CodingKeys: String, CodingKey { case ok, detalle }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        detalle = try c.decodeIfPresent(String.self, forKey: .detalle)
    }
}

public struct ReversionReparacionAsistente: Codable, Sendable, Equatable {
    public let aplicada: Bool?
    public let detalle: String?

    private enum CodingKeys: String, CodingKey { case aplicada, detalle }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aplicada = try c.decodeIfPresent(Bool.self, forKey: .aplicada)
        detalle = try c.decodeIfPresent(String.self, forKey: .detalle)
    }
}

public struct DeshacerReparacionAsistente: Codable, Sendable, Equatable {
    public let disponible: Bool
    public let huella: String?
    public let pasos: [PasoReparacionAsistente]

    private enum CodingKeys: String, CodingKey { case disponible, huella, pasos }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        disponible = try c.decodeIfPresent(Bool.self, forKey: .disponible) ?? false
        huella = try c.decodeIfPresent(String.self, forKey: .huella)
        pasos = try c.decodeIfPresent([PasoReparacionAsistente].self, forKey: .pasos) ?? []
    }

    /// La vuelta atrás solo se ofrece si el backend la declaró disponible y trae huella.
    public var sePuedeDeshacer: Bool { disponible && !(huella ?? "").isEmpty }
}

/// Resultado de aplicar o deshacer. También se decodifica cuando `estado == "error"`:
/// así la hoja puede enseñar el motivo, la comprobación fallida y si se revirtió.
public struct RespuestaAplicarReparacionAsistente: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let planId: String?
    public let aplicacionId: String?
    public let diagnostico: InstanciaDiagnosticoAsistente?
    public let pasos: [PasoReparacionAsistente]
    public let verificacion: VerificacionReparacionAsistente?
    public let deshacer: DeshacerReparacionAsistente?
    public let aviso: String?
    public let revertido: Bool?
    public let reversion: ReversionReparacionAsistente?
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case estado, diagnostico, pasos, verificacion, deshacer, aviso, revertido, reversion, error
        case versionContrato = "version_contrato"
        case planId = "plan_id"
        case aplicacionId = "aplicacion_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = try c.decodeIfPresent(String.self, forKey: .estado) ?? "error"
        planId = try c.decodeIfPresent(String.self, forKey: .planId)
        aplicacionId = try c.decodeIfPresent(String.self, forKey: .aplicacionId)
        diagnostico = try c.decodeIfPresent(InstanciaDiagnosticoAsistente.self, forKey: .diagnostico)
        pasos = try c.decodeIfPresent([PasoReparacionAsistente].self, forKey: .pasos) ?? []
        verificacion = try c.decodeIfPresent(VerificacionReparacionAsistente.self, forKey: .verificacion)
        deshacer = try c.decodeIfPresent(DeshacerReparacionAsistente.self, forKey: .deshacer)
        aviso = try c.decodeIfPresent(String.self, forKey: .aviso)
        revertido = try c.decodeIfPresent(Bool.self, forKey: .revertido)
        reversion = try c.decodeIfPresent(ReversionReparacionAsistente.self, forKey: .reversion)
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }

    public var esExito: Bool { estado == "aplicado" || estado == "deshecho" }
    public var esDeshecho: Bool { estado == "deshecho" }

    public var mensajeError: String? {
        if case let .fallo(_, mensaje) = error { return mensaje }
        return nil
    }
}

// MARK: - Identificadores de instancia

/// Réplica exacta de `_clave` del backend (`asistente_reparacion.py`): un tramo de
/// caracteres no permitidos se convierte en un guion, el resultado se recorta a 120
/// y se quitan los guiones de los extremos. La app nunca inventa un id: lo construye
/// con esta misma regla para pedir la instancia exacta que el backend publicó.
public enum IdentificadorInstanciaAsistente {
    /// Caracteres que el backend conserva: ASCII alfanumérico y `. _ : @ -`.
    private static func permitido(_ escalar: Unicode.Scalar) -> Bool {
        switch escalar {
        case "a"..."z", "A"..."Z", "0"..."9": return true
        case ".", "_", ":", "@", "-": return true
        default: return false
        }
    }

    /// `_clave(texto)`: misma salida que el backend para cualquier entrada.
    public static func clave(_ texto: String) -> String {
        var salida = ""
        var enGuion = false
        for escalar in texto.unicodeScalars {
            if permitido(escalar) {
                salida.unicodeScalars.append(escalar)
                enGuion = false
            } else if !enGuion {
                salida.append("-")
                enGuion = true
            }
        }
        let recortado = String(salida.prefix(120))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return recortado.isEmpty ? "x" : recortado
    }

    /// `codigo:clave`, tal como lo publica `_instancia` en el catálogo del backend.
    public static func instancia(codigo: String, clave crudo: String) -> String {
        "\(codigo):\(clave(crudo))"
    }

    /// Instancia de un servicio de `modelos-servicios` (`motor_caido` o
    /// `motor_colgado`).
    public static func servicio(codigo: String = "motor_caido", modelo: String) -> String {
        instancia(codigo: codigo, clave: modelo)
    }

    /// Instancia de una descarga: el backend usa `descarga-<id>` como clave.
    public static func descarga(id: String) -> String {
        instancia(codigo: "descarga_fallida", clave: "descarga-\(id)")
    }
}

// MARK: - Entradas cerradas

public struct ConfirmacionReparacionAsistente: Encodable, Sendable, Equatable {
    public let confirmado: Bool
    public let huella: String
    public let firma: DatosFirmaBrida

    public init(huella: String, firma: DatosFirmaBrida) {
        confirmado = true
        self.huella = huella
        self.firma = firma
    }
}

public struct EntradaAplicarReparacionAsistente: Encodable, Sendable {
    public let versionContrato = 1
    public let confirmacion: ConfirmacionReparacionAsistente

    private enum CodingKeys: String, CodingKey {
        case confirmacion
        case versionContrato = "version_contrato"
    }

    public init(huella: String, firma: DatosFirmaBrida) {
        confirmacion = ConfirmacionReparacionAsistente(huella: huella, firma: firma)
    }

    public func datosJSON() throws -> Data { try JSONEncoder().encode(self) }
}

public struct EntradaDeshacerReparacionAsistente: Encodable, Sendable {
    public let versionContrato = 1
    public let deshacer = true
    public let confirmacion: ConfirmacionReparacionAsistente

    private enum CodingKeys: String, CodingKey {
        case deshacer, confirmacion
        case versionContrato = "version_contrato"
    }

    public init(huella: String, firma: DatosFirmaBrida) {
        confirmacion = ConfirmacionReparacionAsistente(huella: huella, firma: firma)
    }

    public func datosJSON() throws -> Data { try JSONEncoder().encode(self) }
}
