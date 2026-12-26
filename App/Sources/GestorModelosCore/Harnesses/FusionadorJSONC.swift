//
//  FusionadorJSONC.swift — añade perfiles sin reescribir la configuración ajena
//

import Foundation

public enum ValorJSONC: Sendable, Equatable, Codable {
    case objeto([String: ValorJSONC])
    case arreglo([ValorJSONC])
    case cadena(String)
    case numero(Double)
    case entero(Int)
    case booleano(Bool)
    case nulo

    fileprivate var foundation: Any {
        switch self {
        case let .objeto(valores): valores.mapValues(\.foundation)
        case let .arreglo(valores): valores.map(\.foundation)
        case let .cadena(valor): valor
        case let .numero(valor): valor
        case let .entero(valor): valor
        case let .booleano(valor): valor
        case .nulo: NSNull()
        }
    }
}

public struct CampoJSONC: Sendable, Equatable, Codable {
    public let ruta: [String]
    public let valor: ValorJSONC

    public init(ruta: [String], valor: ValorJSONC) {
        self.ruta = ruta
        self.valor = valor
    }
}

public struct ResultadoFusionJSONC: Sendable, Equatable {
    public let contenido: Data
    public let rutasAnadidas: [[String]]
    public let rutasYaPresentes: [[String]]

    public init(contenido: Data, rutasAnadidas: [[String]], rutasYaPresentes: [[String]]) {
        self.contenido = contenido
        self.rutasAnadidas = rutasAnadidas
        self.rutasYaPresentes = rutasYaPresentes
    }
}

public struct ResultadoRetiradaJSONC: Sendable, Equatable {
    public let contenido: Data
    public let rutasRetiradas: [[String]]

    public init(contenido: Data, rutasRetiradas: [[String]]) {
        self.contenido = contenido
        self.rutasRetiradas = rutasRetiradas
    }
}

public enum ErrorFusionJSONC: Error, Sendable, Equatable, LocalizedError {
    case documentoNoValido
    case rutaVacia
    case rutaIntermediaNoEsObjeto([String])
    case claveOcupada([String])
    case valorModificado([String])
    case rutaNoEncontrada([String])

    public var errorDescription: String? {
        switch self {
        case .documentoNoValido:
            TextosBrida.texto("harness.error.fusion.documento-no-valido",
                              respaldo: "El archivo no contiene un objeto válido; Brida no lo ha modificado.")
        case .rutaVacia:
            TextosBrida.texto("harness.error.fusion.ruta-vacia",
                              respaldo: "Falta una ruta de configuración; Brida no ha modificado el archivo.")
        case let .rutaIntermediaNoEsObjeto(ruta):
            TextosBrida.texto("harness.error.fusion.ruta-intermedia-no-es-objeto",
                              respaldo: "La clave «%@» no es un objeto y no se puede ampliar sin reemplazar datos.", causa: ruta.joined(separator: "."))
        case let .claveOcupada(ruta):
            TextosBrida.texto("harness.error.fusion.clave-ocupada",
                              respaldo: "La clave «%@» ya tiene otro valor. No se ha sobrescrito.", causa: ruta.joined(separator: "."))
        case let .valorModificado(ruta):
            TextosBrida.texto("harness.error.fusion.valor-modificado",
                              respaldo: "La configuración «%@» cambió después de conectarla; se conserva para no borrar cambios del usuario.", causa: ruta.joined(separator: "."))
        case let .rutaNoEncontrada(ruta):
            TextosBrida.texto("harness.error.fusion.ruta-no-encontrada",
                              respaldo: "No se encontró la configuración «%@» que Brida debía retirar.", causa: ruta.joined(separator: "."))
        }
    }
}

/// Fusión JSONC por inserción. Conserva bytes, comentarios y formato existentes;
/// solo añade claves ausentes. Una clave distinta provoca un conflicto explícito.
public enum FusionadorJSONC {
    public static func fusionar(original: Data?, campos: [CampoJSONC]) throws -> ResultadoFusionJSONC {
        var bytes = Array((original ?? Data("{\n}\n".utf8)))
        if bytes.isEmpty { bytes = Array("{\n}\n".utf8) }
        guard !campos.isEmpty, campos.allSatisfy({ !$0.ruta.isEmpty }) else {
            throw ErrorFusionJSONC.rutaVacia
        }

        var raiz: [String: ValorJSONC] = [:]
        for campo in campos {
            try insertar(campo.valor, ruta: ArraySlice(campo.ruta), en: &raiz)
        }

        var anadidas: [[String]] = []
        var presentes: [[String]] = []
        let limpio = limpiarJSONC(bytes)
        let inicio = primerToken(limpio, desde: 0)
        guard let inicio, limpio[inicio] == 0x7B else {
            throw ErrorFusionJSONC.documentoNoValido
        }
        try validarJSONC(bytes)
        try fusionarObjeto(raiz, ruta: [], en: &bytes, inicio: inicio,
                           anadidas: &anadidas, presentes: &presentes)
        try validarJSONC(bytes)
        return ResultadoFusionJSONC(contenido: Data(bytes),
                                    rutasAnadidas: anadidas,
                                    rutasYaPresentes: presentes)
    }

    /// Retira únicamente rutas que sigan teniendo el valor que Brida escribió.
    /// Conserva el resto del archivo, incluidos cambios posteriores ajenos.
    public static func retirar(original: Data, campos: [CampoJSONC]) throws -> ResultadoRetiradaJSONC {
        guard !campos.isEmpty, campos.allSatisfy({ !$0.ruta.isEmpty }) else {
            throw ErrorFusionJSONC.rutaVacia
        }
        var bytes = Array(original)
        try validarJSONC(bytes)

        // Las rutas padre se retiran primero; una ruta hija dentro de ese
        // subárbol ya queda cubierta y no puede borrar datos por segunda vez.
        let ordenados = campos.sorted { izquierda, derecha in
            if izquierda.ruta.count != derecha.ruta.count {
                return izquierda.ruta.count < derecha.ruta.count
            }
            return izquierda.ruta.lexicographicallyPrecedes(derecha.ruta)
        }
        var retiradas: [[String]] = []
        for campo in ordenados {
            guard !retiradas.contains(where: { campo.ruta.starts(with: $0) }) else { continue }
            let rutaObjeto = Array(campo.ruta.dropLast())
            let limpioInicial = limpiarJSONC(bytes)
            guard let raiz = primerToken(limpioInicial, desde: 0), limpioInicial[raiz] == 0x7B else {
                throw ErrorFusionJSONC.documentoNoValido
            }
            var inicioObjeto = raiz
            var prefijo: [String] = []
            for componente in rutaObjeto {
                let limpio = limpiarJSONC(bytes)
                let objeto = try analizarObjeto(limpio, inicio: inicioObjeto)
                guard let miembro = objeto.miembros[componente] else {
                    throw ErrorFusionJSONC.rutaNoEncontrada(campo.ruta)
                }
                prefijo.append(componente)
                guard limpio[miembro.inicio] == 0x7B else {
                    throw ErrorFusionJSONC.rutaIntermediaNoEsObjeto(prefijo)
                }
                inicioObjeto = miembro.inicio
            }

            let limpio = limpiarJSONC(bytes)
            let objeto = try analizarObjeto(limpio, inicio: inicioObjeto)
            guard let clave = campo.ruta.last, let miembro = objeto.miembros[clave] else {
                throw ErrorFusionJSONC.rutaNoEncontrada(campo.ruta)
            }
            guard try valoresIguales(limpio, rango: miembro.inicio..<miembro.fin, valor: campo.valor) else {
                throw ErrorFusionJSONC.valorModificado(campo.ruta)
            }
            eliminarMiembro(miembro, en: objeto, bytes: &bytes)
            try validarJSONC(bytes)
            retiradas.append(campo.ruta)
        }
        return ResultadoRetiradaJSONC(contenido: Data(bytes), rutasRetiradas: retiradas)
    }

    /// Retira únicamente los objetos vacíos que Brida creó y registró al conectar.
    /// Conserva objetos con claves, comentarios u otro contenido añadido después.
    public static func retirarContenedoresVacios(original: Data, rutas: [[String]]) throws -> ResultadoRetiradaJSONC {
        guard rutas.allSatisfy({ !$0.isEmpty }) else { throw ErrorFusionJSONC.rutaVacia }
        var bytes = Array(original)
        try validarJSONC(bytes)
        var retiradas: [[String]] = []

        for ruta in rutas.sorted(by: {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.lexicographicallyPrecedes($1)
        }) {
            let limpio = limpiarJSONC(bytes)
            guard let raiz = primerToken(limpio, desde: 0), limpio[raiz] == 0x7B else {
                throw ErrorFusionJSONC.documentoNoValido
            }
            var inicioObjeto = raiz
            var rutaExiste = true
            for componente in ruta.dropLast() {
                let objeto = try analizarObjeto(limpio, inicio: inicioObjeto)
                guard let miembro = objeto.miembros[componente], limpio[miembro.inicio] == 0x7B else {
                    rutaExiste = false
                    break
                }
                inicioObjeto = miembro.inicio
            }
            guard rutaExiste else { continue }

            let objetoPadre = try analizarObjeto(limpio, inicio: inicioObjeto)
            guard let clave = ruta.last, let miembro = objetoPadre.miembros[clave],
                  limpio[miembro.inicio] == 0x7B else { continue }
            let objetoHijo = try analizarObjeto(limpio, inicio: miembro.inicio)
            guard objetoHijo.miembros.isEmpty else { continue }
            let contenidoInterior = bytes[(objetoHijo.inicio + 1)..<objetoHijo.cierre]
            guard contenidoInterior.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) else { continue }

            eliminarMiembro(miembro, en: objetoPadre, bytes: &bytes)
            try validarJSONC(bytes)
            retiradas.append(ruta)
        }
        return ResultadoRetiradaJSONC(contenido: Data(bytes), rutasRetiradas: retiradas)
    }

    private static func insertar(_ valor: ValorJSONC, ruta: ArraySlice<String>, en objeto: inout [String: ValorJSONC]) throws {
        guard let clave = ruta.first else { throw ErrorFusionJSONC.rutaVacia }
        if ruta.count == 1 {
            if let anterior = objeto[clave], anterior != valor {
                throw ErrorFusionJSONC.claveOcupada(Array(ruta))
            }
            objeto[clave] = valor
            return
        }
        var hijo: [String: ValorJSONC]
        if let existente = objeto[clave] {
            guard case let .objeto(valorExistente) = existente else {
                throw ErrorFusionJSONC.rutaIntermediaNoEsObjeto(Array(ruta.prefix(1)))
            }
            hijo = valorExistente
        } else {
            hijo = [:]
        }
        try insertar(valor, ruta: ruta.dropFirst(), en: &hijo)
        objeto[clave] = .objeto(hijo)
    }

    private static func fusionarObjeto(
        _ patch: [String: ValorJSONC], ruta: [String], en bytes: inout [UInt8], inicio: Int,
        anadidas: inout [[String]], presentes: inout [[String]]
    ) throws {
        for clave in patch.keys.sorted() {
            guard let valorPatch = patch[clave] else { continue }
            let limpio = limpiarJSONC(bytes)
            let span = try analizarObjeto(limpio, inicio: inicio)
            let rutaClave = ruta + [clave]
            if let existente = span.miembros[clave] {
                switch valorPatch {
                case let .objeto(hijos):
                    guard limpio[existente.inicio] == 0x7B else {
                        if try valoresIguales(limpio, rango: existente.inicio..<existente.fin, valor: valorPatch) {
                            presentes.append(rutaClave)
                            continue
                        }
                        throw ErrorFusionJSONC.rutaIntermediaNoEsObjeto(rutaClave)
                    }
                    try fusionarObjeto(hijos, ruta: rutaClave, en: &bytes, inicio: existente.inicio,
                                       anadidas: &anadidas, presentes: &presentes)
                default:
                    if try valoresIguales(limpio, rango: existente.inicio..<existente.fin, valor: valorPatch) {
                        presentes.append(rutaClave)
                    } else {
                        throw ErrorFusionJSONC.claveOcupada(rutaClave)
                    }
                }
            } else {
                let data = try serializar(valorPatch)
                insertarMiembro(clave: clave, valor: data, en: &bytes, objeto: span)
                anadidas.append(rutaClave)
            }
        }
    }

    private struct Miembro {
        let inicioClave: Int
        let finClave: Int
        let inicio: Int
        let fin: Int
    }

    private struct Objeto {
        let inicio: Int
        let cierre: Int
        let miembros: [String: Miembro]
        let orden: [Miembro]
    }

    private static func analizarObjeto(_ bytes: [UInt8], inicio: Int) throws -> Objeto {
        guard inicio < bytes.count, bytes[inicio] == 0x7B else { throw ErrorFusionJSONC.documentoNoValido }
        var indice = inicio + 1
        var miembros: [String: Miembro] = [:]
        var orden: [Miembro] = []
        while true {
            indice = saltarEspacios(bytes, desde: indice)
            guard indice < bytes.count else { throw ErrorFusionJSONC.documentoNoValido }
            if bytes[indice] == 0x7D {
                return Objeto(inicio: inicio, cierre: indice, miembros: miembros, orden: orden)
            }
            guard bytes[indice] == 0x22 else { throw ErrorFusionJSONC.documentoNoValido }
            let inicioClave = indice
            let finClave = try finCadena(bytes, desde: indice)
            let clave = try decodificarCadena(bytes[indice..<finClave])
            indice = saltarEspacios(bytes, desde: finClave)
            guard indice < bytes.count, bytes[indice] == 0x3A else { throw ErrorFusionJSONC.documentoNoValido }
            let inicioValor = saltarEspacios(bytes, desde: indice + 1)
            let finValor = try finValor(bytes, desde: inicioValor)
            let miembro = Miembro(inicioClave: inicioClave, finClave: finClave,
                                  inicio: inicioValor, fin: finValor)
            miembros[clave] = miembro
            orden.append(miembro)
            indice = saltarEspacios(bytes, desde: finValor)
            guard indice < bytes.count else { throw ErrorFusionJSONC.documentoNoValido }
            if bytes[indice] == 0x2C {
                indice += 1
            } else if bytes[indice] != 0x7D {
                throw ErrorFusionJSONC.documentoNoValido
            }
        }
    }

    private static func finValor(_ bytes: [UInt8], desde inicio: Int) throws -> Int {
        guard inicio < bytes.count else { throw ErrorFusionJSONC.documentoNoValido }
        switch bytes[inicio] {
        case 0x22: return try finCadena(bytes, desde: inicio)
        case 0x7B: return try analizarObjeto(bytes, inicio: inicio).cierre + 1
        case 0x5B:
            var indice = inicio + 1
            while true {
                indice = saltarEspacios(bytes, desde: indice)
                guard indice < bytes.count else { throw ErrorFusionJSONC.documentoNoValido }
                if bytes[indice] == 0x5D { return indice + 1 }
                indice = try finValor(bytes, desde: indice)
                indice = saltarEspacios(bytes, desde: indice)
                guard indice < bytes.count else { throw ErrorFusionJSONC.documentoNoValido }
                if bytes[indice] == 0x2C { indice += 1 }
                else if bytes[indice] != 0x5D { throw ErrorFusionJSONC.documentoNoValido }
            }
        default:
            var indice = inicio
            while indice < bytes.count,
                  !esEspacio(bytes[indice]), bytes[indice] != 0x2C, bytes[indice] != 0x7D, bytes[indice] != 0x5D {
                indice += 1
            }
            guard indice > inicio else { throw ErrorFusionJSONC.documentoNoValido }
            return indice
        }
    }

    private static func insertarMiembro(clave: String, valor: Data, en bytes: inout [UInt8], objeto: Objeto) {
        let claveJSON = (try? serializar(.cadena(clave))).map(Array.init) ?? Array("\"\(clave)\"".utf8)
        let textoValor = Array(valor)
        let inicioLinea = (bytes[..<objeto.cierre].lastIndex(of: 0x0A).map { $0 + 1 }) ?? (objeto.inicio + 1)
        let cierreEnLineaPropia = inicioLinea > objeto.inicio + 1
            && bytes[inicioLinea..<objeto.cierre].allSatisfy(esEspacio)
        let llave = claveJSON + Array(": ".utf8) + textoValor

        if cierreEnLineaPropia {
            let indentCierre = Array(bytes[inicioLinea..<objeto.cierre])
            let indentHijo: [UInt8]
            if let primer = objeto.orden.first {
                let linea = (bytes[..<primer.inicio].lastIndex(of: 0x0A).map { $0 + 1 }) ?? (objeto.inicio + 1)
                indentHijo = Array(bytes[linea..<primer.inicio].prefix { $0 == 0x20 || $0 == 0x09 })
            } else {
                indentHijo = indentCierre + Array("  ".utf8)
            }
            let miembro = indentHijo + llave + Array("\n".utf8)
            var puntoComa: Int?
            if !objeto.orden.isEmpty {
                let sinComentarios = quitarComentarios(bytes)
                let despues = saltarEspacios(sinComentarios, desde: objeto.orden.last!.fin)
                let comaExistente = despues < objeto.cierre && sinComentarios[despues] == 0x2C
                if !comaExistente {
                    puntoComa = objeto.orden.last!.fin
                }
            }
            bytes.insert(contentsOf: miembro, at: inicioLinea)
            if let puntoComa { bytes.insert(0x2C, at: puntoComa) }
        } else {
            var miembro = llave
            var puntoComa: Int?
            if !objeto.orden.isEmpty {
                let sinComentarios = quitarComentarios(bytes)
                let despues = saltarEspacios(sinComentarios, desde: objeto.orden.last!.fin)
                let comaExistente = despues < objeto.cierre && sinComentarios[despues] == 0x2C
                if !comaExistente {
                    puntoComa = objeto.orden.last!.fin
                }
                miembro.insert(contentsOf: Array(" ".utf8), at: 0)
            }
            bytes.insert(contentsOf: miembro, at: objeto.cierre)
            if let puntoComa { bytes.insert(0x2C, at: puntoComa) }
        }
    }

    private static func eliminarMiembro(_ miembro: Miembro, en objeto: Objeto, bytes: inout [UInt8]) {
        guard let indice = objeto.orden.firstIndex(where: { $0.inicioClave == miembro.inicioClave }) else { return }
        let sinComentarios = quitarComentarios(bytes)
        let despues = saltarEspacios(sinComentarios, desde: miembro.fin)
        let esUltimo = indice == objeto.orden.count - 1
        var rangos: [Range<Int>] = [miembro.inicioClave..<miembro.fin]

        if despues < objeto.cierre, sinComentarios[despues] == 0x2C {
            // En un miembro intermedio se elimina el separador siguiente.
            // Si es el último, podría ser una coma final de JSONC.
            rangos.append(despues..<(despues + 1))
        }
        if esUltimo, indice > 0 {
            let anterior = objeto.orden[indice - 1]
            let trasAnterior = saltarEspacios(sinComentarios, desde: anterior.fin)
            if trasAnterior < miembro.inicioClave, sinComentarios[trasAnterior] == 0x2C {
                rangos.append(trasAnterior..<(trasAnterior + 1))
            }
        }
        for rango in rangos.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            bytes.removeSubrange(rango)
        }
    }

    private static func serializar(_ valor: ValorJSONC) throws -> Data {
        if case let .numero(numero) = valor, !numero.isFinite { throw ErrorFusionJSONC.documentoNoValido }
        return try JSONSerialization.data(withJSONObject: valor.foundation,
                                          options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func valoresIguales(_ bytes: [UInt8], rango: Range<Int>, valor: ValorJSONC) throws -> Bool {
        let actual = Data(bytes[rango])
        guard let objetoActual = try? JSONSerialization.jsonObject(with: actual, options: [.fragmentsAllowed]),
              let objetoDeseado = try? JSONSerialization.jsonObject(with: serializar(valor), options: [.fragmentsAllowed]) else {
            return false
        }
        let actualCanonico = try JSONSerialization.data(withJSONObject: objetoActual,
                                                        options: [.fragmentsAllowed, .sortedKeys])
        let deseadoCanonico = try JSONSerialization.data(withJSONObject: objetoDeseado,
                                                         options: [.fragmentsAllowed, .sortedKeys])
        return actualCanonico == deseadoCanonico
    }

    private static func validarJSONC(_ bytes: [UInt8]) throws {
        let limpio = limpiarJSONC(bytes)
        guard let inicio = primerToken(limpio, desde: 0), limpio[inicio] == 0x7B,
              let fin = try? finValor(limpio, desde: inicio),
              saltarEspacios(limpio, desde: fin) == limpio.count,
              (try? JSONSerialization.jsonObject(with: Data(limpio), options: [.fragmentsAllowed])) is [String: Any] else {
            throw ErrorFusionJSONC.documentoNoValido
        }
    }

    private static func limpiarJSONC(_ entrada: [UInt8]) -> [UInt8] {
        var salida = quitarComentarios(entrada)
        var dentroCadena = false
        var escapado = false
        for indice in salida.indices {
            let caracter = salida[indice]
            if dentroCadena {
                if escapado { escapado = false }
                else if caracter == 0x5C { escapado = true }
                else if caracter == 0x22 { dentroCadena = false }
            } else if caracter == 0x22 {
                dentroCadena = true
            } else if caracter == 0x2C {
                var siguiente = indice + 1
                while siguiente < salida.count, esEspacio(salida[siguiente]) { siguiente += 1 }
                if siguiente < salida.count, salida[siguiente] == 0x7D || salida[siguiente] == 0x5D {
                    salida[indice] = 0x20
                }
            }
        }
        return salida
    }

    private static func quitarComentarios(_ entrada: [UInt8]) -> [UInt8] {
        var salida = entrada
        var indice = 0
        var dentroCadena = false
        var escapado = false
        while indice < salida.count {
            let actual = salida[indice]
            if dentroCadena {
                if escapado { escapado = false }
                else if actual == 0x5C { escapado = true }
                else if actual == 0x22 { dentroCadena = false }
                indice += 1
                continue
            }
            if actual == 0x22 { dentroCadena = true; indice += 1; continue }
            if actual == 0x2F, indice + 1 < salida.count {
                if salida[indice + 1] == 0x2F {
                    while indice < salida.count, salida[indice] != 0x0A, salida[indice] != 0x0D {
                        salida[indice] = 0x20
                        indice += 1
                    }
                    continue
                }
                if salida[indice + 1] == 0x2A {
                    salida[indice] = 0x20
                    salida[indice + 1] = 0x20
                    indice += 2
                    while indice + 1 < salida.count {
                        if salida[indice] == 0x2A, salida[indice + 1] == 0x2F {
                            salida[indice] = 0x20
                            salida[indice + 1] = 0x20
                            indice += 2
                            break
                        }
                        if salida[indice] != 0x0A, salida[indice] != 0x0D { salida[indice] = 0x20 }
                        indice += 1
                    }
                    continue
                }
            }
            indice += 1
        }
        return salida
    }

    private static func finCadena(_ bytes: [UInt8], desde inicio: Int) throws -> Int {
        guard inicio < bytes.count, bytes[inicio] == 0x22 else { throw ErrorFusionJSONC.documentoNoValido }
        var indice = inicio + 1
        var escapado = false
        while indice < bytes.count {
            if escapado { escapado = false }
            else if bytes[indice] == 0x5C { escapado = true }
            else if bytes[indice] == 0x22 { return indice + 1 }
            indice += 1
        }
        throw ErrorFusionJSONC.documentoNoValido
    }

    private static func decodificarCadena(_ bytes: ArraySlice<UInt8>) throws -> String {
        guard let valor = try JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed]) as? String else {
            throw ErrorFusionJSONC.documentoNoValido
        }
        return valor
    }

    private static func saltarEspacios(_ bytes: [UInt8], desde indice: Int) -> Int {
        var resultado = indice
        while resultado < bytes.count, esEspacio(bytes[resultado]) { resultado += 1 }
        return resultado
    }

    private static func primerToken(_ bytes: [UInt8], desde indice: Int) -> Int? {
        let resultado = saltarEspacios(bytes, desde: indice)
        return resultado < bytes.count ? resultado : nil
    }

    private static func esEspacio(_ caracter: UInt8) -> Bool {
        caracter == 0x20 || caracter == 0x09 || caracter == 0x0A || caracter == 0x0D
    }
}
