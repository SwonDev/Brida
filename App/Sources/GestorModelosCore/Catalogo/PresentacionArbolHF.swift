//
//  PresentacionArbolHF.swift — resumen puro del árbol de archivos HF
//
//  Sin vistas ni SwiftUI: cuenta y suma lo publicado para que la ficha diga en
//  una línea qué contiene el repo y cuánto pesa. Un árbol de 500 archivos se
//  resume calculando una sola vez, fuera de la construcción fila a fila.
//

import Foundation

public struct PresentacionArbolHF: Sendable, Equatable {
    public let archivos: Int
    public let carpetas: Int
    public let bytes: Int
    public let conCommit: Int

    public init(archivos: Int, carpetas: Int, bytes: Int, conCommit: Int) {
        self.archivos = archivos
        self.carpetas = carpetas
        self.bytes = bytes
        self.conCommit = conCommit
    }

    /// Resumen calculado en una pasada; las entradas sin ruta no cuentan.
    public static func resumen(_ entradas: [EntradaArbolHF]) -> PresentacionArbolHF {
        var archivos = 0
        var carpetas: Set<String> = []
        var bytes = 0
        var conCommit = 0
        for entrada in entradas where !entrada.ruta.isEmpty {
            if entrada.tipo == "directory" {
                carpetas.insert(entrada.ruta)
            } else {
                archivos += 1
                bytes += max(0, entrada.bytes ?? 0)
            }
            if entrada.ultimoCommit?.id?.isEmpty == false { conCommit += 1 }
        }
        return PresentacionArbolHF(archivos: archivos, carpetas: carpetas.count,
                                   bytes: bytes, conCommit: conCommit)
    }

    /// «500 archivos · 12 carpetas · 41,2 GiB · 3 commits»: solo lo que existe.
    public var linea: String {
        var partes = [FormatoNumeros.plural(archivos, TextosZona02e.t("core.presentacion-arbol-hf.archivo"), TextosZona02e.t("core.presentacion-arbol-hf.archivos"))]
        if carpetas > 0 { partes.append(FormatoNumeros.plural(carpetas, TextosZona02e.t("core.presentacion-arbol-hf.carpeta"), TextosZona02e.t("core.presentacion-arbol-hf.carpetas"))) }
        if bytes > 0 { partes.append(FormatoNumeros.bytes(bytes)) }
        if conCommit > 0 { partes.append(FormatoNumeros.plural(conCommit, TextosZona02e.t("core.presentacion-arbol-hf.commit"), TextosZona02e.t("core.presentacion-arbol-hf.commits"))) }
        return partes.joined(separator: " · ")
    }
}
