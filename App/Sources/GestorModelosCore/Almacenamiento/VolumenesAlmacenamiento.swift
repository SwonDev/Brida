//
//  VolumenesAlmacenamiento.swift — volúmenes montados y verificación de montaje
//
//  Un volumen se identifica por su UUID o, si es de red y no tiene UUID, por
//  su tipo, host y recurso. El nombre visible no forma parte del identificador.
//
//  Fallo cerrado: que exista una carpeta bajo /Volumes no prueba que el volumen
//  esté montado. Antes de escribir se comprueba que la ruta es un punto de
//  montaje distinto del sistema y que su identificador coincide con el esperado.
//

import Darwin
import Foundation

/// Identificadores compartidos por el backend y la app para volúmenes de red.
///
/// Forma canónica (la misma que compara el backend): `red:<tipo>://<host>[:puerto]/<recurso>`, con el
/// host en minúsculas y, en SMB y AFP, el recurso con los `%XX` decodificados y en minúsculas (esos
/// servidores no distinguen mayúsculas). Nunca lleva usuario, contraseña ni dominio: si el origen es
/// ambiguo (una `@` o `:` fuera de su sitio) se rechaza en vez de adivinar.
public enum IdentificadorVolumen {
    static let sistemasDeArchivosRed: Set<String> = ["smbfs", "nfs", "afpfs", "webdav"]
    private static let recursoSinCaja: Set<String> = ["smbfs", "afpfs"]

    /// `true` si `tipo` (`f_fstypename`) es un sistema de archivos de red.
    public static func esDeRed(tipo: String) -> Bool {
        sistemasDeArchivosRed.contains(tipo.lowercased())
    }

    public static func deRed(tipo: String, origen: String) -> String? {
        let tipoNormalizado = tipo.lowercased()
        guard sistemasDeArchivosRed.contains(tipoNormalizado) else { return nil }
        var fuente = origen
        if tipoNormalizado == "webdav" {
            for esquema in ["https://", "http://"] where fuente.lowercased().hasPrefix(esquema) {
                fuente = "//" + fuente.dropFirst(esquema.count)
            }
        }
        let autoridad: Substring
        let recurso: Substring
        if fuente.hasPrefix("//") {
            let resto = fuente.dropFirst(2)
            guard let barra = resto.firstIndex(of: "/") else { return nil }
            autoridad = resto[..<barra]
            recurso = resto[barra...]
        } else if tipoNormalizado == "nfs", let separador = fuente.range(of: ":/") {
            // NFS monta como `host:/ruta`.
            autoridad = fuente[..<separador.lowerBound]
            recurso = fuente[fuente.index(after: separador.lowerBound)...]
        } else {
            return nil
        }
        guard let host = hostSinCredenciales(autoridad), recurso.count > 1,
              let recursoFinal = recursoNormalizado(recurso, tipo: tipoNormalizado)
        else { return nil }
        return "red:\(tipoNormalizado)://\(host)\(recursoFinal)"
    }

    /// Forma canónica de un identificador ya guardado. Un UUID no cambia; un `red:` antiguo (con el
    /// recurso tal cual) se vuelve a pasar por `deRed`. `nil` si el `red:` no es válido.
    public static func canonico(_ identificador: String) -> String? {
        guard identificador.hasPrefix("red:") else { return identificador }
        let cuerpo = identificador.dropFirst("red:".count)
        guard let separador = cuerpo.range(of: "://") else { return nil }
        let tipo = String(cuerpo[..<separador.lowerBound])
        return deRed(tipo: tipo, origen: "//" + cuerpo[separador.upperBound...])
    }

    /// Compara dos identificadores de volumen: los UUID sin distinguir mayúsculas y los de red por su
    /// forma canónica, así un identificador guardado con la forma antigua sigue casando.
    public static func mismo(_ a: String, _ b: String) -> Bool {
        if a.hasPrefix("red:") || b.hasPrefix("red:") {
            guard let ca = canonico(a), let cb = canonico(b) else { return false }
            return ca == cb
        }
        return a.caseInsensitiveCompare(b) == .orderedSame
    }

    private static func hostSinCredenciales(_ autoridad: Substring) -> String? {
        // `[dominio;][usuario[:clave]@]servidor`: todo lo anterior a la última `@` es userinfo.
        let host = autoridad.lastIndex(of: "@").map { autoridad[autoridad.index(after: $0)...] } ?? autoridad
        guard !host.isEmpty, !host.contains("@"), !host.contains(";"), !host.contains("/") else { return nil }
        let partes = host.split(separator: ":", omittingEmptySubsequences: false)
        switch partes.count {
        case 1:
            break
        case 2:
            guard !partes[0].isEmpty, !partes[1].isEmpty, partes[1].allSatisfy(\.isASCII),
                  partes[1].allSatisfy(\.isNumber), let puerto = Int(partes[1]), (1...65_535).contains(puerto)
            else { return nil }
        default:
            return nil
        }
        return host.lowercased()
    }

    private static func recursoNormalizado(_ recurso: Substring, tipo: String) -> String? {
        guard !contieneAmbiguo(recurso) else { return nil }
        guard recursoSinCaja.contains(tipo) else { return String(recurso) }
        guard let decodificado = String(recurso).removingPercentEncoding,
              !contieneAmbiguo(Substring(decodificado)) else { return nil }
        return decodificado.lowercased()
    }

    private static func contieneAmbiguo(_ texto: Substring) -> Bool {
        texto.contains("@") || texto.contains(":")
    }
}

struct DatosValoresVolumen: Sendable {
    let esDirectorio: Bool?
    let uuid: String?
    let nombre: String?
    let libreBytes: Int64?
    let totalBytes: Int64?
    let formato: String?
    let interno: Bool?
    let expulsable: Bool?
    let extraible: Bool?

    init(esDirectorio: Bool? = nil, uuid: String? = nil, nombre: String? = nil,
         libreBytes: Int64? = nil, totalBytes: Int64? = nil, formato: String? = nil,
         interno: Bool? = nil, expulsable: Bool? = nil, extraible: Bool? = nil) {
        self.esDirectorio = esDirectorio
        self.uuid = uuid
        self.nombre = nombre
        self.libreBytes = libreBytes
        self.totalBytes = totalBytes
        self.formato = formato
        self.interno = interno
        self.expulsable = expulsable
        self.extraible = extraible
    }
}

typealias ProveedorValoresVolumen = @Sendable (URL, Set<URLResourceKey>) throws -> DatosValoresVolumen

/// Un volumen montado tal como lo ve el sistema.
public struct VolumenMontado: Sendable, Equatable, Codable {
    public let uuid: String
    public let nombre: String
    public let ruta: String
    public let libreBytes: Int64
    public let totalBytes: Int64
    public let tipo: String
    public let externo: Bool
    /// Montaje de red cuya sonda no está permitida (copia de prueba o producción antes de usarlo):
    /// está en la tabla pero no se ha comprobado. No es ni accesible ni inaccesible.
    public let sinComprobar: Bool

    public init(uuid: String, nombre: String, ruta: String, libreBytes: Int64,
                totalBytes: Int64, tipo: String, externo: Bool, sinComprobar: Bool = false) {
        self.uuid = uuid
        self.nombre = nombre
        self.ruta = ruta
        self.libreBytes = libreBytes
        self.totalBytes = totalBytes
        self.tipo = tipo
        self.externo = externo
        self.sinComprobar = sinComprobar
    }

    /// Volumen de red (identificador `red:`): no entra en las propuestas automáticas.
    public var esDeRed: Bool { uuid.hasPrefix("red:") }
}

/// Fuente de volúmenes. Las pruebas y el E2E inyectan la suya (`DetectorVolumenes`): aquí no hay ningún
/// montaje sintético ni se lee el número de ranura.
public protocol DetectorVolumenes: Sendable {
    /// Volúmenes montados ahora mismo. Una lista vacía significa «ninguno», no error.
    func montados() -> [VolumenMontado]
}

/// Resultado de comprobar que una ruta es el volumen esperado.
public enum EstadoMontaje: Equatable, Sendable {
    /// La ruta es un punto de montaje con el identificador esperado.
    case montado
    /// La ruta no es un punto de montaje distinto del sistema (carpeta suelta o ausente).
    case noMontado
    /// Hay un volumen montado en la ruta, pero su identificador no coincide.
    case otroVolumen(uuidEncontrado: String)
    /// Es un montaje de red y la política no lo ha sondeado: ni accesible ni inaccesible, sin comprobar.
    case sinComprobar
}

public enum VerificacionMontaje {
    /// Comprueba la ruta antes de cualquier escritura. Es la única puerta: los escritores del almacenamiento
    /// no deben escribir sin pasar por aquí.
    ///
    /// `autorizar` es para los puntos que de verdad *usan* el almacenamiento configurado (resolver su raíz,
    /// escribir en él, abrirlo): autorizan su destino de red para que la sonda pueda ejecutarse. La banda de
    /// condiciones y los listados NO lo pasan: nunca disparan una sonda de red.
    public static func comprobar(ruta: String, uuidEsperado: String,
                                 detector: any DetectorVolumenes,
                                 dispositivoSistema: dev_t? = nil,
                                 acceso: AccesoMontajes = .compartido,
                                 autorizar: Bool = false) -> EstadoMontaje {
        if autorizar { acceso.autorizar(ruta: ruta) }
        let normalizada = URL(fileURLWithPath: ruta).standardizedFileURL.path
        // El volumen de sistema («/») siempre está montado: basta con su identificador.
        if normalizada != "/" {
            // Antes de cualquier `stat`: un montaje de red cuya sonda no está permitida no se toca (queda «sin
            // comprobar») y uno cuyo host no responde se da por no montado sin tocarlo (un `stat` puede no volver).
            switch acceso.estado(deRuta: ruta) {
            case .accesible?: break
            case .sinComprobar?: return .sinComprobar
            case .inaccesible?, nil: return .noMontado
            }
            guard let dispositivoRuta = dispositivo(de: ruta) else { return .noMontado }
            let dispositivoRaiz = dispositivoSistema ?? dispositivo(de: "/")
            // Un directorio normal comparte dispositivo con su volumen de sistema.
            guard let raiz = dispositivoRaiz, dispositivoRuta != raiz else { return .noMontado }
        }
        let resuelta = URL(fileURLWithPath: normalizada).resolvingSymlinksInPath().path
        guard let volumen = detector.montados().first(where: {
            let montaje = URL(fileURLWithPath: $0.ruta).standardizedFileURL.path
            return montaje == normalizada || montaje == resuelta
        }) else { return .noMontado }
        return IdentificadorVolumen.mismo(volumen.uuid, uuidEsperado) ? .montado : .otroVolumen(uuidEncontrado: volumen.uuid)
    }

    private static func dispositivo(de ruta: String) -> dev_t? {
        var info = stat()
        guard stat(ruta, &info) == 0 else { return nil }
        return info.st_dev
    }
}

/// Volúmenes de `/` y `/Volumes/*` a partir de la tabla de montajes (`getfsstat(MNT_NOWAIT)`), no de
/// listar `/Volumes`. Un montaje de red solo se incluye si su host responde, y sus cifras salen de la tabla:
/// sobre él no se llama a `statfs` ni a `resourceValues`. Los locales se leen con Foundation.
public struct DetectorVolumenesSistema: DetectorVolumenes, Sendable {
    public let raiz: URL
    private let leerValores: ProveedorValoresVolumen
    private let acceso: AccesoMontajes

    public init(raiz: URL = URL(fileURLWithPath: "/Volumes", isDirectory: true),
                acceso: AccesoMontajes = .compartido) {
        self.raiz = raiz
        self.acceso = acceso
        self.leerValores = { url, claves in
            let valores = try url.resourceValues(forKeys: claves)
            return DatosValoresVolumen(
                esDirectorio: valores.isDirectory,
                uuid: valores.volumeUUIDString,
                nombre: valores.volumeName,
                libreBytes: valores.volumeAvailableCapacity.map { Int64($0) },
                totalBytes: valores.volumeTotalCapacity.map { Int64($0) },
                formato: valores.volumeLocalizedFormatDescription,
                interno: valores.volumeIsInternal,
                expulsable: valores.volumeIsEjectable,
                extraible: valores.volumeIsRemovable)
        }
    }

    init(raiz: URL, leerValores: @escaping ProveedorValoresVolumen, acceso: AccesoMontajes) {
        self.raiz = raiz
        self.leerValores = leerValores
        self.acceso = acceso
    }

    public func montados() -> [VolumenMontado] {
        let claves: Set<URLResourceKey> = [
            .isDirectoryKey, .volumeUUIDStringKey, .volumeNameKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey, .volumeLocalizedFormatDescriptionKey,
            .volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
        ]
        let carpeta = raiz.standardizedFileURL.path
        var vistos = Set<String>()
        let reales = acceso.entradas().compactMap { entrada -> VolumenMontado? in
            let punto = entrada.puntoMontaje
            // El disco interno es «/»; lo demás, lo que cuelga directamente de `/Volumes` y se puede navegar.
            let candidato = punto == "/"
                || (entrada.navegable && (punto as NSString).deletingLastPathComponent == carpeta)
            guard candidato, vistos.insert(punto).inserted else { return nil }
            let nombreRuta = punto == "/" ? "/" : (punto as NSString).lastPathComponent
            if entrada.esDeRed {
                // En red manda siempre `red:`, aunque el sistema invente un UUID para el montaje.
                guard let deRed = IdentificadorVolumen.deRed(tipo: entrada.tipo, origen: entrada.origen)
                else { return nil }
                switch acceso.estado(entrada) {
                case .inaccesible:
                    // El host no responde: el montaje está en la tabla pero no se puede usar.
                    return nil
                case .sinComprobar:
                    // Sin tocar el host: se lista para poder elegirlo o usarlo, marcado como no comprobado.
                    return VolumenMontado(uuid: deRed, nombre: nombreRuta, ruta: punto,
                                          libreBytes: entrada.libreBytes, totalBytes: entrada.totalBytes,
                                          tipo: entrada.tipo, externo: true, sinComprobar: true)
                case .accesible:
                    return VolumenMontado(uuid: deRed, nombre: nombreRuta, ruta: punto,
                                          libreBytes: entrada.libreBytes, totalBytes: entrada.totalBytes,
                                          tipo: entrada.tipo, externo: true)
                }
            }
            let url = URL(fileURLWithPath: punto, isDirectory: true)
            guard let valores = try? leerValores(url, claves), valores.esDirectorio == true,
                  let uuid = Self.uuidReal(valores.uuid) else { return nil }
            let externo = (valores.interno == false) || (valores.expulsable ?? false) || (valores.extraible ?? false)
            return VolumenMontado(
                uuid: uuid,
                nombre: valores.nombre ?? nombreRuta,
                ruta: punto,
                libreBytes: valores.libreBytes ?? 0,
                totalBytes: valores.totalBytes ?? 0,
                tipo: valores.formato ?? entrada.tipo,
                externo: externo)
        }
        return reales.sorted {
            $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending
        }
    }

    private static func uuidReal(_ valor: String?) -> String? {
        guard let valor, !valor.isEmpty else { return nil }
        let compacto = valor.replacingOccurrences(of: "-", with: "")
        return compacto.contains(where: { $0 != "0" }) ? valor : nil
    }
}

/// Copia una cadena C de un campo de tamaño fijo (`f_mntonname`…) sin salir de sus bytes: corta en el
/// primer cero y, si no lo hay, se queda en el final del campo.
func leerCadenaCString<T>(_ valor: inout T) -> String {
    withUnsafeBytes(of: &valor) { bytes in
        let utiles = bytes.prefix { $0 != 0 }
        return String(decoding: utiles, as: UTF8.self)
    }
}
