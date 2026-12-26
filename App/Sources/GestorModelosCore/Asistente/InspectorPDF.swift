//
//  InspectorPDF.swift — comprueba un PDF antes de abrirlo.
//
//  Recorre el archivo sin interpretarlo: fuera de los flujos busca los nombres que activan contenido y,
//  dentro, descomprime cada flujo con tope. Lo que no se puede comprobar no se abre.
//

import Foundation
import zlib

nonisolated enum InspectorPDF {
    struct Limites: Sendable {
        var flujos = 20_000
        var bytesFlujo = 64 * 1024 * 1024
        var bytesTotales = 256 * 1024 * 1024
        /// Una página en blanco escaneada comprime 1.000 a 1, así que las imágenes solo tienen el tope de tamaño.
        var ratio = 200
        /// Por debajo de este tamaño un flujo muy repetitivo es inofensivo.
        var bytesSinRatio = 1024 * 1024
    }

    /// Nombres que ejecutan, abren o esconden algo. `/OpenAction` se mira aparte: también dice por qué página empezar.
    private static let activos: Set<String> = [
        "JS", "JavaScript", "AA", "Launch", "EmbeddedFile", "EmbeddedFiles", "RichMedia", "XFA",
    ]
    /// Formatos de imagen que se dejan sin descomprimir: no contienen objetos de PDF.
    private static let filtrosDeImagen: Set<String> = [
        "DCTDecode", "DCT", "JPXDecode", "CCITTFaxDecode", "CCF", "JBIG2Decode",
    ]

    static func revisar(_ datos: Data, limites: Limites = Limites()) throws(ErrorLecturaAdjunto) {
        let bytes = [UInt8](datos)
        guard bytes.prefix(1024).contiene(Array("%PDF-".utf8)) else { throw .noCoincide }
        var posicion = 0
        var flujos = 0
        var total = 0
        while let inicio = siguienteFlujo(bytes, desde: posicion) {
            try revisarNombres(bytes[posicion..<inicio.clave])
            flujos += 1
            guard flujos <= limites.flujos,
                  let fin = bytes.posicion(de: finDeFlujo, desde: inicio.cuerpo) else { throw .danado }
            let ficha = Diccionario(bytes, antesDe: inicio.clave, desde: posicion)
            total += try revisarFlujo(bytes[inicio.cuerpo..<fin], ficha: ficha, limites: limites)
            guard total <= limites.bytesTotales else { throw .demasiadoGrande }
            posicion = fin + finDeFlujo.count
        }
        try revisarNombres(bytes[posicion...])
    }

    // MARK: Flujos

    private static let clave = Array("stream".utf8)
    private static let finDeFlujo = Array("endstream".utf8)

    /// `stream` abre un flujo cuando cierra un diccionario y le sigue un salto de línea.
    private static func siguienteFlujo(_ bytes: [UInt8], desde: Int) -> (clave: Int, cuerpo: Int)? {
        var busqueda = desde
        while let encontrada = bytes.posicion(de: clave, desde: busqueda) {
            busqueda = encontrada + clave.count
            let previo = bytes[desde..<encontrada].last { !esBlanco($0) }
            guard previo == UInt8(ascii: ">"), busqueda < bytes.count else { continue }
            if bytes[busqueda] == 0x0D {
                let salto = busqueda + 1 < bytes.count && bytes[busqueda + 1] == 0x0A
                return (encontrada, busqueda + (salto ? 2 : 1))
            }
            if bytes[busqueda] == 0x0A { return (encontrada, busqueda + 1) }
        }
        return nil
    }

    /// Devuelve lo que ocupa descomprimido.
    private static func revisarFlujo(
        _ cuerpo: ArraySlice<UInt8>, ficha: Diccionario, limites: Limites
    ) throws(ErrorLecturaAdjunto) -> Int {
        guard var filtros = ficha.filtros else { throw .danado }
        let esImagen = ficha.nombre(de: "Subtype") == "Image"
        guard let primero = filtros.first else {
            try revisarContenido(cuerpo, ficha: ficha)
            return cuerpo.count
        }
        if ["FlateDecode", "Fl"].contains(primero) {
            filtros.removeFirst()
            // Con un predictor, los nombres de los objetos quedan mezclados con sus bytes y no se pueden buscar.
            guard filtros.isEmpty || esImagen, !(ficha.guardaObjetos && ficha.contiene("Predictor")) else { throw .danado }
            let texto = ficha.guardaObjetos || !esImagen && !ficha.esBinario
            let resultado = try descomprimir(cuerpo, conservar: texto, limites: limites, conRatio: !esImagen)
            if texto { try revisarContenido(resultado.contenido[...], ficha: ficha) }
            guard filtros.allSatisfy(filtrosDeImagen.contains) else { throw .danado }
            return resultado.bytes
        }
        guard esImagen, filtros.allSatisfy(filtrosDeImagen.contains) else { throw .danado }
        // Tras la imagen no puede haber objetos que otro lector sí vería.
        guard !contieneObjeto(cuerpo) else { throw .contenidoActivo }
        return cuerpo.count
    }

    /// Solo los flujos de objetos definen objetos; en el resto, un texto de la página puede decir «/AA».
    private static func revisarContenido(_ contenido: ArraySlice<UInt8>, ficha: Diccionario) throws(ErrorLecturaAdjunto) {
        if ficha.guardaObjetos {
            try revisarNombres(contenido)
        } else {
            guard !contieneObjeto(contenido) else { throw .contenidoActivo }
            if !contenido.contains(0) { try revisarNombres(sinTextos(contenido)[...]) }
        }
    }

    private static func descomprimir(
        _ cuerpo: ArraySlice<UInt8>, conservar: Bool, limites: Limites, conRatio: Bool
    ) throws(ErrorLecturaAdjunto) -> (contenido: [UInt8], bytes: Int) {
        var flujo = z_stream()
        guard inflateInit_(&flujo, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw .danado }
        defer { inflateEnd(&flujo) }
        var entrada = Array(cuerpo)
        var tramo = [UInt8](repeating: 0, count: 64 * 1024)
        var contenido: [UInt8] = []
        var bytes = 0
        var fallo: ErrorLecturaAdjunto?
        let usados: Int = entrada.withUnsafeMutableBufferPointer { origen in
            flujo.next_in = origen.baseAddress
            flujo.avail_in = uInt(origen.count)
            while fallo == nil {
                let (codigo, escritos): (Int32, Int) = tramo.withUnsafeMutableBufferPointer { destino in
                    flujo.next_out = destino.baseAddress
                    flujo.avail_out = uInt(destino.count)
                    let codigo = inflate(&flujo, Z_NO_FLUSH)
                    return (codigo, destino.count - Int(flujo.avail_out))
                }
                bytes += escritos
                if bytes > limites.bytesFlujo
                    || (conRatio && bytes > limites.bytesSinRatio && bytes / max(1, origen.count) > limites.ratio) {
                    fallo = .demasiadoGrande
                } else if codigo == Z_STREAM_END {
                    if conservar { contenido += tramo.prefix(escritos) }
                    break
                } else if codigo != Z_OK || escritos == 0 && flujo.avail_in == 0 {
                    fallo = .danado
                } else if conservar {
                    contenido += tramo.prefix(escritos)
                }
            }
            return origen.count - Int(flujo.avail_in)
        }
        if let fallo { throw fallo }
        // Lo que sobra tras el final del flujo es contenido que no se ha comprobado.
        guard entrada[usados...].allSatisfy(esBlanco) else { throw .danado }
        return (contenido, bytes)
    }

    // MARK: Nombres

    private static func revisarNombres(_ tramo: ArraySlice<UInt8>) throws(ErrorLecturaAdjunto) {
        var indice = tramo.startIndex
        while let barra = tramo[indice...].firstIndex(of: UInt8(ascii: "/")) {
            let (nombre, fin) = leerNombre(tramo, desde: barra + 1)
            indice = fin
            if nombre == "Encrypt" { throw .cifrado }
            if activos.contains(nombre) { throw .contenidoActivo }
            if nombre == "OpenAction" {
                // Una lista solo dice en qué página abrirse; cualquier otra cosa puede ser una acción.
                guard tramo[fin...].first(where: { !esBlanco($0) }) == UInt8(ascii: "[") else { throw .contenidoActivo }
            }
        }
    }

    /// Un nombre con sus escapes `#xx` resueltos y la posición que le sigue.
    fileprivate static func leerNombre(_ tramo: ArraySlice<UInt8>, desde: Int) -> (nombre: String, fin: Int) {
        var letras: [UInt8] = []
        var indice = desde
        while indice < tramo.endIndex, !esBlanco(tramo[indice]), !delimitadores.contains(tramo[indice]) {
            if tramo[indice] == UInt8(ascii: "#"), indice + 2 < tramo.endIndex,
               let valor = UInt8(String(decoding: tramo[(indice + 1)...(indice + 2)], as: UTF8.self), radix: 16) {
                letras.append(valor)
                indice += 3
            } else {
                letras.append(tramo[indice])
                indice += 1
            }
        }
        return (String(decoding: letras, as: UTF8.self), indice)
    }

    /// Quita los textos entre paréntesis de una página; si no cuadran, la deja entera.
    private static func sinTextos(_ tramo: ArraySlice<UInt8>) -> [UInt8] {
        var salida: [UInt8] = []
        var nivel = 0
        var indice = tramo.startIndex
        while indice < tramo.endIndex {
            let letra = tramo[indice]
            if nivel > 0, letra == UInt8(ascii: "\\") { indice += 2; continue }
            if letra == UInt8(ascii: "(") { nivel += 1 }
            else if letra == UInt8(ascii: ")") { nivel -= 1 }
            else if nivel == 0 { salida.append(letra) }
            if nivel < 0 { return Array(tramo) }
            indice += 1
        }
        return nivel == 0 ? salida : Array(tramo)
    }

    /// Busca «12 0 obj», la cabecera de un objeto.
    private static func contieneObjeto(_ tramo: ArraySlice<UInt8>) -> Bool {
        let palabra = Array("obj".utf8)
        var desde = tramo.startIndex
        while let encontrada = tramo.posicion(de: palabra, desde: desde) {
            desde = encontrada + palabra.count
            var piezas = tramo[max(tramo.startIndex, encontrada - 24)..<encontrada]
            func quitar(_ criterio: (UInt8) -> Bool) -> Bool {
                let antes = piezas.count
                while let ultimo = piezas.last, criterio(ultimo) { piezas.removeLast() }
                return piezas.count < antes
            }
            _ = quitar(esBlanco)
            if quitar(esCifra), quitar(esBlanco), quitar(esCifra) { return true }
        }
        return false
    }

    fileprivate static let delimitadores = Set("()<>[]{}/%".utf8)
    fileprivate static func esBlanco(_ byte: UInt8) -> Bool { [0, 9, 10, 12, 13, 32].contains(byte) }
    private static func esCifra(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }

    /// Lo que un flujo dice de sí mismo, sin interpretar el resto del diccionario.
    private struct Diccionario {
        private let bytes: ArraySlice<UInt8>

        init(_ archivo: [UInt8], antesDe fin: Int, desde: Int) {
            let ficha = archivo[max(desde, fin - 64 * 1024)..<fin]
            bytes = ficha.ultimaPosicion(de: Array("obj".utf8)).map { ficha[$0...] } ?? ficha
        }

        /// Contiene otros objetos, así que se mira como el resto del archivo.
        var guardaObjetos: Bool { nombre(de: "Type") == "ObjStm" || contiene("First") }
        /// Tablas, letras y perfiles de color: datos en los que un nombre no significa nada.
        var esBinario: Bool {
            nombre(de: "Type") == "XRef" || contiene("Length1")
                || ["Type1C", "CIDFontType0C", "OpenType"].contains(nombre(de: "Subtype") ?? "")
        }

        /// `nil` si el filtro está en otro objeto y no se puede saber cuál es.
        var filtros: [String]? {
            guard let valor = valor(de: "Filter") else { return [] }
            guard let primero = bytes[valor...].first(where: { !InspectorPDF.esBlanco($0) }) else { return nil }
            if primero == UInt8(ascii: "/") { return nombre(de: "Filter").map { [$0] } }
            guard primero == UInt8(ascii: "["),
                  let cierre = bytes[valor...].firstIndex(of: UInt8(ascii: "]")) else { return nil }
            var nombres: [String] = []
            var indice = valor
            while let barra = bytes[indice..<cierre].firstIndex(of: UInt8(ascii: "/")) {
                let (nombre, fin) = InspectorPDF.leerNombre(bytes[..<cierre], desde: barra + 1)
                nombres.append(nombre)
                indice = fin
            }
            return nombres
        }

        func contiene(_ clave: String) -> Bool { valor(de: clave) != nil }

        func nombre(de clave: String) -> String? {
            guard let valor = valor(de: clave),
                  let inicio = bytes[valor...].firstIndex(where: { !InspectorPDF.esBlanco($0) }),
                  bytes[inicio] == UInt8(ascii: "/") else { return nil }
            return InspectorPDF.leerNombre(bytes, desde: inicio + 1).nombre
        }

        private func valor(de clave: String) -> Int? {
            var indice = bytes.startIndex
            while let barra = bytes[indice...].firstIndex(of: UInt8(ascii: "/")) {
                let (nombre, fin) = InspectorPDF.leerNombre(bytes, desde: barra + 1)
                if nombre == clave { return fin }
                indice = fin
            }
            return nil
        }
    }
}

private extension RandomAccessCollection where Element == UInt8, Index == Int {
    nonisolated func posicion(de patron: [UInt8], desde: Int) -> Int? {
        var indice = desde
        while indice <= endIndex - patron.count,
              let candidato = self[indice...].firstIndex(of: patron[0]), candidato <= endIndex - patron.count {
            if self[candidato..<(candidato + patron.count)].elementsEqual(patron) { return candidato }
            indice = candidato + 1
        }
        return nil
    }

    nonisolated func ultimaPosicion(de patron: [UInt8]) -> Int? {
        guard count >= patron.count else { return nil }
        return (startIndex...(endIndex - patron.count)).last { self[$0..<($0 + patron.count)].elementsEqual(patron) }
    }

    nonisolated func contiene(_ patron: [UInt8]) -> Bool { posicion(de: patron, desde: startIndex) != nil }
}
