//
//  LectorDOCX.swift — texto de un archivo DOCX leído en este Mac y con topes.
//
//  No usa el motor de documentos del sistema: abre el ZIP por su directorio central, descomprime solo
//  «word/document.xml» con un límite y extrae el texto de sus párrafos. Nada se ejecuta ni sale a Internet.
//

import Foundation
import zlib

public nonisolated enum LectorDOCX {
    /// El XML de un DOCX normal con texto e imágenes queda muy por debajo; esto corta bombas y archivos raros.
    static let maximoDocumento = 16 * 1024 * 1024
    private static let ratio = 200
    private static let bytesSinRatio = 1024 * 1024

    /// Lee y devuelve el texto del documento, acotado por «limites».
    public static func leer(
        _ fuente: FuenteAdjunto, limites: LimitesLecturaAdjunto = .init()
    ) throws(ErrorLecturaAdjunto) -> String {
        let datos: Data
        switch fuente {
        case let .pegado(pegado): datos = pegado
        case let .archivo(url): datos = try LectorAdjuntosAsistente.contenido(de: url, maximo: limites.bytes)
        }
        guard !datos.isEmpty else { throw .vacio }
        guard datos.count <= limites.bytes else { throw .demasiadoGrande }
        // Un DOCX con contraseña es un contenedor OLE, no un ZIP.
        if datos.starts(with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) { throw .cifrado }
        let xml = try documento(datos)
        let texto = try textoDeXML(xml, limites: limites)
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { throw .sinTexto }
        guard limpio.unicodeScalars.count > limites.caracteres else { return limpio }
        guard limites.recorta else { throw .demasiadoTexto }
        return LectorAdjuntosAsistente.recortado(limpio, a: limites.caracteres)
    }

    // MARK: ZIP

    private static func documento(_ datos: Data) throws(ErrorLecturaAdjunto) -> Data {
        let bytes = [UInt8](datos)
        guard let eocd = buscarEOCD(bytes) else { throw .noCoincide }
        guard let entradas = numero(bytes, eocd + 10, 2),
              let tamanoDirectorio = numero(bytes, eocd + 12, 4),
              let inicioDirectorio = numero(bytes, eocd + 16, 4),
              let comentario = numero(bytes, eocd + 20, 2) else { throw .danado }
        guard eocd + 22 + comentario <= bytes.count else { throw .danado }
        guard entradas != 0xFFFF, tamanoDirectorio != 0xFFFFFFFF, inicioDirectorio != 0xFFFFFFFF else { throw .danado }
        guard entradas > 0, inicioDirectorio + tamanoDirectorio <= bytes.count else { throw .noCoincide }
        let finDirectorio = inicioDirectorio + tamanoDirectorio

        var posicion = inicioDirectorio
        var documento: (metodo: Int, comprimido: Int, sinComprimir: Int, local: Int)?
        for _ in 0..<min(entradas, 100_000) {
            guard posicion + 46 <= finDirectorio, firma(bytes, posicion) == 0x02014B50,
                  let flags = numero(bytes, posicion + 8, 2),
                  let metodo = numero(bytes, posicion + 10, 2),
                  let comprimido = numero(bytes, posicion + 20, 4),
                  let sinComprimir = numero(bytes, posicion + 24, 4),
                  let largoNombre = numero(bytes, posicion + 28, 2),
                  let largoExtra = numero(bytes, posicion + 30, 2),
                  let largoComentario = numero(bytes, posicion + 32, 2),
                  let local = numero(bytes, posicion + 42, 4) else { throw .danado }
            let inicioNombre = posicion + 46
            let siguiente = inicioNombre + largoNombre + largoExtra + largoComentario
            guard siguiente <= finDirectorio else { throw .danado }
            let nombre = String(decoding: bytes[inicioNombre..<(inicioNombre + largoNombre)], as: UTF8.self)
                .replacingOccurrences(of: "\\", with: "/")
            if nombre == "word/document.xml" {
                guard flags & 0x1 == 0 else { throw .cifrado }
                guard metodo == 0 || metodo == 8 else { throw .danado }
                guard sinComprimir > 0 else { throw .vacio }
                guard sinComprimir <= maximoDocumento else { throw .demasiadoGrande }
                guard comprimido > 0 else { throw .danado }
                if comprimido > 0, sinComprimir > bytesSinRatio,
                   sinComprimir / max(1, comprimido) > ratio { throw .demasiadoGrande }
                documento = (metodo, comprimido, sinComprimir, local)
            }
            posicion = siguiente
        }
        guard let entrada = documento else { throw .noCoincide }
        guard entrada.local >= 0, entrada.local + 30 <= bytes.count,
              firma(bytes, entrada.local) == 0x04034B50,
              let nombreLocal = numero(bytes, entrada.local + 26, 2),
              let extraLocal = numero(bytes, entrada.local + 28, 2) else { throw .danado }
        let inicioDatos = entrada.local + 30 + nombreLocal + extraLocal
        guard inicioDatos >= 0, inicioDatos + entrada.comprimido <= bytes.count else { throw .danado }
        let crudo = bytes[inicioDatos..<(inicioDatos + entrada.comprimido)]
        if entrada.metodo == 0 {
            guard entrada.comprimido == entrada.sinComprimir else { throw .danado }
            return Data(crudo)
        }
        return try inflar(crudo, limite: entrada.sinComprimir)
    }

    /// El directorio central está al final; el comentario final no puede pasar de 65.535 bytes.
    private static func buscarEOCD(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let minimo = max(0, bytes.count - 22 - 0xFFFF)
        var posicion = bytes.count - 22
        while posicion >= minimo {
            if firma(bytes, posicion) == 0x06054B50,
               let comentario = numero(bytes, posicion + 20, 2),
               posicion + 22 + comentario == bytes.count {
                return posicion
            }
            posicion -= 1
        }
        return nil
    }

    private static func firma(_ bytes: [UInt8], _ posicion: Int) -> Int? {
        numero(bytes, posicion, 4)
    }

    private static func numero(_ bytes: [UInt8], _ posicion: Int, _ cuantos: Int) -> Int? {
        guard posicion >= 0, posicion + cuantos <= bytes.count else { return nil }
        var valor = 0
        for indice in 0..<cuantos { valor |= Int(bytes[posicion + indice]) << (8 * indice) }
        return valor
    }

    private static func inflar(_ crudo: ArraySlice<UInt8>, limite: Int) throws(ErrorLecturaAdjunto) -> Data {
        var flujo = z_stream()
        guard inflateInit2_(&flujo, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw .danado }
        defer { inflateEnd(&flujo) }
        var entrada = Array(crudo)
        var tramo = [UInt8](repeating: 0, count: 64 * 1024)
        var salida: [UInt8] = []
        salida.reserveCapacity(min(limite, 256 * 1024))
        var fallo: ErrorLecturaAdjunto?
        var terminado = false
        entrada.withUnsafeMutableBufferPointer { origen in
            flujo.next_in = origen.baseAddress
            flujo.avail_in = uInt(origen.count)
            while fallo == nil && !terminado {
                var codigo: Int32 = Z_OK
                var escritos = 0
                tramo.withUnsafeMutableBufferPointer { destino in
                    flujo.next_out = destino.baseAddress
                    flujo.avail_out = uInt(destino.count)
                    codigo = inflate(&flujo, Z_NO_FLUSH)
                    escritos = destino.count - Int(flujo.avail_out)
                    if escritos > 0 {
                        if salida.count + escritos > limite {
                            fallo = .demasiadoGrande
                        } else {
                            salida.append(contentsOf: destino.prefix(escritos))
                        }
                    }
                }
                if fallo != nil { break }
                if codigo == Z_STREAM_END { terminado = true; break }
                if codigo != Z_OK || flujo.avail_in == 0 && escritos == 0 {
                    fallo = .danado
                }
            }
        }
        if let fallo { throw fallo }
        guard terminado else { throw .danado }
        return Data(salida)
    }

    // MARK: XML

    private static func textoDeXML(_ datos: Data, limites: LimitesLecturaAdjunto) throws(ErrorLecturaAdjunto) -> String {
        let maximo = limites.recorta ? maximoDocumento : limites.caracteres + 1
        let delegado = DelegadoDOCX(maximo: maximo)
        let analizador = XMLParser(data: datos)
        analizador.shouldProcessNamespaces = false
        analizador.shouldResolveExternalEntities = false
        analizador.delegate = delegado
        guard analizador.parse() else { throw .danado }
        guard delegado.raizDocumento else { throw .noCoincide }
        return delegado.texto
    }

    private static func local(_ nombre: String) -> String {
        nombre.split(separator: ":").last.map(String.init) ?? nombre
    }

    private final class DelegadoDOCX: NSObject, XMLParserDelegate {
        private(set) var texto = ""
        private(set) var raizDocumento = false
        private let maximo: Int
        private var enTexto = 0
        private var profundidad = 0

        init(maximo: Int) {
            self.maximo = maximo
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let nombre = local(elementName)
            if profundidad == 0 {
                raizDocumento = nombre == "document"
            }
            profundidad += 1
            switch nombre {
            case "t": enTexto += 1
            case "tab": agregar("\t")
            case "br", "cr": agregar("\n")
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard enTexto > 0 else { return }
            agregar(string)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            profundidad = max(0, profundidad - 1)
            switch local(elementName) {
            case "t": enTexto = max(0, enTexto - 1)
            case "p": agregar("\n")
            case "tc": agregar("\t")
            case "tr": agregar("\n")
            default: break
            }
        }

        private func agregar(_ cadena: String) {
            guard texto.unicodeScalars.count <= maximo else { return }
            let restante = maximo + 1 - texto.unicodeScalars.count
            if restante <= 0 { return }
            texto += String(cadena.unicodeScalars.prefix(restante))
        }
    }
}
