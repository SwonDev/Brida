//
//  AdjuntosAsistente.swift — selección de adjuntos del Asistente.
//
//  Solo selecciona y valida tipo, tamaño y cantidad; el contenido lo lee
//  `LectorAdjuntosAsistente` al enviar la consulta. Entrega metadatos al contrato
//  del caso: `{id, tipo, nombre, bytes}`, con ID opaco y sin ruta. La fuente queda
//  separada de los metadatos y se abre con ámbito de seguridad.
//  No hay ninguna escritura en archivos ni en temporales.
//

import Foundation

/// Los cinco tipos que admite el selector, con el vocabulario.
public enum TipoAdjuntoAsistente: String, CaseIterable, Sendable, Equatable {
    case texto, log, configuracion, captura
    case informeCierre = "informe_cierre"

    public var etiqueta: String {
        switch self {
        case .texto: TextosZona02e.t("core.adjuntos-asistente.texto")
        case .log: "Log"
        case .configuracion: TextosZona02e.t("core.adjuntos-asistente.configuracion")
        case .informeCierre: TextosZona02e.t("core.adjuntos-asistente.informe-pdf")
        case .captura: TextosZona02e.t("core.adjuntos-asistente.captura")
        }
    }

    private static let extensiones: [String: TipoAdjuntoAsistente] = {
        var mapa: [String: TipoAdjuntoAsistente] = [:]
        for ext in "txt md markdown csv".split(separator: " ") { mapa[String(ext)] = .texto }
        for ext in "log out err trace crash ips hang".split(separator: " ") { mapa[String(ext)] = .log }
        for ext in "json yaml yml toml plist conf config ini env xml".split(separator: " ") { mapa[String(ext)] = .configuracion }
        mapa["pdf"] = .informeCierre
        for ext in "png jpg jpeg heic tif tiff gif webp bmp".split(separator: " ") { mapa[String(ext)] = .captura }
        return mapa
    }()

    /// Allowlist por extensión: el lector comprueba el contenido; aquí solo se
    /// evita aceptar un tipo que no sabrá abrir.
    public static func desde(extension ext: String) -> TipoAdjuntoAsistente? {
        extensiones[ext.lowercased()]
    }

    public static var extensionesAdmitidas: [String] { Array(extensiones.keys) }
}

/// Límites visibles antes de adjuntar; más estrictos que el tope de 20 del
/// contrato para que el compositor no crezca sin control.
public struct LimitesAdjuntosAsistente: Sendable, Equatable {
    public let maxArchivos, maxBytesArchivo, maxBytesTotal: Int
    public static let predeterminados = LimitesAdjuntosAsistente(
        maxArchivos: 8, maxBytesArchivo: 32 * 1024 * 1024, maxBytesTotal: 96 * 1024 * 1024)

    public func resumen(locale: Locale = IdiomaApp.localeActiva) -> String {
        String(format: TextosBrida.texto("asistente.adjuntos.limite",
                                         respaldo: "Up to %@ files · %@ each · %@ in total"),
               locale: locale,
               arguments: ["\(maxArchivos)",
                           FormatoNumeros.bytes(maxBytesArchivo, locale: locale),
                           FormatoNumeros.bytes(maxBytesTotal, locale: locale)])
    }
}

/// Rechazo con su causa en español; nunca repite la ruta, solo el nombre visible.
public struct ErrorAdjuntoAsistente: Error, Equatable, Sendable {
    public let mensaje: String
    public static var cancelado: ErrorAdjuntoAsistente { ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.seleccion-cancelada-no-anadio-nada")) }
}

/// De dónde sale el contenido. Los metadatos del caso no incluyen esta fuente.
public enum FuenteAdjunto: Sendable, Equatable {
    case archivo(URL)
    case pegado(Data)
}

/// Adjunto validado: metadatos para el caso y la fuente para el lector.
public struct AdjuntoAsistente: Identifiable, Sendable, Equatable {
    public let id: String
    public let tipo: TipoAdjuntoAsistente
    public let nombre: String
    public let bytes: Int
    public let fuente: FuenteAdjunto?

    public var metadatosCaso: AdjuntoCasoAsistente {
        AdjuntoCasoAsistente(id: id, tipo: tipo.rawValue, nombre: nombre, bytes: bytes)
    }
}

/// Forma exacta de `adjunto` en el contrato: cuatro campos, ninguno con ruta.
public struct AdjuntoCasoAsistente: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let tipo: String
    public let nombre: String
    public let bytes: Int
}

/// Estado de la selección: valor puro, sin ventanas, que la vista guarda con
/// `@State` y las pruebas ejercitan directamente.
public struct EstadoAdjuntosAsistente: Sendable, Equatable {
    public let limites: LimitesAdjuntosAsistente
    public private(set) var adjuntos: [AdjuntoAsistente] = []
    public private(set) var errores: [ErrorAdjuntoAsistente] = []
    public private(set) var cancelado = false

    public init(limites: LimitesAdjuntosAsistente = .predeterminados) { self.limites = limites }

    public var bytesTotales: Int { adjuntos.reduce(0) { $0 + $1.bytes } }
    public var metadatosCaso: [AdjuntoCasoAsistente] { adjuntos.map(\.metadatosCaso) }

    /// Añade varios archivos y conserva los que pasan; los rechazos se
    /// acumulan para explicarlos juntos, sin descartar el resto del lote.
    public mutating func agregar(archivos: [URL]) {
        limpiarAviso()
        for url in archivos {
            do { try validar(url) } catch { errores.append(rechazo(error)) }
        }
    }

    /// El portapapeles ya trae el texto: aquí solo se valida su tamaño y se
    /// guarda como adjunto. No se analiza ni se redacta.
    public mutating func pegar(texto: String) {
        limpiarAviso()
        let datos = Data(texto.utf8)
        do {
            guard !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !datos.isEmpty else {
                throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.portapapeles-no-tiene-texto-ni-archivos"))
            }
            guard datos.count <= limites.maxBytesArchivo else {
                throw ErrorAdjuntoAsistente(mensaje:
                    TextosZona02e.t("core.adjuntos-asistente.texto-pegado-supera-maximo", FormatoNumeros.bytes(limites.maxBytesArchivo)))
            }
            try anadir(AdjuntoAsistente(id: Self.nuevoID(), tipo: .texto, nombre: TextosZona02e.t("core.adjuntos-asistente.texto-pegado-txt"),
                                        bytes: datos.count, fuente: .pegado(datos)))
        } catch { errores = [rechazo(error)] }
    }

    /// Cancelar el panel no toca la selección previa ni produce un error.
    public mutating func cancelar() { errores = []; cancelado = true }
    public mutating func quitar(id: String) { limpiarAviso(); adjuntos.removeAll { $0.id == id } }
    public mutating func limpiarAviso() { errores = []; cancelado = false }

    private mutating func validar(_ url: URL) throws {
        let nombre = String(url.lastPathComponent.prefix(120))
        guard !nombre.isEmpty, !nombre.contains(".."), !nombre.contains("://"),
              !nombre.contains("/"), !nombre.contains("\\") else {
            throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.no-es-nombre-archivo-valido", nombre))
        }
        guard let tipo = TipoAdjuntoAsistente.desde(extension: url.pathExtension) else {
            throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.no-es-tipo-admitido-texto-log", nombre))
        }
        let abierto = url.startAccessingSecurityScopedResource()
        defer { if abierto { url.stopAccessingSecurityScopedResource() } }
        guard let atributos = try? FileManager.default.attributesOfItem(atPath: url.path),
              let clase = atributos[.type] as? FileAttributeType else {
            throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.no-es-archivo", nombre))
        }
        guard clase != .typeSymbolicLink else {
            throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.es-enlace-simbolico-no-sigue", nombre))
        }
        guard clase == .typeRegular else { throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.no-es-archivo", nombre)) }
        let bytes = (atributos[.size] as? NSNumber)?.intValue ?? 0
        guard bytes > 0 else { throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.esta-vacio", nombre)) }
        guard bytes <= limites.maxBytesArchivo else {
            throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.ocupa-maximo-por-archivo-es", nombre, FormatoNumeros.bytes(bytes), FormatoNumeros.bytes(limites.maxBytesArchivo)))
        }
        try anadir(AdjuntoAsistente(id: Self.nuevoID(), tipo: tipo, nombre: nombre,
                                    bytes: bytes, fuente: .archivo(url)))
    }

    /// El tope de cantidad y de suma se aplica en un solo sitio, también al texto pegado.
    private mutating func anadir(_ adjunto: AdjuntoAsistente) throws {
        guard adjuntos.count < limites.maxArchivos else {
            throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.ya-hay-adjuntos-maximo-quita-uno", limites.maxArchivos))
        }
        let total = bytesTotales + adjunto.bytes
        guard total <= limites.maxBytesTotal else {
            throw ErrorAdjuntoAsistente(mensaje: TextosZona02e.t("core.adjuntos-asistente.seleccion-sumaria-maximo-total-es", FormatoNumeros.bytes(total), FormatoNumeros.bytes(limites.maxBytesTotal)))
        }
        adjuntos.append(adjunto)
    }

    private func rechazo(_ error: Error) -> ErrorAdjuntoAsistente {
        (error as? ErrorAdjuntoAsistente) ?? .init(mensaje: TextosZona02e.t("core.adjuntos-asistente.no-pudo-abrir-seleccion-intentalo-nuevo"))
    }

    private static func nuevoID() -> String {
        "ad_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16)
    }
}
