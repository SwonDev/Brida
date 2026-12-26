//
//  PrecargaMiniaturas.swift — precarga acotada de miniaturas
//
//  Con 1.000 tarjetas no se puede calentar toda la rejilla. Se selecciona un
//  número acotado de URLs permitidas (las siguientes a la visible) y se deja
//  que `CargadorImagenes` las resuelva con su LRU de 64 MiB en bytes. Nunca se
//  crea una caché nueva ni se supera el límite de memoria de imágenes.
//
//  La ventana de precarga cubre 600 pt por delante de la fila visible, contados
//  con la altura real de la tarjeta; el número de tarjetas se deduce de la
//  rejilla, no de un tope fijo de seis.
//

import Foundation
import GestorModelosCore

enum PrecargaMiniaturas {
    /// Ventana de precarga por delante de la fila visible: 600 pt.
    static let ventanaPuntos: CGFloat = 600
    /// Tope de seguridad: más tarjetas que esto por delante no aportan nada.
    static let maximo = 24
    /// Lado máximo de la miniatura precargada (misma cubeta que la rejilla).
    static let lado = 256

    /// Cuántas tarjetas caben en 600 pt con la altura real y el número de
    /// columnas de la rejilla. Nunca menos de una fila.
    static func tarjetasEnVentana(altoTarjeta: CGFloat, columnas: Int) -> Int {
        guard altoTarjeta > 0, columnas > 0 else { return max(1, columnas) }
        let filas = Int((ventanaPuntos / altoTarjeta).rounded(.up))
        return max(columnas, min(maximo, max(1, filas) * columnas))
    }

    /// Solo URLs de la política de imágenes y sin repetidos; como máximo `limite`.
    static func seleccionar(_ urls: [URL?], desde indice: Int, limite: Int = maximo) -> [URL] {
        guard indice >= 0, indice < urls.count else { return [] }
        let tope = max(1, min(maximo, limite))
        var resultado: [URL] = []
        var vistos: Set<String> = []
        let fin = min(urls.count, indice + 1 + tope)
        for url in urls[(indice + 1)..<fin].compactMap({ $0 }) {
            guard PoliticaImagenes.permiteInicial(url), !vistos.contains(url.absoluteString) else { continue }
            vistos.insert(url.absoluteString)
            resultado.append(url)
        }
        return resultado
    }

    /// Convierte solo la siguiente ventana de elementos. Las galerías grandes
    /// no deben recorrer ni reservar una matriz de miniaturas por cada tarjeta
    /// que aparece en pantalla.
    static func seleccionar<C: RandomAccessCollection>(
        _ elementos: C,
        desde indice: Int,
        limite: Int = maximo,
        miniatura: (C.Element) -> URL?
    ) -> [URL] {
        guard indice >= 0, indice < elementos.count else { return [] }
        let tope = max(1, min(maximo, limite))
        let primero = elementos.index(elementos.startIndex, offsetBy: indice + 1)
        let cantidad = min(tope, elementos.distance(from: primero, to: elementos.endIndex))
        let fin = elementos.index(primero, offsetBy: cantidad)
        var resultado: [URL] = []
        var vistos: Set<String> = []
        var actual = primero
        while actual < fin {
            if let url = miniatura(elementos[actual]),
               PoliticaImagenes.permiteInicial(url), !vistos.contains(url.absoluteString) {
                vistos.insert(url.absoluteString)
                resultado.append(url)
                if resultado.count >= tope { break }
            }
            elementos.formIndex(after: &actual)
        }
        return resultado
    }

    /// Calienta la caché existente sin lanzar más vuelos que la ventana elegida.
    /// Responde a cancelación; al salir de la galería no quedan vuelos abiertos
    /// esperando una imagen que ya nadie va a mostrar.
    @MainActor
    static func calentar(_ urls: [URL]) async {
        let cargador = CargadorImagenes.compartido
        await withTaskGroup(of: Void.self) { grupo in
            for url in urls.prefix(maximo) {
                if Task.isCancelled { break }
                grupo.addTask {
                    guard !Task.isCancelled else { return }
                    _ = try? await cargador.imagen(url, maxPixel: lado,
                                                   maxBytes: PoliticaImagenes.maxBytesMiniatura,
                                                   seccion: "civitai")
                }
            }
        }
    }
}
