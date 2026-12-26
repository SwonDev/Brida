//
//  FusionadorPerfil.swift — cambiar las claves de Brida en un perfil que el harness también escribe
//
//  Codex guarda en su perfil los proyectos de confianza, y Hermes y OpenClaw sus propios ajustes. Al cambiar de
//  modelo o de puerto se sustituyen solo las claves de Brida; el resto del archivo se queda como está.
//

import Foundation

enum FusionadorPerfil {
    /// `anterior` y `nuevo` son dos perfiles completos escritos por Brida; `actual`, lo que hay en el disco.
    /// Con `respetandoEdiciones`, una clave de Brida que ya no vale lo que ella puso no se sustituye.
    static func cambiar(
        _ actual: String, de anterior: String, a nuevo: String, archivo: String, respetandoEdiciones: Bool
    ) throws -> String {
        do {
            var documento = try abrir(actual, archivo: archivo)
            let antes = try abrir(anterior, archivo: archivo).valores()
            let despues = try abrir(nuevo, archivo: archivo).valores()
            func antesValia(_ ruta: [String]) -> ValorJSONC? { antes.first { $0.ruta == ruta }?.valor }

            for campo in despues {
                let vigente = try documento.valor(en: campo.ruta)
                guard vigente != campo.valor else { continue }
                if respetandoEdiciones {
                    let previo = antesValia(campo.ruta)
                    guard previo != campo.valor else { continue }
                    guard vigente == previo else { throw ErrorConfiguracionArchivoPerfil.perfilModificado }
                }
                try documento.poner(campo.valor, en: campo.ruta)
            }
            for campo in antes where !despues.contains(where: { $0.ruta == campo.ruta }) {
                guard let vigente = try documento.valor(en: campo.ruta),
                      !respetandoEdiciones || vigente == campo.valor else { continue }
                try documento.quitar(campo.ruta)
            }
            return documento.texto
        } catch is ErrorFusionJSONC {
            throw ErrorConfiguracionArchivoPerfil.perfilModificado
        }
    }

    private static func abrir(_ texto: String, archivo: String) throws -> any DocumentoPerfil {
        switch URL(filePath: archivo).pathExtension {
        case "toml": DocumentoPorLineas(texto, formato: .toml)
        case "yaml", "yml": DocumentoPorLineas(texto, formato: .yaml)
        case "json": DocumentoJSON(texto: texto)
        default: throw ErrorConfiguracionArchivoPerfil.estadoNoValido
        }
    }
}

private protocol DocumentoPerfil {
    var texto: String { get }
    /// Las claves con valor, en el orden del archivo. Una lista cuenta como un solo valor.
    func valores() throws -> [CampoJSONC]
    mutating func poner(_ valor: ValorJSONC, en ruta: [String]) throws
    mutating func quitar(_ ruta: [String]) throws
}

private extension DocumentoPerfil {
    func valor(en ruta: [String]) throws -> ValorJSONC? { try valores().first { $0.ruta == ruta }?.valor }
}

private struct DocumentoJSON: DocumentoPerfil {
    var texto: String

    func valores() throws -> [CampoJSONC] {
        guard let raiz = try? JSONSerialization.jsonObject(with: Data(texto.utf8), options: .json5Allowed),
              case let .objeto(claves)? = ValorJSONC(json: raiz) else { throw ErrorFusionJSONC.documentoNoValido }
        return Self.hojas(claves, en: [])
    }

    mutating func poner(_ valor: ValorJSONC, en ruta: [String]) throws {
        if try self.valor(en: ruta) != nil { try quitar(ruta) }
        let fusion = try FusionadorJSONC.fusionar(original: Data(texto.utf8), campos: [CampoJSONC(ruta: ruta, valor: valor)])
        texto = String(decoding: fusion.contenido, as: UTF8.self)
    }

    mutating func quitar(_ ruta: [String]) throws {
        guard let vigente = try valor(en: ruta) else { return }
        let retirada = try FusionadorJSONC.retirar(original: Data(texto.utf8), campos: [CampoJSONC(ruta: ruta, valor: vigente)])
        texto = String(decoding: retirada.contenido, as: UTF8.self)
    }

    private static func hojas(_ claves: [String: ValorJSONC], en ruta: [String]) -> [CampoJSONC] {
        claves.sorted { $0.key < $1.key }.flatMap { clave, valor in
            if case let .objeto(hijas) = valor { return hojas(hijas, en: ruta + [clave]) }
            return [CampoJSONC(ruta: ruta + [clave], valor: valor)]
        }
    }
}

/// TOML con tablas y YAML de dos niveles, que es lo que Brida escribe. Lo demás del archivo se conserva línea a
/// línea sin interpretarlo; un valor de varias líneas se trata entero y nunca coincide con uno de Brida.
private struct DocumentoPorLineas: DocumentoPerfil {
    enum Formato { case toml, yaml }

    private struct Entrada {
        let ruta: [String]
        var lineas: Range<Int>
        var valor: ValorJSONC
        var sufijo: String = ""
    }

    private struct Seccion {
        var ultimaLinea: Int
        var sangria = ""
        /// `clave: valor` en YAML: no hay dónde colgar claves sin rehacer lo que ya dice.
        var enUnaLinea = false
    }

    private let formato: Formato
    private var lineas: [String]
    private var entradas: [Entrada] = []
    private var secciones: [String: Seccion] = [:]

    var texto: String { lineas.joined(separator: "\n") }

    init(_ texto: String, formato: Formato) {
        self.formato = formato
        lineas = texto.components(separatedBy: "\n")
        analizar()
    }

    func valores() -> [CampoJSONC] { entradas.map { CampoJSONC(ruta: $0.ruta, valor: $0.valor) } }

    mutating func poner(_ valor: ValorJSONC, en ruta: [String]) throws {
        guard let clave = ruta.last, let escrito = valor.enUnaLinea else { throw ErrorFusionJSONC.documentoNoValido }
        let nombre = ruta.dropLast().joined(separator: ".")
        let pareja = formato == .toml ? "\(clave) = \(escrito)" : "\(clave): \(escrito)"
        if let entrada = entradas.last(where: { $0.ruta == ruta }) {
            let sufijo = entrada.lineas.count == 1 ? entrada.sufijo : ""
            lineas.replaceSubrange(entrada.lineas, with: [(secciones[nombre]?.sangria ?? "") + pareja + sufijo])
        } else if let seccion = secciones[nombre] {
            guard !seccion.enUnaLinea else { throw ErrorFusionJSONC.rutaIntermediaNoEsObjeto([nombre]) }
            let sangria = formato == .yaml && seccion.sangria.isEmpty ? "  " : seccion.sangria
            lineas.insert(sangria + pareja, at: seccion.ultimaLinea + 1)
        } else {
            while lineas.last?.isEmpty == true { lineas.removeLast() }
            lineas += formato == .toml ? ["", "[\(nombre)]", pareja, ""] : ["", "\(nombre):", "  \(pareja)", ""]
        }
        analizar()
    }

    mutating func quitar(_ ruta: [String]) {
        guard let entrada = entradas.last(where: { $0.ruta == ruta }) else { return }
        lineas.removeSubrange(entrada.lineas)
        analizar()
    }

    private mutating func analizar() {
        entradas = []
        secciones = formato == .toml ? ["": Seccion(ultimaLinea: -1)] : [:]
        switch formato {
        case .toml: analizarTOML()
        case .yaml: analizarYAML()
        }
    }

    private mutating func analizarTOML() {
        var seccion = ""
        var lector = LectorValorTOML()
        for (indice, linea) in lineas.enumerated() {
            if lector.abierto {
                _ = lector.leer(linea)
                ampliarUltima(hasta: indice, seccion: seccion)
                continue
            }
            let limpia = linea.trimmingCharacters(in: .whitespaces)
            guard let primera = limpia.first, primera != "#" else { continue }
            if primera == "[" {
                let cabecera = lector.leer(limpia).trimmingCharacters(in: .whitespaces)
                lector = LectorValorTOML()
                seccion = cabecera.hasPrefix("[[") ? cabecera : String(cabecera.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespaces)
                secciones[seccion] = Seccion(ultimaLinea: indice)
                continue
            }
            guard let igual = limpia.firstIndex(of: "=") else { continue }
            let clave = limpia[..<igual].trimmingCharacters(in: .whitespaces)
            let valor = lector.leer(String(limpia[limpia.index(after: igual)...]))
            anotar((seccion.isEmpty ? [] : [seccion]) + [clave], valor, linea: indice, seccion: seccion,
                   sufijo: lector.sufijo)
        }
    }

    private mutating func analizarYAML() {
        var seccion: String?
        for (indice, linea) in lineas.enumerated() {
            let limpia = linea.trimmingCharacters(in: .whitespaces)
            guard let primera = limpia.first, primera != "#" else { continue }
            let sangria = String(linea.prefix { $0 == " " })
            let pareja = Self.parejaYAML(limpia)
            if sangria.isEmpty {
                seccion = pareja?.clave
                if let pareja { secciones[pareja.clave] = Seccion(ultimaLinea: indice, enUnaLinea: !pareja.valor.isEmpty) }
                continue
            }
            guard let actual = seccion, var datos = secciones[actual] else { continue }
            if datos.sangria.isEmpty { datos.sangria = sangria }
            datos.ultimaLinea = indice
            secciones[actual] = datos
            if sangria == datos.sangria, let pareja {
                anotar([actual, pareja.clave], pareja.valor, linea: indice, seccion: actual, sufijo: pareja.sufijo)
            } else {
                ampliarUltima(hasta: indice, seccion: actual)
            }
        }
    }

    private mutating func anotar(_ ruta: [String], _ valor: String, linea: Int, seccion: String, sufijo: String = "") {
        entradas.append(Entrada(ruta: ruta, lineas: linea..<(linea + 1), valor: ValorJSONC(escrito: valor), sufijo: sufijo))
        secciones[seccion]?.ultimaLinea = linea
    }

    private mutating func ampliarUltima(hasta indice: Int, seccion: String) {
        guard var ultima = entradas.popLast() else { return }
        ultima.lineas = ultima.lineas.lowerBound..<(indice + 1)
        ultima.valor = .arreglo(lineas[ultima.lineas].map(ValorJSONC.cadena))
        ultima.sufijo = ""
        entradas.append(ultima)
        secciones[seccion]?.ultimaLinea = indice
    }

    /// `clave: valor` y lo que sigue al valor en la línea (el comentario del final).
    private static func parejaYAML(_ linea: String) -> (clave: String, valor: String, sufijo: String)? {
        guard linea.first.map({ $0.isLetter || $0 == "_" }) == true, let corte = linea.firstIndex(of: ":") else { return nil }
        let resto = linea[linea.index(after: corte)...]
        guard resto.isEmpty || resto.first == " " else { return nil }
        var valor = resto.trimmingCharacters(in: .whitespaces)
        if valor.hasPrefix("#") { valor = "" }
        if let comilla = valor.first, comilla == "\"" || comilla == "'" {
            if let cierre = cierreEscalarYAML(valor, comilla: comilla) {
                let despues = String(valor[cierre...])
                let resto = despues.trimmingCharacters(in: .whitespaces)
                if resto.isEmpty || resto.hasPrefix("#") {
                    return (String(linea[..<corte]), String(valor[..<cierre]), despues)
                }
            }
            return (String(linea[..<corte]), valor, "")
        }
        // Una almohadilla pegada al texto es parte del valor; el comentario lleva un espacio delante.
        if let comentario = valor.range(of: "[ \t]+#", options: .regularExpression) {
            return (String(linea[..<corte]), String(valor[..<comentario.lowerBound]), String(valor[comentario.lowerBound...]))
        }
        return (String(linea[..<corte]), valor, "")
    }

    /// Índice justo después de la comilla que cierra un escalar de YAML, con sus escapes.
    private static func cierreEscalarYAML(_ valor: String, comilla: Character) -> String.Index? {
        var indice = valor.index(after: valor.startIndex)
        while indice < valor.endIndex {
            let caracter = valor[indice]
            if comilla == "\"" && caracter == "\\" {
                indice = valor.index(after: indice)
                guard indice < valor.endIndex else { return nil }
                indice = valor.index(after: indice)
                continue
            }
            if caracter == comilla {
                let siguiente = valor.index(after: indice)
                if comilla == "'" && siguiente < valor.endIndex && valor[siguiente] == "'" {
                    indice = valor.index(after: siguiente)
                    continue
                }
                return siguiente
            }
            indice = valor.index(after: indice)
        }
        return nil
    }
}

/// Lee un valor TOML por líneas: quita el comentario y sabe si sigue en la siguiente.
private struct LectorValorTOML {
    private var delimitador: String?
    private var profundidad = 0
    private(set) var sufijo = ""

    var abierto: Bool { delimitador != nil || profundidad > 0 }

    mutating func leer(_ linea: String) -> String {
        sufijo = ""
        var resto = Substring(linea)
        var valor = ""
        while let caracter = resto.first {
            if let cierre = delimitador {
                if caracter == "\\", cierre.hasPrefix("\"") {
                    valor += resto.prefix(2)
                    resto = resto.dropFirst(2)
                    continue
                }
                if resto.hasPrefix(cierre) {
                    valor += cierre
                    resto = resto.dropFirst(cierre.count)
                    delimitador = nil
                    continue
                }
            } else if caracter == "#" {
                let espacios = String(valor.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
                sufijo = espacios + String(resto)
                break
            } else if let apertura = ["\"\"\"", "'''", "\"", "'"].first(where: resto.hasPrefix) {
                valor += apertura
                resto = resto.dropFirst(apertura.count)
                delimitador = apertura
                continue
            } else if caracter == "[" || caracter == "{" {
                profundidad += 1
            } else if caracter == "]" || caracter == "}" {
                profundidad -= 1
            }
            valor.append(caracter)
            resto = resto.dropFirst()
        }
        if delimitador?.count == 1 { delimitador = nil }
        return valor.trimmingCharacters(in: .whitespaces)
    }
}

private extension ValorJSONC {
    init?(json: Any) {
        switch json {
        case let numero as NSNumber where CFGetTypeID(numero) == CFBooleanGetTypeID(): self = .booleano(numero.boolValue)
        case let numero as NSNumber: self = Int(exactly: numero.doubleValue).map(Self.entero) ?? .numero(numero.doubleValue)
        case let texto as String: self = .cadena(texto)
        case is NSNull: self = .nulo
        case let lista as [Any]: self = .arreglo(lista.compactMap(ValorJSONC.init(json:)))
        case let objeto as [String: Any]: self = .objeto(objeto.compactMapValues(ValorJSONC.init(json:)))
        default: return nil
        }
    }

    /// Un valor de una línea de TOML o YAML. Lo que no es JSON es un texto sin comillas o con comillas simples.
    init(escrito: String) {
        if let json = try? JSONSerialization.jsonObject(with: Data(escrito.utf8), options: .fragmentsAllowed),
           let valor = ValorJSONC(json: json) {
            self = valor
        } else if escrito.count >= 2, escrito.hasPrefix("'"), escrito.hasSuffix("'") {
            self = .cadena(escrito.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'"))
        } else {
            self = .cadena(escrito)
        }
    }

    /// Escrito en JSON, que para textos, números, lógicos y listas también es TOML y YAML.
    var enUnaLinea: String? {
        switch self {
        case .objeto, .nulo: nil
        case let .arreglo(valores): valores.contains { $0.enUnaLinea == nil } ? nil
            : "[" + valores.compactMap(\.enUnaLinea).joined(separator: ", ") + "]"
        case let .cadena(texto): ConstructorPerfilHarness.cadenaEntrecomillada(texto)
        case let .numero(numero): String(numero)
        case let .entero(numero): String(numero)
        case let .booleano(valor): valor ? "true" : "false"
        }
    }
}
