//
//  EnlaceDesdeBarra.swift — los enlaces a la app que la barra de menús puede abrir
//
//  Va aparte de `EnlaceGeneracionBrida` porque ese archivo se compila también dentro del widget, que no lleva los
//  destinos de los avisos.
//

import Foundation

extension EnlaceGeneracionBrida {
    /// Lista blanca de la barra: la Galería sin parámetros, una generación concreta, la ficha de un motor,
    /// el Asistente, la pestaña de conexión de Harnesses o lo que resuelve un aviso (`DestinoAviso`). Compara el
    /// texto exacto con lo que construye `url(jobId:)`, así que `%2D` u otras variantes equivalentes se rechazan
    /// igual que en el analizador de enlaces.
    public static func esAbrirDesdeBarra(_ url: URL) -> Bool {
        let texto = url.absoluteString
        if [galeria, asistente, conectarHarnesses, diagnosticoAsistente].contains(texto) { return true }
        if DestinoAviso.esEnlace(url) { return true }
        if texto.hasPrefix(motores) {
            return self.url(motor: String(texto.dropFirst(motores.count)))?.absoluteString == texto
        }
        let prefijo = galeria + "?generacion="
        guard texto.hasPrefix(prefijo) else { return false }
        return self.url(jobId: String(texto.dropFirst(prefijo.count)))?.absoluteString == texto
    }
}
