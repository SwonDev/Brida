//
//  BusquedaRevision.swift — buscar dentro del código de «Revisar cambios»
//
//  Motor puro, sin interfaz. Busca en las líneas tal como se ven, también en lo que aún no se enseña de una línea
//  larguísima. Se ejecuta fuera del hilo principal y se puede cortar en cualquier momento, también a mitad de una línea.
//

import Foundation
import GestorModelosCore

nonisolated enum AmbitoBusqueda: String, Sendable, Hashable, CaseIterable {
    /// Solo el archivo que se está mirando.
    case archivo
    /// Todos los archivos de la lista.
    case todos
}

nonisolated struct ConsultaBusqueda: Sendable, Equatable {
    var texto = ""
    var distinguirMayusculas = false
    var expresionRegular = false
    var ambito = AmbitoBusqueda.archivo
}

/// Una línea de un archivo o, si es larguísima, una de sus partes.
nonisolated struct LineaHallada: Hashable, Sendable {
    let ruta: String
    let sitio: SitioLinea
    let parte: Int
}

nonisolated struct CoincidenciaRevision: Sendable, Equatable {
    let linea: LineaHallada
    /// En caracteres de `texto`.
    let rango: Range<Int>
    /// Lo que se ve de la línea.
    let texto: String

    var ruta: String { linea.ruta }
    var sitio: SitioLinea { linea.sitio }
}

nonisolated struct ResultadoBusquedaRevision: Sendable {
    fileprivate(set) var coincidencias: [CoincidenciaRevision] = []
    /// Cuántas hay, aunque se guarden menos.
    fileprivate(set) var total = 0
    /// La primera desde donde se está mirando.
    fileprivate(set) var primera = 0
    /// Cuáles son de cada línea: van seguidas.
    fileprivate var porLinea: [LineaHallada: Range<Int>] = [:]

    var truncado: Bool { total > coincidencias.count }

    func indices(de linea: LineaHallada) -> Range<Int> { porLinea[linea] ?? 0..<0 }

    func posicion(de otra: CoincidenciaRevision) -> Int? { indices(de: otra.linea).first { coincidencias[$0].rango == otra.rango } }
}

/// Un archivo con las líneas que se han cargado de él.
nonisolated struct ArchivoBusquedaRevision: Sendable {
    let ruta: String
    let trozos: [TrozoCambio]
}

nonisolated enum ErrorBusquedaRevision: Error, Equatable {
    case expresionInvalida
    /// Hay expresiones que con una sola línea no acabarían nunca: `(a+)+$`.
    case tardaDemasiado
}

nonisolated enum MotorBusquedaRevision {
    /// Cuántas coincidencias se guardan; el total se sigue contando entero.
    static let topeGuardadas = 100_000
    /// Lo que se le deja a una expresión regular con una línea, o con cada parte si es larguísima, y con todas.
    static let paciencia = Duration.milliseconds(300), pacienciaEntera = Duration.seconds(20)

    /// `desde` es la línea que se está mirando: la primera coincidencia es la que haya de ahí en adelante.
    @concurrent
    static func buscar(_ consulta: ConsultaBusqueda, en archivos: [ArchivoBusquedaRevision], desde: (ruta: String, sitio: SitioLinea?)? = nil)
        async throws -> ResultadoBusquedaRevision {
        var resultado = ResultadoBusquedaRevision()
        guard !consulta.texto.isEmpty else { return resultado }
        let patron = try Patron(consulta)
        var revisadas = 0
        for archivo in archivos {
            if archivo.ruta == desde?.ruta { resultado.primera = resultado.coincidencias.count }
            for linea in archivo.trozos.lazy.flatMap(\.lineas) {
                revisadas += 1
                if revisadas & 255 == 0 { try Task.checkCancellation() }
                guard let sitio = linea.despues.map({ SitioLinea(lado: .ahora, numero: $0) })
                    ?? linea.antes.map({ SitioLinea(lado: .antes, numero: $0) }) else { continue }
                if archivo.ruta == desde?.ruta, sitio == desde?.sitio { resultado.primera = resultado.coincidencias.count }
                let partes = partes(FinDeLinea.separar(linea).cuerpo)
                // Se busca en la línea entera: lo que queda entre dos partes también está, y `^` y `$` son los suyos.
                var quedan = try patron.rangos(en: partes.count == 1 ? partes[0] : partes.joined(), partes: partes.count)[...]
                var inicio = 0, parte = 0
                while !quedan.isEmpty, parte < partes.count {
                    let fin = inicio + partes[parte].count
                    let suyos = quedan.prefix { $0.lowerBound < fin }.map { $0.lowerBound - inicio..<min($0.upperBound, fin) - inicio }
                    if !suyos.isEmpty { resultado.anadir(suyos, partes[parte], LineaHallada(ruta: archivo.ruta, sitio: sitio, parte: parte)) }
                    quedan = quedan.dropFirst(suyos.count)
                    (inicio, parte) = (fin, parte + 1)
                }
            }
        }
        // Detrás de lo que se mira no hay nada: se da la vuelta.
        if resultado.primera >= resultado.coincidencias.count { resultado.primera = 0 }
        return resultado
    }

    /// Lo que se ve de una línea; si es larguísima, en las mismas partes en las que se enseña.
    private static func partes(_ cuerpo: Substring) -> [String] {
        var partes: [String] = [], queda = cuerpo
        while !queda.isEmpty {
            // En bytes se sabe al momento si cabe; en letras habría que recorrerla.
            let suya = queda.utf8.count > LineaVisible.tope ? queda.prefix(LineaVisible.tope) : queda
            partes.append(LineaVisible(suya).texto)
            queda = queda[suya.endIndex...]
        }
        return partes
    }

    private struct Patron {
        private let consulta: ConsultaBusqueda
        private let regex: NSRegularExpression?
        /// Lo que se busca, en bytes y en minúsculas, si es ASCII: con una línea que también lo sea no hace falta nada más.
        private let bytes: [UInt8]?
        private let limite = ContinuousClock.now + MotorBusquedaRevision.pacienciaEntera

        init(_ consulta: ConsultaBusqueda) throws {
            self.consulta = consulta
            let ascii = consulta.texto.utf8.allSatisfy { $0 < 0x80 }
            bytes = ascii ? consulta.texto.utf8.map { consulta.distinguirMayusculas ? $0 : Self.minuscula($0) } : nil
            guard consulta.expresionRegular else {
                regex = nil
                return
            }
            do {
                regex = try NSRegularExpression(pattern: consulta.texto, options: consulta.distinguirMayusculas ? [] : [.caseInsensitive])
            } catch {
                throw ErrorBusquedaRevision.expresionInvalida
            }
        }

        private static func minuscula(_ b: UInt8) -> UInt8 { b >= 0x41 && b <= 0x5A ? b | 0x20 : b }

        func rangos(en texto: String, partes: Int) throws -> [Range<Int>] {
            if texto.isEmpty { return [] }
            if let regex { return try rangos(de: regex, en: texto, partes: partes) }
            if let bytes, let hechos = enBytes(bytes, texto) { return hechos }
            var contador = Contador(texto), salida: [Range<Int>] = [], desde = texto.startIndex
            while desde < texto.endIndex,
                  let hallado = texto.range(of: consulta.texto, options: consulta.distinguirMayusculas ? [.literal] : [.caseInsensitive],
                                            range: desde..<texto.endIndex), hallado.upperBound > desde {
                salida.append(contador.letras(hallado))
                desde = hallado.upperBound
            }
            return salida
        }

        /// `nil` si la línea no es ASCII. Si lo es, cada byte es una letra.
        private func enBytes(_ buscado: [UInt8], _ texto: String) -> [Range<Int>]? {
            var texto = texto
            return texto.withUTF8 { linea in
                guard linea.allSatisfy({ $0 < 0x80 }) else { return nil }
                var salida: [Range<Int>] = [], i = 0
                let distingue = consulta.distinguirMayusculas
                while i + buscado.count <= linea.count {
                    var j = 0
                    while j < buscado.count, (distingue ? linea[i + j] : Self.minuscula(linea[i + j])) == buscado[j] { j += 1 }
                    if j == buscado.count {
                        salida.append(i..<i + j)
                        i += j
                    } else {
                        i += 1
                    }
                }
                return salida
            }
        }

        private func rangos(de regex: NSRegularExpression, en texto: String, partes: Int) throws -> [Range<Int>] {
            var contador = Contador(texto), salida: [Range<Int>] = [], error: (any Error)?
            let reloj = ContinuousClock(), suLimite = min(limite, reloj.now + MotorBusquedaRevision.paciencia * partes)
            // Con la primera opción se llama también a mitad de una coincidencia que tarda: es la única forma de cortarla. Con la
            // segunda, al acabar, y dice si se ha rendido antes de tiempo: sin ella parecería que no hay nada.
            regex.enumerateMatches(in: texto, options: [.reportProgress, .reportCompletion], range: NSRange(texto.startIndex..., in: texto)) { hallado, como, parar in
                if como.contains(.internalError) {
                    error = ErrorBusquedaRevision.tardaDemasiado
                } else if let hallado {
                    // Lo que no ocupa nada no se puede señalar.
                    if hallado.range.length > 0, let suyo = Range(hallado.range, in: texto) { salida.append(contador.letras(suyo)) }
                } else if Task.isCancelled {
                    error = CancellationError()
                } else if reloj.now > suLimite {
                    error = ErrorBusquedaRevision.tardaDemasiado
                }
                if error != nil { parar.pointee = true }
            }
            if let error { throw error }
            if reloj.now > limite { throw ErrorBusquedaRevision.tardaDemasiado }
            return salida
        }
    }

    /// Pasa de posiciones a letras contando desde la anterior: contar cada vez desde el principio haría eterna una línea
    /// larga con muchas coincidencias.
    private struct Contador {
        private let texto: String
        private var hasta: String.Index, cuantas = 0

        init(_ texto: String) {
            self.texto = texto
            hasta = texto.startIndex
        }

        mutating func letras(_ rango: Range<String.Index>) -> Range<Int> {
            let inicio = cuantas + texto.distance(from: hasta, to: rango.lowerBound)
            let fin = inicio + texto.distance(from: rango.lowerBound, to: rango.upperBound)
            (hasta, cuantas) = (rango.upperBound, fin)
            // Media letra, como la tilde suelta de una «é» escrita en dos partes, señala la letra entera.
            return fin > inicio ? inicio..<fin : max(0, inicio - 1)..<max(1, inicio)
        }
    }
}

nonisolated extension ResultadoBusquedaRevision {
    fileprivate mutating func anadir(_ rangos: [Range<Int>], _ texto: String, _ linea: LineaHallada) {
        total += rangos.count
        let desde = coincidencias.count
        for rango in rangos.prefix(MotorBusquedaRevision.topeGuardadas - desde) {
            coincidencias.append(CoincidenciaRevision(linea: linea, rango: rango, texto: texto))
        }
        if coincidencias.count > desde { porLinea[linea] = desde..<coincidencias.count }
    }
}
