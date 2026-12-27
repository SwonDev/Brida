//
//  BusquedaX.swift — buscar en lo guardado por palabras: todas, en cualquier orden, por su principio y sin tildes
//

import Darwin
import Foundation

/// Un texto preparado una vez para buscar en él muchas.
public struct TextoBuscableX: Equatable, Sendable {
    private let bytes: [UInt8]

    public init(_ trozos: [String]) {
        bytes = Array((" " + Self.palabras(trozos.joined(separator: " ")).joined(separator: " ")).utf8)
    }

    /// Las palabras de una consulta. Las chinas y japonesas no llevan espacios: valen en cualquier sitio.
    public static func terminos(_ consulta: String) -> [[UInt8]] {
        palabras(consulta).map { palabra in
            let sueltas = palabra.unicodeScalars.contains { $0.value > 0x2E80 }
            return Array(((sueltas ? "" : " ") + palabra).utf8)
        }
    }

    public func casa(_ terminos: [[UInt8]]) -> Bool {
        terminos.allSatisfy { termino in
            bytes.withUnsafeBufferPointer { donde in
                termino.withUnsafeBufferPointer { que in
                    memmem(donde.baseAddress!, donde.count, que.baseAddress!, que.count) != nil
                }
            }
        }
    }

    private static func palabras(_ texto: String) -> [Substring] {
        TextoAjenoX.comparable(texto).split { !($0.isLetter || $0.isNumber) }
    }
}

extension ElementoX {
    /// Lo que se puede encontrar de una publicación: lo que dice, quién, adónde enlaza y lo que se sabe de ella.
    public func buscable(categorias: [String] = []) -> TextoBuscableX {
        var trozos = categorias + [ColeccionX.titulo(coleccion)]
        for publicacion in publicaciones {
            trozos += [publicacion.texto, publicacion.usuario] + publicacion.enlaces.filter { !$0.acortado }.map(\.url.absoluteString)
            if let cita = publicacion.cita { trozos += [cita.usuario, cita.texto] }
        }
        if let marcador {
            trozos += [marcador.resumen, marcador.nota, marcador.tema?.titulo].compactMap(\.self) + marcador.etiquetas
            for entidad in marcador.entidades {
                trozos += [entidad.nombre, entidad.canonicalId] + entidad.urlsFuente
                trozos += [entidad.investigacion.descripcion, entidad.investigacion.lenguaje].compactMap(\.self)
            }
        }
        return TextoBuscableX(trozos)
    }
}
