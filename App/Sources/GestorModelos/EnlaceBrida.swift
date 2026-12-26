//
//  EnlaceBrida.swift — parser puro de enlaces brida://
//
//  Rutas cerradas:
//    brida://seccion/<id>        → sección existente del armazón
//    brida://modelo/<id>         → ficha del modelo en el inventario
//    brida://lora/<id>           → Estudio de imagen donde vive la LoRA
//    brida://generacion/<job>    → ficha de la generación (?tipo=imagen|…)
//    brida://chat/<uuid>         → conversación del Asistente
//    brida://buscar?q=…          → búsqueda por significado
//    brida://comando/<id>        → acción existente de ComandosBrida
//    brida://avisos              → la lista de avisos, abierta
//    brida://trabajar?…          → «Trabajar» con modelo, carpeta y encargo escritos, sin empezar; o ?sesion=<uuid>
//    brida://arreglar/<id>       → la hoja que diagnostica y arregla ese problema; aplicar pide confirmación
//
//  El esquema es fijo, el host es la ruta, los ids usan el mismo formato que
//  el inventario (slugs en minúsculas) y los parámetros son cerrados. Toda
//  entrada no válida devuelve un error con motivo: nada tiene efecto lateral.
//

import Foundation
import GestorModelosCore

/// Destino validado de un enlace brida:// (enum puro, sin efectos).
nonisolated
enum DestinoEnlaceBrida: Equatable, Sendable {
    case seccion(Seccion)
    case controlUI(seccion: Seccion, consulta: String?, pestana: String?)
    case modelo(id: String)
    case lora(id: String)
    case generacion(id: String, tipo: String?)
    case chat(id: String)
    case buscar(consulta: String)
    case comando(id: String)
    case avisos
    case arreglar(instancia: String)
    case trabajar(modelo: String?, carpeta: String?, encargo: String)
    case sesionTrabajar(UUID)
    case tareasTrabajar
}

/// Motivo por el que un enlace se rechaza. `motivo` es el texto visible.
nonisolated
enum ErrorEnlaceBrida: Error, Equatable, Sendable, CustomStringConvertible {
    case vacio
    case longitudExcedida
    case esquemaInvalido
    case hostInvalido
    case rutaInvalida
    case idInvalido(String)
    case seccionDesconocida(String)
    case parametroDesconocido(String)
    case parametroRepetido(String)
    case consultaObligatoriaFalta
    case consultaInvalida
    case formatoQueryInvalido
    case fragmentoNoPermitido
    case pestanaInvalida(String)
    case tipoInvalido(String)
    case comandoNoPermitido(String)

    var motivo: String {
        switch self {
        case .vacio:
            return TextosZona02a.t("zona02a.enlacebridaswift.001")
        case .longitudExcedida:
            return TextosZona02a.t("zona02a.enlacebridaswift.002")
        case .esquemaInvalido:
            return TextosZona02a.t("zona02a.enlacebridaswift.015")
        case .hostInvalido:
            return TextosZona02a.t("zona02a.enlacebridaswift.003")
        case .rutaInvalida:
            return TextosZona02a.t("zona02a.enlacebridaswift.004")
        case .idInvalido:
            return TextosZona02a.t("zona02a.enlacebridaswift.014")
        case .seccionDesconocida(let id):
            return TextosZona02a.t("zona02a.enlacebridaswift.005")
        case .parametroDesconocido(let nombre):
            return TextosZona02a.t("zona02a.enlacebridaswift.006", String(describing: (nombre)))
        case .parametroRepetido(let nombre):
            return TextosZona02a.t("zona02a.enlacebridaswift.007", String(describing: (nombre)))
        case .consultaObligatoriaFalta:
            return TextosZona02a.t("zona02a.enlacebridaswift.016")
        case .consultaInvalida:
            return TextosZona02a.t("zona02a.enlacebridaswift.008")
        case .formatoQueryInvalido:
            return TextosZona02a.t("zona02a.enlacebridaswift.009")
        case .fragmentoNoPermitido:
            return TextosZona02a.t("zona02a.enlacebridaswift.017")
        case .pestanaInvalida(let pestana):
            return TextosZona02a.t("zona02a.enlacebridaswift.010", String(describing: (pestana)))
        case .tipoInvalido(let tipo):
            return tipo.isEmpty
                ? TextosZona02a.t("zona02a.enlacebridaswift.011")
                : TextosZona02a.t("zona02a.enlacebridaswift.012", String(describing: (tipo)))
        case .comandoNoPermitido(let comando):
            return TextosZona02a.t("zona02a.enlacebridaswift.013", String(describing: (comando)))
        }
    }

    var description: String { motivo }
}

/// Parser puro de enlaces brida://. Sin efectos, sin estado, sin red: toda
/// entrada devuelve un `Result` y nada más.
@MainActor
enum EnlaceBrida {
    /// Longitud máxima del enlace completo (caracteres).
    nonisolated static let longitudMaxima = 2048

    /// Longitud máxima del id de modelo o sección (caracteres).
    nonisolated static let longitudIdMaxima = 128

    /// Esquema fijo aceptado (la comparación es insensible a mayúsculas).
    nonisolated static let esquemaEsperado = "brida"

    /// Decodifica un enlace. Nunca lanza: toda entrada devuelve un Result.
    static func parsear(
        _ texto: String, anteriores: NombresAnteriores = .deEstaApp
    ) -> Result<DestinoEnlaceBrida, ErrorEnlaceBrida> {
        guard !texto.isEmpty else { return .failure(.vacio) }
        guard texto.count <= longitudMaxima else { return .failure(.longitudExcedida) }

        guard let separador = texto.range(of: "://") else { return .failure(.esquemaInvalido) }
        let esquema = String(texto[..<separador.lowerBound])
        guard esquema.caseInsensitiveCompare(esquemaEsperado) == .orderedSame else {
            return .failure(.esquemaInvalido)
        }
        let resto = String(texto[separador.upperBound...])

        // El esquema no solo se valida: el resto no admite fragmentos.
        guard !resto.contains("#") else { return .failure(.fragmentoNoPermitido) }

        // Separa host/ruta y query.
        let hostYRuta: String
        let query: String?
        if let qI = resto.firstIndex(of: "?") {
            hostYRuta = String(resto[..<qI])
            query = String(resto[resto.index(after: qI)...])
        } else {
            hostYRuta = resto
            query = nil
        }

        // Separa host y ruta.
        let host: String
        let ruta: String
        if let barra = hostYRuta.firstIndex(of: "/") {
            host = String(hostYRuta[..<barra])
            ruta = String(hostYRuta[barra...])
        } else {
            host = hostYRuta
            ruta = ""
        }

        // Host cerrado: los de la cabecera de este archivo.
        let hostMinuscula = host.lowercased()
        guard !host.isEmpty, !host.contains("@"), !host.contains(":"),
              hostMinuscula == "seccion" || hostMinuscula == "modelo"
                || hostMinuscula == "lora" || hostMinuscula == "generacion"
                || hostMinuscula == "chat" || hostMinuscula == "buscar"
                || hostMinuscula == "comando" || hostMinuscula == "avisos"
                || hostMinuscula == "arreglar" || hostMinuscula == EnlaceTrabajar.host
        else {
            return .failure(.hostInvalido)
        }

        switch hostMinuscula {
        case "buscar":
            // Sin ruta: solo la query.
            guard ruta.isEmpty else { return .failure(.rutaInvalida) }
            guard let query, !query.isEmpty else { return .failure(.consultaObligatoriaFalta) }
            return parsearQuery(query)
        case "avisos":
            guard ruta.isEmpty else { return .failure(.rutaInvalida) }
            return query == nil ? .success(.avisos) : .failure(.formatoQueryInvalido)
        case EnlaceTrabajar.host:
            guard ruta.isEmpty else { return .failure(.rutaInvalida) }
            return parsearTrabajar(query)
        case "arreglar":
            guard ruta.hasPrefix("/") else { return .failure(.rutaInvalida) }
            guard query == nil else { return .failure(.formatoQueryInvalido) }
            let instancia = String(ruta.dropFirst())
            return DestinoAviso.instanciaValida(instancia)
                ? .success(.arreglar(instancia: instancia)) : .failure(.idInvalido(instancia))
        case "seccion":
            // Ruta: un solo segmento, sin barra inicial/final ni subdivisiones.
            guard ruta.hasPrefix("/") else { return .failure(.rutaInvalida) }
            let destinoId = String(ruta.dropFirst())
            guard !destinoId.contains("/") else { return .failure(.rutaInvalida) }
            guard case .success(.seccion(let seccion)) = parsearId(anteriores.seccionVigente(destinoId), hostMinuscula: "seccion") else {
                return parsearId(anteriores.seccionVigente(destinoId), hostMinuscula: "seccion")
            }
            guard let query else { return .success(.seccion(seccion)) }
            return parsearControlUI(query, seccion: seccion)
        case "modelo":
            guard ruta.hasPrefix("/") else { return .failure(.rutaInvalida) }
            let id = String(ruta.dropFirst())
            guard !id.contains("/") else { return .failure(.rutaInvalida) }
            if let query {
                if let nombre = primerNombreDeParametro(query) {
                    return .failure(.parametroDesconocido(nombre))
                }
                return .failure(.formatoQueryInvalido)
            }
            return parsearId(id, hostMinuscula: hostMinuscula)
        case "lora", "generacion", "chat":
            guard ruta.hasPrefix("/") else { return .failure(.rutaInvalida) }
            let bruto = String(ruta.dropFirst())
            guard !bruto.isEmpty, !bruto.contains("/") else { return .failure(.rutaInvalida) }
            let id: String
            switch decodificar(bruto) {
            case .success(let texto): id = texto
            case .failure(let error): return .failure(error)
            }
            guard formatoIdOpaqueValido(id) else { return .failure(.idInvalido(id)) }
            if hostMinuscula == "generacion" {
                return parsearGeneracion(id: id, query: query)
            }
            if let query {
                if let nombre = primerNombreDeParametro(query) {
                    return .failure(.parametroDesconocido(nombre))
                }
                return .failure(.formatoQueryInvalido)
            }
            return .success(hostMinuscula == "lora" ? .lora(id: id) : .chat(id: id))
        case "comando":
            guard ruta.hasPrefix("/") else { return .failure(.rutaInvalida) }
            let id = String(ruta.dropFirst())
            guard !id.isEmpty, !id.contains("/") else { return .failure(.rutaInvalida) }
            if let query {
                if let nombre = primerNombreDeParametro(query) {
                    return .failure(.parametroDesconocido(nombre))
                }
                return .failure(.formatoQueryInvalido)
            }
            guard id.count <= longitudIdMaxima,
                  id.unicodeScalars.allSatisfy({
                      let valor = $0.value
                      return (0x61...0x7A).contains(valor) || (0x30...0x39).contains(valor)
                          || valor == 0x2E || valor == 0x2D || valor == 0x5F
                  }),
                  comandoUI(id: id) != nil else {
                return .failure(.comandoNoPermitido(id))
            }
            return .success(.comando(id: id))
        default:
            return .failure(.hostInvalido)
        }
    }

    // MARK: ids

    /// Valida un identificador con el mismo formato que el inventario:
    /// minúsculas, letras, dígitos, puntos y guiones, sin puntos dobles
    /// ni puntuación al inicio o al final (máx. 128 caracteres).
    static func formatoIdValido(_ id: String) -> Bool {
        guard (1...longitudIdMaxima).contains(id.count) else { return false }
        guard let first = id.first, let last = id.last else { return false }
        guard esAlfanumericoMinusculas(first.asciiValue), esAlfanumericoMinusculas(last.asciiValue) else { return false }
        var dosPuntos = false
        for ch in id.unicodeScalars {
            let b = ch.value
            if b == 0x2E { // '.'
                if dosPuntos { return false }
                dosPuntos = true
            } else if b == 0x2D { // '-'
                dosPuntos = false
            } else if b <= 0x7F && esAlfanumericoMinusculas(UInt8(b)) {
                dosPuntos = false
            } else {
                return false
            }
        }
        return true
    }

    private static func esAlfanumericoMinusculas(_ byte: UInt8?) -> Bool {
        guard let byte else { return false }
        return (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
    }

    /// Id opaco de LoRA, generación o chat ya percent-decodificado. Admite
    /// espacios internos (las LoRA reales los usan), pero no controles, bidi
    /// ni extremos en blanco. Nada de este id se usa como ruta de archivo.
    static func formatoIdOpaqueValido(_ id: String) -> Bool {
        guard (1...256).contains(id.count) else { return false }
        guard id == id.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !id.unicodeScalars.contains { escalar in
            switch escalar.value {
            case 0x0000...0x001F, 0x007F...0x009F,
                 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x206F:
                return true
            default:
                return false
            }
        }
    }

    /// `brida://generacion/<job>` con `?tipo=` cerrado a las pestañas reales.
    private static func parsearGeneracion(
        id: String, query: String?
    ) -> Result<DestinoEnlaceBrida, ErrorEnlaceBrida> {
        guard let query else { return .success(.generacion(id: id, tipo: nil)) }
        let pares: [(String, String)]
        switch parametros(query) {
        case .success(let lista): pares = lista
        case .failure(let error): return .failure(error)
        }
        var tipo: String?
        for (nombre, valor) in pares {
            guard nombre == "tipo" else { return .failure(.parametroDesconocido(nombre)) }
            guard tipo == nil else { return .failure(.parametroRepetido(nombre)) }
            guard tipoGeneracionValido(valor) else { return .failure(.tipoInvalido(valor)) }
            tipo = valor
        }
        guard let tipo else { return .failure(.tipoInvalido("")) }
        return .success(.generacion(id: id, tipo: tipo))
    }

    /// Tipos que la Galería sabe abrir; «papelera» no es un tipo de generación.
    private static func tipoGeneracionValido(_ valor: String) -> Bool {
        ["imagen", "video", "voz", "audio_voz", "musica", "3d"].contains(valor)
    }

    private static func parsearId(_ id: String, hostMinuscula: String) -> Result<DestinoEnlaceBrida, ErrorEnlaceBrida> {
        guard formatoIdValido(id) else { return .failure(.idInvalido(id)) }
        switch hostMinuscula {
        case "seccion":
            guard let seccion = Seccion.todasPorId[id] else { return .failure(.seccionDesconocida(id)) }
            return .success(.seccion(seccion))
        case "modelo":
            return .success(.modelo(id: id))
        default:
            return .failure(.hostInvalido)
        }
    }

    // MARK: trabajar

    private static func parsearTrabajar(_ query: String?) -> Result<DestinoEnlaceBrida, ErrorEnlaceBrida> {
        guard Seccion.todasPorId["trabajar"] != nil else { return .failure(.seccionDesconocida("trabajar")) }
        return leerTrabajar(query)
    }

    /// Lo que trae el enlace, sin mirar si esta copia de Brida lleva su terminal. La carpeta es una ruta completa; si vale o no, lo
    /// dice la pantalla.
    static func leerTrabajar(_ query: String?) -> Result<DestinoEnlaceBrida, ErrorEnlaceBrida> {
        var datos: [String: String] = [:]
        if let query {
            switch parametros(query, saltosEn: EnlaceTrabajar.encargo) {
            case .success(let pares):
                for (nombre, valor) in pares {
                    guard [EnlaceTrabajar.sesion, EnlaceTrabajar.modelo, EnlaceTrabajar.carpeta, EnlaceTrabajar.encargo].contains(nombre) else {
                        return .failure(.parametroDesconocido(nombre))
                    }
                    guard datos.updateValue(valor, forKey: nombre) == nil else { return .failure(.parametroRepetido(nombre)) }
                }
            case .failure(let error): return .failure(error)
            }
        }
        if let sesion = datos[EnlaceTrabajar.sesion] {
            if datos.count == 1, sesion == EnlaceTrabajar.tareas { return .success(.tareasTrabajar) }
            guard datos.count == 1, let id = UUID(uuidString: sesion) else { return .failure(.idInvalido(sesion)) }
            return .success(.sesionTrabajar(id))
        }
        if let modelo = datos[EnlaceTrabajar.modelo], !formatoIdOpaqueValido(modelo) { return .failure(.idInvalido(modelo)) }
        if let carpeta = datos[EnlaceTrabajar.carpeta], !carpeta.hasPrefix("/") { return .failure(.rutaInvalida) }
        return .success(.trabajar(modelo: datos[EnlaceTrabajar.modelo], carpeta: datos[EnlaceTrabajar.carpeta],
                                  encargo: datos[EnlaceTrabajar.encargo] ?? ""))
    }

    // MARK: buscar

    private static let seccionesConFiltro: Set<String> = [
        "inventario", "recomendados", "hf", "civitai",
    ]

    private static func parsearControlUI(
        _ query: String, seccion: Seccion
    ) -> Result<DestinoEnlaceBrida, ErrorEnlaceBrida> {
        let pares: [(String, String)]
        switch parametros(query) {
        case .success(let lista): pares = lista
        case .failure(let error): return .failure(error)
        }
        var consulta: String?
        var pestana: String?
        for (nombre, valor) in pares {
            switch nombre {
            case "generacion":
                // Enlace profundo a una generación de la Galería (id del trabajo).
                guard seccion.id == "galeria" else { return .failure(.parametroDesconocido(nombre)) }
                guard consulta == nil else { return .failure(.parametroRepetido(nombre)) }
                guard EnlaceGeneracionBrida.idValido(valor) else { return .failure(.idInvalido(valor)) }
                consulta = ReferenciaControlGaleria.consulta(jobId: valor)
            case "motor":
                // Ficha de un motor concreto en la lista de Motores.
                guard seccion.id == "motores" else { return .failure(.parametroDesconocido(nombre)) }
                guard consulta == nil else { return .failure(.parametroRepetido(nombre)) }
                guard formatoIdValido(valor) else { return .failure(.idInvalido(valor)) }
                consulta = valor
                pestana = pestana ?? ModoVistaMotores.lista.rawValue
            case "q":
                guard seccionesConFiltro.contains(seccion.id) else {
                    return .failure(.parametroDesconocido(nombre))
                }
                guard consulta == nil else { return .failure(.parametroRepetido(nombre)) }
                let limpia = valor.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !limpia.isEmpty, limpia.count <= 160 else { return .failure(.consultaInvalida) }
                consulta = limpia
            case "pestana":
                guard pestana == nil else { return .failure(.parametroRepetido(nombre)) }
                guard comandoUI(id: "pestana.\(seccion.id).\(valor)") != nil else {
                    return .failure(.pestanaInvalida(valor))
                }
                pestana = valor
            default:
                return .failure(.parametroDesconocido(nombre))
            }
        }
        return .success(.controlUI(seccion: seccion, consulta: consulta, pestana: pestana))
    }

    private static func parsearQuery(_ query: String) -> Result<DestinoEnlaceBrida, ErrorEnlaceBrida> {
        let pares: [(String, String)]
        switch parametros(query) {
        case .success(let lista): pares = lista
        case .failure(let error): return .failure(error)
        }
        var encontrados: String?
        for (nombre, valor) in pares {
            guard nombre == "q" else { return .failure(.parametroDesconocido(nombre)) }
            if encontrados != nil { return .failure(.parametroRepetido("q")) }
            encontrados = valor
        }
        guard let consulta = encontrados else { return .failure(.consultaObligatoriaFalta) }
        let limpia = consulta.trimmingCharacters(in: .whitespaces)
        guard !limpia.isEmpty else { return .failure(.consultaInvalida) }
        if limpia.unicodeScalars.contains(where: { $0.value < 0x20 }) {
            return .failure(.consultaInvalida)
        }
        return .success(.buscar(consulta: limpia))
    }

    /// Parsea los parámetros clave=valor de la query. `saltosEn`: el que puede llevar varias líneas.
    private static func parametros(_ query: String, saltosEn conSaltos: String? = nil) -> Result<[(String, String)], ErrorEnlaceBrida> {
        var resultado: [(String, String)] = []
        for parte in query.split(separator: "&", omittingEmptySubsequences: false) {
            let textoParte = String(parte)
            guard let igual = textoParte.firstIndex(of: "=") else {
                return .failure(.formatoQueryInvalido)
            }
            let nombre = String(textoParte[..<igual])
            let valorBruto = String(textoParte[textoParte.index(after: igual)...])
            guard !nombre.isEmpty,
                  nombre.allSatisfy({ let b = $0.asciiValue ?? 0; return (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z")) || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z")) || (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9")) || b == 0x5F || b == 0x2D })
            else {
                return .failure(.formatoQueryInvalido)
            }
            // Un nombre con mayúsculas se reconoce como parámetro no permitido.
            guard nombre == nombre.lowercased() else { return .failure(.parametroDesconocido(nombre)) }
            let decoded: String
            switch decodificar(valorBruto) {
            case .success(let texto): decoded = texto
            case .failure(let error): return .failure(error)
            }
            guard !tieneControlOFormatoBidi(nombre == conSaltos ? decoded.replacing("\n", with: "") : decoded) else {
                return .failure(.consultaInvalida)
            }
            resultado.append((nombre, decoded))
        }
        return .success(resultado)
    }

    private static func tieneControlOFormatoBidi(_ texto: String) -> Bool {
        texto.unicodeScalars.contains { escalar in
            switch escalar.value {
            case 0x0000...0x001F, 0x007F...0x009F,
                 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x206F:
                return true
            default:
                return false
            }
        }
    }

    /// Decodifica (%XX) y valida UTF-8. No lanza ni lee estado ajeno.
    private static func decodificar(_ bruto: String) -> Result<String, ErrorEnlaceBrida> {
        let bytes = Array(bruto.utf8)
        var salida: [UInt8] = []
        salida.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == UInt8(ascii: "%") {
                guard i + 2 < bytes.count else { return .failure(.formatoQueryInvalido) }
                guard let hi = hexDigito(bytes[i + 1]), let lo = hexDigito(bytes[i + 2]) else {
                    return .failure(.formatoQueryInvalido)
                }
                salida.append((hi << 4) | lo)
                i += 3
            } else {
                salida.append(b)
                i += 1
            }
        }
        guard let texto = String(bytes: salida, encoding: .utf8) else {
            return .failure(.formatoQueryInvalido)
        }
        return .success(texto)
    }

    private static func hexDigito(_ b: UInt8) -> UInt8? {
        switch b {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return b - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return b - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return b - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    /// Nombre del primer parámetro, solo para el motivo de rechazo.
    private static func primerNombreDeParametro(_ query: String) -> String? {
        if let igual = query.firstIndex(of: "=") {
            let nombre = String(query[..<igual])
            return nombre.isEmpty ? nil : nombre
        }
        let nombre = String(query.prefix(while: { $0 != "&" && $0 != "#" }))
        return nombre.isEmpty ? nil : nombre
    }
}
